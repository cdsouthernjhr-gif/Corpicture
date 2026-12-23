"""How long work will take on this PC, from what was measured here. Without a measurement there is no answer."""
import json
from statistics import median

FIXED = {"photo_repair", "photo_colorize", "photo_face"}  # the model sees a small picture, so size matters little
KNOWN = FIXED | {"photo_upscale", "photo_edit", "audio_restore", "video_restore"}


def amount(job_type, facts, params):
    """The size of the work in units that take about the same time each, or None when the facts are missing."""
    if job_type.startswith("audio"):
        return facts.get("seconds") or None
    w, h = facts.get("width"), facts.get("height")
    if not w or not h:
        return None
    millions = w * h / 1e6
    if job_type == "video_restore":
        frames = sum(s["end"] - s["start"] for s in params["scenes"] if s["settings"] and "end" in s) or facts.get("frames")
        return millions * frames * params.get("fps_factor", 1) if frames else None
    return 1 + 0.2 * millions if job_type in FIXED else millions


def variant(job_type, params):
    """Only work with the same steps is compared."""
    if job_type == "audio_restore":
        p = params["sound"]
        return p["noise"] if p["strength"] else "off"
    if job_type == "video_restore":
        chosen = [s["settings"] for s in params["scenes"] if s["settings"]]
        return sorted({k for s in chosen for k, v in s.items() if v and k in ("enhance", "colorize", "stabilize", "deflicker", "denoise")})
    return None


def _name(job_type, params):
    return f"{job_type} {json.dumps(variant(job_type, params))}"


def learn(db, job_type, facts, params, took):
    """Keeps the speed of finished work. It stays when the project is deleted; it says nothing about the file."""
    size = amount(job_type, facts, params) if job_type in KNOWN else None
    if size and took:
        speeds = db.setting("speeds", {})
        name = _name(job_type, params)
        speeds[name] = [took / size, *speeds.get(name, [])][:5]
        db.set_setting("speeds", speeds)


def seconds(db, hardware, job_type, facts, params):
    """(seconds, where that comes from): 'history', 'test' or None."""
    size = amount(job_type, facts, params)
    if not size:
        return None, None
    rates = db.setting("speeds", {}).get(_name(job_type, params))
    if rates:
        return median(rates) * size, "history"
    if job_type == "photo_upscale":  # the hardware test runs the same model
        tests = hardware.latest()["inference"] or {}
        for r in tests.get("results", []):
            if r["ok"] and r["provider"] == tests.get("selected"):
                tile = r["tiles"][-1]
                return tile["seconds"] / (tile["tile"] - 32) ** 2 * size * 1e6, "test"  # 32: the overlap of the tiles
    return None, None
