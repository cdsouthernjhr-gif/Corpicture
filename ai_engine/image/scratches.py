"""Finds scratches, cracks, dust and torn places in a photo, for the user to check before a repair.

A small network marks what looks like damage to the print. It was trained on photos that were damaged by a program
(tools/scratch_model), so it knows cracks that bend and branch, and leaves most edges, hair and lips alone.
"""
import cv2
import numpy as np

from ..core.paths import MODELS
from . import faces

MODEL = MODELS / "bundled" / "scratch-finder-1.onnx"
SIDE = 1024  # longest side the network sees; the photos it learned from had this scale
LARGEST = 1.0  # enlarging a small photo makes its cracks too wide and soft for the network
STEP = 16  # the network halves the picture four times


def chance(rgb):
    """How likely each pixel is damage, 0 to 1, at the size the network works with."""
    import onnxruntime as ort
    h, w = rgb.shape[:2]
    k = min(LARGEST, SIDE / max(h, w))
    size = (max(STEP, round(w * k)), max(STEP, round(h * k)))
    small = cv2.resize(rgb, size, interpolation=cv2.INTER_AREA if k < 1 else cv2.INTER_CUBIC)
    down, right = -size[1] % STEP, -size[0] % STEP
    x = cv2.copyMakeBorder(small, 0, down, 0, right, cv2.BORDER_REPLICATE).astype(np.float32).transpose(2, 0, 1)[None] / 255
    options = ort.SessionOptions()
    options.log_severity_level = 3
    options.enable_cpu_mem_arena = False  # this can run inside the app's engine, which stays open
    session = ort.InferenceSession(str(MODEL), options, providers=["CPUExecutionProvider"])
    return session.run(None, {"image": x})[0][0, 0, :size[1], :size[0]]


def features(rgb, shape):
    """Where eyes and mouths are, in a picture of this shape."""
    area = np.zeros(shape, np.uint8)
    scale = shape[1] / rgb.shape[1]
    for face in faces.detect(rgb):
        a, b, _, c, d = np.float32(face["points"]) * scale
        eyes = float(np.linalg.norm(a - b))
        mouth = float(np.linalg.norm(c - d))
        for (x, y), rx, ry in ((a, eyes * 0.36, eyes * 0.32), (b, eyes * 0.36, eyes * 0.32), ((c + d) / 2, mouth * 0.75, eyes * 0.25)):
            cv2.ellipse(area, (int(x), int(y)), (int(rx) + 1, int(ry) + 1), 0, 0, 360, 1, -1)
    return area > 0


def find_damage(rgb, sensitivity=0.5):
    """A mask (0 or 255) of what is probably damage. It can miss some and can be wrong, so the user must check it."""
    h, w = rgb.shape[:2]
    p = chance(rgb)
    limit = 1 / (1 + np.exp(12 * sensitivity - 6))  # the network is mostly sure, so the steps are uneven: 0.92, 0.5, 0.03
    # Sure places, and the less sure pixels that hang together with them: the thin ends of a crack.
    _, labels = cv2.connectedComponents((p > limit * 0.5).astype(np.uint8), connectivity=8)
    sure = np.bincount(labels[p > limit], minlength=labels.max() + 1) >= 4
    # A mark that is only on an eye or a mouth is most likely wrong, and repairing it would ruin the face. A crack
    # through the face goes on outside, so it stays.
    inside = np.bincount(labels[features(rgb, p.shape)], minlength=labels.max() + 1)
    sure &= inside < 0.6 * np.bincount(labels.ravel())
    sure[0] = False
    found = cv2.dilate(sure[labels].astype(np.uint8), np.ones((3, 3), np.uint8))  # also the soft edge of the damage
    return cv2.resize(found, (w, h), interpolation=cv2.INTER_NEAREST) * 255
