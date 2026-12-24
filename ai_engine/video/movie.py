"""Restores a video scene by scene, in short parts, so it can stop and continue at any time."""
import json
import math
import os
import shutil
import time
from fractions import Fraction
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from . import media as video
from ..audio import restore as sound
from ..core.errors import JobError
from ..core.imaging import free_name, load_image
from ..image.colorize import is_weak

ENHANCE, COLORIZE = "realesr-general-x4v3", "ddcolor-tiny-fp16"
PART_AI, PART = 60, 750  # frames per part; a stopped job repeats at most one part
COLOR_STEP = 4  # the colour model runs on every 4th frame; colours follow the motion in between
MARGIN = 0.05  # picture border given up for stabilization
SMALL = 480

HQDN3D = {1: "hqdn3d=2.5:2:4:3", 2: "hqdn3d=6:5:9:7"}


def models(params):
    active = [s["settings"] for s in params["scenes"] if s["settings"]]
    return [m for m, key in ((ENHANCE, "enhance"), (COLORIZE, "colorize")) if any(a[key] for a in active)] \
        + (sound.models(params) if restores_sound(params) else [])


def restores_sound(params):
    return bool(params.get("sound")) and (params.get("export") or {}).get("audio") == "restore"


def output_size(info, height):
    """Even numbers, as H.264 needs."""
    h = height or info["height"]
    return max(2, round(info["width"] * h / info["height"] / 2) * 2), max(2, round(h / 2) * 2)


def ram_bytes(width, height, params):
    w, h = output_size({"width": width, "height": height}, params.get("height"))
    need = 500 * 1024**2 + (width * height + w * h) * 60
    names = models(params)
    return need + (300 * 1024**2 + width * height * 60 if ENHANCE in names else 0) + (1500 * 1024**2 if COLORIZE in names else 0) \
        + (200 * 1024**2 if sound.MODEL in names else 0)


def temp_bytes(params):
    w, h = output_size(params["info"], params.get("height"))
    frames = sum(s["end"] - s["start"] for s in params["scenes"]) * params["fps_factor"]
    extra = sound.temp_bytes({"info": params["sound_info"]}) if restores_sound(params) else 0
    return int(frames * w * h * 0.08) + 50 * 1024**2 + extra


# --- measurements over a whole scene, so that nothing jumps at the start of a part ---

def _smooth(x, sigma):
    r = int(3 * sigma)
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / sigma) ** 2)
    return np.convolve(np.pad(x, r, "edge"), k / k.sum(), "valid")


def measure(source, info, scene, check=lambda: None, fixed=None):
    """Levels, brightness and camera path of a scene, with the repaired frames in place."""
    s, n = scene["settings"], scene["end"] - scene["start"]
    scale = min(1, SMALL / max(info["width"], info["height"]))
    size = (max(2, round(info["width"] * scale)), max(2, round(info["height"] * scale)))
    hist, light, path, before = np.zeros((3, 256)), [0.0], [np.zeros(3)], None
    for i, frame in enumerate(video.read(source, info, scene["start"], n, size)):
        repaired = (fixed or {}).get(str(scene["start"] + i))
        if repaired:
            frame = cv2.resize(load_image(repaired), size, interpolation=cv2.INTER_AREA)
        for c in range(3):
            hist[c] += np.bincount(frame[..., c].ravel(), minlength=256)
        gray = cv2.cvtColor(frame, cv2.COLOR_RGB2GRAY)
        if s["deflicker"] and before is not None:
            # The middle change of all pixels: moving objects do not count as flicker.
            use = (before > 15) & (before < 240) & (gray > 15) & (gray < 240)
            ratio = gray[use].astype(np.float32) / before[use]
            light.append(light[-1] + (float(np.log(np.median(ratio))) if use.mean() > 0.05 else 0.0))
        if s["stabilize"] and before is not None:
            step = np.zeros(3)
            pts = cv2.goodFeaturesToTrack(before, 200, 0.01, 12)
            if pts is not None and len(pts) >= 12:
                nxt, ok, _ = cv2.calcOpticalFlowPyrLK(before, gray, pts, None)
                good = ok.ravel() == 1
                if good.sum() >= 12:
                    m, inside = cv2.estimateAffinePartial2D(pts[good], nxt[good], ransacReprojThreshold=2)
                    if m is not None and inside.mean() > 0.4:
                        # Motion of the picture centre, so that turning does not look like moving.
                        c = np.array([size[0] / 2, size[1] / 2])
                        step = np.r_[m[:, :2] @ c + m[:, 2] - c, np.arctan2(m[1, 0], m[0, 0])]
            path.append(path[-1] + step)
        before = gray
        if i % 25 == 0:
            check()
    out = {}
    if s["fade"]:
        cum = hist.cumsum(1) / np.maximum(hist.sum(1, keepdims=True), 1)
        lo = np.array([np.searchsorted(c, 0.005) for c in cum], float)
        hi = np.array([np.searchsorted(c, 0.995) for c in cum], float)
        # Half per channel (removes a colour cast), half together (keeps the scene's own mood).
        lo, hi = (lo + lo.min()) / 2, (hi + hi.max()) / 2
        lo = np.minimum(lo, 80) * s["fade"]
        hi = 255 - (255 - hi) * s["fade"]
        out["lo"], out["gain"] = lo, np.minimum(255 / np.maximum(hi - lo, 1), 2.5)
    if s["deflicker"]:
        m = np.array(light)
        out["light"] = np.clip(np.exp(_smooth(m, 8) - m), 0.7, 1.4)
    if s["stabilize"]:
        p = np.array(path)
        fix = np.stack([_smooth(p[:, i], 15) - p[:, i] for i in range(3)], 1)
        fix[:, :2] /= scale
        fix[:, 0] = np.clip(fix[:, 0], -info["width"] * MARGIN / 2, info["width"] * MARGIN / 2)
        fix[:, 1] = np.clip(fix[:, 1], -info["height"] * MARGIN / 2, info["height"] * MARGIN / 2)
        fix[:, 2] = np.clip(fix[:, 2], -0.02, 0.02)
        out["fix"] = fix
    return out


# --- one frame ---

def interpolate(a, b, t=0.5):
    """A frame between a and b, following the motion."""
    scale = min(1, 640 / max(a.shape[:2]))
    small = [cv2.cvtColor(cv2.resize(x, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA), cv2.COLOR_RGB2GRAY)
             for x in (a, b)]
    dis = cv2.DISOpticalFlow.create(cv2.DISOPTICAL_FLOW_PRESET_MEDIUM)
    h, w = a.shape[:2]
    grid = np.stack(np.meshgrid(np.arange(w, dtype=np.float32), np.arange(h, dtype=np.float32)), 2)
    out = []
    for x, y, src, k in ((0, 1, a, t), (1, 0, b, 1 - t)):
        flow = dis.calc(small[x], small[y], None)
        flow = cv2.resize(flow, (w, h), interpolation=cv2.INTER_LINEAR) * np.float32([w / small[0].shape[1], h / small[0].shape[0]])
        out.append(cv2.remap(src, grid - flow * k, None, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE))
    return cv2.addWeighted(out[0], 1 - t, out[1], t, 0)


def enhance(session, rgb, tile, size):
    """Real-ESRGAN on one frame, returned at the output size."""
    pad, h, w = 12, *rgb.shape[:2]
    core = tile - 2 * pad
    big = np.pad(rgb, ((pad, pad + core), (pad, pad + core), (0, 0)), "edge")
    sx, sy = size[0] / w, size[1] / h
    out = np.empty((h * 4, w * 4, 3), np.uint8)
    for y in range(0, h, core):
        for x in range(0, w, core):
            block = big[y:y + tile, x:x + tile].astype(np.float32).transpose(2, 0, 1)[None] / 255
            res = (session.run(None, {"input": block})[0][0].clip(0, 1) * 255 + 0.5).astype(np.uint8).transpose(1, 2, 0)
            ch, cw = min(core, h - y), min(core, w - x)
            out[y * 4:(y + ch) * 4, x * 4:(x + cw) * 4] = res[pad * 4:(pad + ch) * 4, pad * 4:(pad + cw) * 4]
    return cv2.resize(out, size, interpolation=cv2.INTER_AREA if max(sx, sy) < 4 else cv2.INTER_LINEAR)


class Colors:
    """Colour for black-and-white scenes. Old colours move along with the picture, which prevents flicker."""

    def __init__(self, session, state=None):
        self.session, self.ab, self.gray, self.way = session, None, None, 1.0
        if state is not None:
            self.ab, self.gray = state["ab"], state["gray"]

    def apply(self, rgb, index, strength):
        light = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
        gray = cv2.resize(light, (256, 256), interpolation=cv2.INTER_AREA)
        if self.ab is not None:
            flow = cv2.DISOpticalFlow.create(cv2.DISOPTICAL_FLOW_PRESET_FAST).calc(gray, self.gray, None)
            grid = np.stack(np.meshgrid(np.arange(256, dtype=np.float32), np.arange(256, dtype=np.float32)), 2) + flow
            moved = cv2.remap(self.ab, grid, None, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
            match = cv2.remap(self.gray, grid, None, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
        if self.ab is None or index % COLOR_STEP == 0:
            small = cv2.resize(light, (512, 512), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
            for way in (self.way, *(w for w in (1.0, 1.5, 2.0) if w != self.way)):
                ab = self.session.run(None, {"input": np.repeat(small[None, None] ** np.float32(way), 3, 1)})[0][0].transpose(1, 2, 0)
                if not is_weak(ab):
                    self.way = way  # the model gives up on some pale pictures, see image/colorize.py
                    break
            ab = cv2.resize(ab.astype(np.float32), (256, 256), interpolation=cv2.INTER_AREA)
            if self.ab is not None:
                # Where the motion explains the picture, change colours slowly; new objects get new colours.
                wrong = cv2.GaussianBlur(np.abs(gray.astype(np.float32) - match), (0, 0), 4)
                new = np.clip(0.12 + (wrong - 6) / 20, 0.12, 1)[..., None]
                ab = moved * (1 - new) + ab * new
        else:
            ab = moved
        self.ab, self.gray = ab, gray
        lab = cv2.cvtColor(np.repeat(light[..., None], 3, 2).astype(np.float32) / 255, cv2.COLOR_RGB2LAB)
        lab[..., 1:] = cv2.resize(ab, rgb.shape[1::-1], interpolation=cv2.INTER_LINEAR) * strength
        return (cv2.cvtColor(lab, cv2.COLOR_LAB2RGB).clip(0, 1) * 255 + 0.5).astype(np.uint8)


def tone(s, m, i):
    """Lookup table for levels, flicker, brightness, contrast and warmth; None if nothing changes."""
    if not (s["fade"] or s["deflicker"] or s["brightness"] or s["contrast"] or s["warmth"]):
        return None
    x = np.repeat(np.arange(256, dtype=np.float64)[:, None], 3, 1)
    if "light" in m:
        x = x * m["light"][min(i, len(m["light"]) - 1)]
    if "lo" in m:
        x = (x - m["lo"]) * m["gain"]
    x = (x - 128) * (1 + s["contrast"] * 0.5) + 128 + s["brightness"] * 60
    x = x * np.array([1 + s["warmth"] * 0.12, 1, 1 - s["warmth"] * 0.12])
    return (x.clip(0, 255) + 0.5).astype(np.uint8)[None]


def stabilized(rgb, fix):
    h, w = rgb.shape[:2]
    m = cv2.getRotationMatrix2D((w / 2, h / 2), -np.degrees(fix[2]), 1 + MARGIN)
    m[:, 2] += fix[:2]
    return cv2.warpAffine(rgb, m, (w, h), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)


def frames(sessions, job, scene, start, end, m, colors, check):
    """The finished frames start..end - 1 of a scene."""
    p, s = job["params"], scene["settings"]
    info, fixed = p["info"], p["frames"]
    out_size = output_size(info, p.get("height"))
    filters, preroll = [], 0
    if s and s["deblock"]:
        filters.append("deblock=filter=strong:block=8")
    if s and s["denoise"]:
        filters.append(HQDN3D[s["denoise"]])
        preroll = min(5, start - scene["start"])
    last_in = last_out = None
    i = start
    for frame in video.read(job["source"], info, start, end - start, filters=filters, preroll=preroll):
        if str(i) in fixed:
            frame = load_image(fixed[str(i)])
            if frame.shape[:2] != (info["height"], info["width"]):
                frame = cv2.resize(frame, (info["width"], info["height"]), interpolation=cv2.INTER_AREA)
        if s:
            k = i - scene["start"]
            if s["stabilize"]:
                frame = stabilized(frame, m["fix"][min(k, len(m["fix"]) - 1)])
            if s["enhance"]:
                # Old films repeat frames; the same input gives the same result.
                if last_in is None or cv2.absdiff(frame, last_in).max() > 1:
                    last_in, last_out = frame, enhance(sessions["enhance"], frame, job["tile"], out_size)
                frame = last_out
            if s["colorize"]:
                frame = colors.apply(frame, k, s["colorize"])
            lut = tone(s, m, k)
            if lut is not None:
                frame = cv2.LUT(frame, lut)
        check()
        yield frame
        i += 1
    # The very last frames can be missing in damaged files.
    if i < end:
        if end - i > 5:
            raise JobError(f"The video ends early or is damaged at {float(i / Fraction(info['fps'])):.1f} s.", "FILE_DAMAGED")
        for _ in range(end - i):
            yield frame


def _finish(s):
    if not s:
        return []
    out = []
    if s["sharpen"]:
        out.append(f"unsharp=5:5:{s['sharpen']:.2f}:5:5:0")
    if s["saturation"]:
        out.append(f"eq=saturation={1 + s['saturation']:.2f}")
    return out


def _sessions(sessions):
    return {"enhance": sessions.get(ENHANCE), "colorize": sessions.get(COLORIZE)}


def run(sessions, job, progress, check):
    p, folder, source = job["params"], Path(job["temp"]), Path(job["source"])
    info, factor = p["info"], p["fps_factor"]
    st = source.stat()
    if [st.st_size, st.st_mtime_ns] != p["stamp"]:
        raise JobError("The video file has changed since this job was created. Start a new job.", "FILE_CHANGED")
    models_, sessions, size = sessions, _sessions(sessions), output_size(info, p.get("height"))
    fps = Fraction(info["fps"]) * factor
    parts = []
    for scene in p["scenes"]:
        s = scene["settings"]
        length = PART_AI if s and (s["enhance"] or s["colorize"]) else PART
        for a in range(scene["start"], scene["end"], length):
            parts.append((scene, a, min(a + length, scene["end"])))
    total, done, measured = sum(b - a for _, a, b in parts), 0, (None, None)
    export = p.get("export") or {}
    out_fps = Fraction(export["fps"]) if export.get("fps") else fps
    ratio = out_fps / fps

    def copies(n):
        """How often picture n of the finished sequence is shown at the chosen frame rate."""
        return math.ceil((n + 1) * ratio) - math.ceil(n * ratio)

    expected = math.ceil(total * factor * ratio)
    progress(0, total)
    files = []
    for n, (scene, a, b) in enumerate(parts):
        path, state = folder / f"part-{n:05d}.mp4", folder / f"colors-{n:05d}.npz"
        files.append(path)
        if not path.exists():
            if shutil.disk_usage(folder).free < 1024**3:
                raise JobError("Stopped: less than 1 GB of disk space is left. Free some space and resume the job.", "INSUFFICIENT_STORAGE")
            s, colors = scene["settings"], None
            if s and (s["fade"] or s["deflicker"] or s["stabilize"]) and measured[0] is not scene:
                measured = (scene, measure(source, info, scene, check, p["frames"]))
            if s and s["colorize"]:
                before = folder / f"colors-{n - 1:05d}.npz"
                colors = Colors(sessions["colorize"],
                                np.load(before) if a > scene["start"] and before.exists() else None)
            part = folder / "current.mp4"
            in_size = size if s and s["enhance"] else (info["width"], info["height"])
            out = video.Writer(part, in_size, size, out_fps, _finish(s), export)
            shown = done * factor

            def show(picture):
                nonlocal shown
                for _ in range(copies(shown)):
                    out.write(picture)
                shown += 1

            try:
                stop = b + 1 if factor > 1 and b < scene["end"] else b  # one more, to have something to move towards
                held, count = None, 0
                for frame in frames(sessions, job, scene, a, stop, measured[1] or {}, colors, check):
                    if factor > 1:
                        if held is not None:
                            show(held)
                            show(interpolate(held, frame))
                        held = frame
                    else:
                        show(frame)
                    count += 1
                    if count <= b - a:
                        progress(done + count, total)
                    if colors and count == b - a:
                        np.savez(state, ab=colors.ab, gray=colors.gray)
                if factor > 1 and stop == b:
                    show(held)
                    show(held)
                out.close()
            except BaseException:
                out.abort()
                raise
            os.replace(part, path)
            (folder / f"colors-{n - 1:05d}.npz").unlink(missing_ok=True)
        done += b - a
        progress(done, total)

    out_dir = Path(job["out_dir"])
    out_dir.mkdir(parents=True, exist_ok=True)
    whole = sum(s["end"] - s["start"] for s in p["scenes"]) == info["frames"]
    rate = Fraction(info["fps"])
    spans = None if whole else [(float(s["start"] / rate), float(s["end"] / rate)) for s in p["scenes"]]
    side = out_dir / f".job-{job['id']}.part"
    try:
        heard, facts = source, info
        if restores_sound(p):
            heard = folder / "sound.m4a"  # the whole sound, so that it keeps its place next to the picture
            if not heard.exists():
                part = folder / "sound.part"
                sound.make(models_, source, p["sound_info"], p["sound"], part, folder, lambda d: None, check, metadata=False)
                os.replace(part, heard)
            facts = {**info, "audio": "aac"}
        elif export.get("audio", "keep") == "none":
            facts = {**info, "audio": None}
        video.join(files, source if facts is info else heard, facts, spans, side, folder, export.get("codec") == "h265")
        written = video.count_frames(side)
        if written != expected:
            raise JobError(f"The finished video has {written} frames instead of {expected}. It was not saved.", "OUTPUT_INVALID")
        seconds, length = float(expected / out_fps), video.probe(side)["duration"]
        longest = max(seconds, info["duration"]) if whole else seconds  # copied sound can outlast the picture
        if not seconds - 1 <= length <= longest + 1:
            raise JobError(f"Picture and sound do not have the same length ({length:.1f} s instead of {seconds:.1f} s). "
                           "The video was not saved.", "OUTPUT_INVALID")
        final = free_name(out_dir, f"{source.stem}_restored", ".mp4")
        os.replace(side, final)
    finally:
        side.unlink(missing_ok=True)
    return final


def preview(sessions, job, progress, check):
    """One finished frame, made exactly like the video, and the time it took."""
    p, folder = job["params"], Path(job["params"]["folder"])
    scene, n = p["scenes"][0], p["frame"]
    s, info = scene["settings"], p["info"]
    progress(0, 3)
    m = measure(job["source"], info, scene, check, p["frames"]) if s["fade"] or s["deflicker"] or s["stabilize"] else {}
    progress(1, 3)
    sessions = _sessions(sessions)
    colors = Colors(sessions["colorize"]) if s["colorize"] else None
    start = time.perf_counter()
    frame = next(frames(sessions, job, scene, n, n + 1, m, colors, check))
    seconds = time.perf_counter() - start
    progress(2, 3)
    size = output_size(info, p.get("height"))
    part, out = Path(job["temp"]) / "p.mp4", folder / f"preview-{job['id']}.png"
    w = video.Writer(part, frame.shape[1::-1], size, 25, _finish(s))
    w.write(frame)
    w.close()
    folder.mkdir(parents=True, exist_ok=True)
    video.run_ffmpeg(["-i", part, "-frames:v", "1", "-vf", "scale=in_color_matrix=bt709", out])
    for old in folder.glob("preview-*.png"):
        if old != out:
            old.unlink(missing_ok=True)
    (folder / f"preview-{job['id']}.json").write_text(json.dumps({"seconds": seconds}))
    progress(3, 3)
    return out


def rebuild(source, info, start, end, target):
    """Replaces damaged frames start..end - 1 with frames made from the good ones on both sides."""
    before = next(video.read(source, info, start - 1, 1)) if start > 0 else None
    after = None
    if end < info["frames"]:
        try:
            after = next(video.read(source, info, end, 1))
        except JobError:
            pass
    if before is None and after is None:
        raise JobError("There is no good frame next to these frames.", "NOTHING_TO_DO")
    out = {}
    for n in range(start, end):
        if before is None or after is None:
            frame = before if after is None else after
        else:
            frame = interpolate(before, after, (n - start + 1) / (end - start + 1))
        path = free_name(target, f"frame-{n:06d}_rebuilt", ".png")
        Image.fromarray(frame).save(path, "PNG", compress_level=3)
        out[n] = str(path)
    return out
