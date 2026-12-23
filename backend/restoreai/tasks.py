"""What each job type runs. Add a feature here, with its own module and model."""
from collections import namedtuple

from . import colorize, faces, repair, tint, upscale

# model: None when the task needs no AI model. gpu: may use DirectML when this PC passed the test. low_memory: see models/manifest.json.
Task = namedtuple("Task", "module model gpu low_memory")
TASKS = {
    "photo_upscale": Task(upscale, "realesr-general-x4v3", True, False),
    "photo_repair": Task(repair, "lama-opencv", False, False),
    "photo_colorize": Task(colorize, "ddcolor-tiny-fp16", False, True),
    "photo_face": Task(faces, "gfpgan-1.4", False, True),
    "photo_tint": Task(tint, None, False, False),
}
