"""What each job type runs. Add a feature here, with its own module and model."""
from collections import namedtuple

from . import colorize, repair, upscale

# gpu: may use DirectML when this PC passed the test. low_memory: see models/manifest.json.
Task = namedtuple("Task", "module model gpu low_memory")
TASKS = {
    "photo_upscale": Task(upscale, "realesr-general-x4v3", True, False),
    "photo_repair": Task(repair, "lama-opencv", False, False),
    "photo_colorize": Task(colorize, "ddcolor-tiny-fp16", False, True),
}
