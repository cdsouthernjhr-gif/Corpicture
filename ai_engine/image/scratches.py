"""Finds scratches, cracks, dust and torn places in a photo, for the user to check before a repair.

A small network marks what looks like damage to the print. It was trained on photos that were damaged by a program
(tools/scratch_model), so it knows cracks that bend and branch, and leaves most edges, hair and lips alone.
"""
import cv2
import numpy as np

from ..core.paths import MODELS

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


def find_damage(rgb, sensitivity=0.5):
    """A mask (0 or 255) of what is probably damage. It can miss some and can be wrong, so the user must check it."""
    h, w = rgb.shape[:2]
    p = chance(rgb)
    limit = 0.9 - 0.8 * sensitivity
    # Sure places, and the less sure pixels that hang together with them: the thin ends of a crack.
    _, labels = cv2.connectedComponents((p > limit * 0.5).astype(np.uint8), connectivity=8)
    sure = np.bincount(labels[p > limit], minlength=labels.max() + 1) >= 4
    sure[0] = False
    found = cv2.dilate(sure[labels].astype(np.uint8), np.ones((3, 3), np.uint8))  # also the soft edge of the damage
    return cv2.resize(found, (w, h), interpolation=cv2.INTER_NEAREST) * 255
