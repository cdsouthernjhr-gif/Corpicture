"""Restores faces with a generative model. The result is a plausible face, not recovered fact."""
import cv2
import numpy as np
from PIL import Image

from ..core.errors import JobError
from ..core.imaging import load_image, save_result
from ..core.paths import MODELS

DETECTOR = MODELS / "bundled" / "face_detection_yunet_2023mar.onnx"
SIZE = 512
MIN_FACE = 16
SMALL = 48  # below this width the model mostly invents the face; the app leaves these out unless chosen
MAX_FACES = 60
# Where eyes, nose and mouth corners must be in the 512 px face the models were trained on (FFHQ).
TEMPLATE = np.float32([[192.98138, 239.94708], [318.90277, 240.1936], [256.63416, 314.01935],
                       [201.26117, 371.41043], [313.08905, 371.15118]])


def detect(rgb):
    """Faces as {"box": [x, y, w, h], "points": 5 x [x, y], "score"} in photo pixels, left to right."""
    h, w = rgb.shape[:2]
    found = []
    # The detector finds faces of about 10 to 300 px, so large photos are searched at two sizes.
    for limit in (640, 1600):
        scale = min(1.0, limit / max(h, w))
        small = cv2.resize(rgb, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA) if scale < 1 else rgb
        net = cv2.FaceDetectorYN.create(str(DETECTOR), "", (small.shape[1], small.shape[0]), 0.7, 0.3, 500)
        _, rows = net.detect(cv2.cvtColor(small, cv2.COLOR_RGB2BGR))
        for r in rows if rows is not None else []:
            r[:14] /= scale
            if min(r[2], r[3]) >= MIN_FACE:
                found.append(r)
        if scale == 1:
            break
    found.sort(key=lambda r: -r[14])
    faces = []
    for r in found:
        cx, cy = r[0] + r[2] / 2, r[1] + r[3] / 2
        if any(abs(cx - f["box"][0] - f["box"][2] / 2) < f["box"][2] / 2 and
               abs(cy - f["box"][1] - f["box"][3] / 2) < f["box"][3] / 2 for f in faces):
            continue  # the same face, found at the other size
        faces.append({"box": [round(float(v), 1) for v in r[:4]], "points": r[4:14].reshape(5, 2).tolist(),
                      "score": round(float(r[14]), 3), "small": bool(r[2] < SMALL)})
    return sorted(faces[:MAX_FACES], key=lambda f: f["box"][0])


def restore_face(session, rgb, points, strength):
    """Changes one face in rgb, in place."""
    matrix, _ = cv2.estimateAffinePartial2D(np.float32(points), TEMPLATE, method=cv2.LMEDS)
    if matrix is None:
        return
    shrink = float(np.hypot(matrix[0, 0], matrix[1, 0]))  # face pixels per photo pixel
    source = rgb
    if shrink < 0.5:  # large face: smooth first, or the small version shows false patterns
        source = cv2.GaussianBlur(rgb, (0, 0), 0.35 / shrink)
    face = cv2.warpAffine(source, matrix, (SIZE, SIZE), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
    x = {"input": (face.astype(np.float32).transpose(2, 0, 1)[None] / 127.5) - 1}
    out = session.run(["output"], x)[0][0].transpose(1, 2, 0)
    out = (np.clip(out, -1, 1) + 1) * 127.5

    mask = np.zeros((SIZE, SIZE), np.float32)
    mask[40:-40, 40:-40] = 1
    mask = cv2.GaussianBlur(mask, (0, 0), 14) * strength
    h, w = rgb.shape[:2]
    back = cv2.invertAffineTransform(matrix)
    corners = np.float32([[0, 0, 1], [SIZE, 0, 1], [0, SIZE, 1], [SIZE, SIZE, 1]]) @ back.T
    x0, y0 = np.maximum(np.floor(corners.min(0)).astype(int), 0)
    x1, y1 = np.minimum(np.ceil(corners.max(0)).astype(int), (w, h))
    back[:, 2] -= (x0, y0)
    if shrink > 2:  # small face: smooth before making it smaller again
        out = cv2.GaussianBlur(out, (0, 0), 0.35 * shrink)
    size = (int(x1 - x0), int(y1 - y0))
    out = cv2.warpAffine(out, back, size, flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    mask = cv2.warpAffine(mask, back, size, flags=cv2.INTER_LINEAR)[..., None]
    part = rgb[y0:y1, x0:x1]
    part[:] = (part * (1 - mask) + out * mask + 0.5).clip(0, 255).astype(np.uint8)


def run(session, job, progress, check):
    p = job["params"]
    rgb = load_image(job["source"]).copy()
    faces = detect(rgb)
    if not faces:
        raise JobError("No face was found in this photo.", "NOTHING_TO_DO")
    faces = [f for i, f in enumerate(faces) if (not f["small"] if p["faces"] is None else i in p["faces"])]
    if not faces:
        raise JobError("No face is selected.", "NOTHING_TO_DO")
    gray = not np.any(np.ptp(rgb[::4, ::4].astype(np.int16), axis=2) > 6)
    for i, f in enumerate(faces):
        check()
        restore_face(session, rgb, f["points"], p["strength"])
        progress(i + 1, len(faces))
    if gray:  # the model may add colour to a black-and-white photo
        rgb = np.repeat(cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)[..., None], 3, axis=2)
    return save_result(Image.fromarray(rgb), job["out_dir"], job["source"], "face", f"job-{job['id']}",
                       "Faces were rebuilt by AI. They may not show how the person really looked.")


def ram_bytes(width, height):
    return width * height * 20 + 1500 * 1024**2
