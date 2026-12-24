"""What each job type runs. Add a feature here, with its own module and model."""
from collections import namedtuple

from ..audio import restore as sound
from ..image import colorize, edit, faces, film, repair, tint, upscale
from ..video import movie, scenes

# gpu: may use DirectML when this PC passed the test. low_memory: see models/manifest.json.
Options = namedtuple("Options", "gpu low_memory")
MODELS = {
    "realesr-general-x4v3": Options(True, False),
    "lama-opencv": Options(False, False),
    "ddcolor-tiny-fp16": Options(False, True),
    "gfpgan-1.4": Options(False, True),
    "deepfilternet3": Options(False, False),
}

# models: the ids a job needs, or a function of its settings. Photo tasks get the one session (or None),
# video and audio tasks (timed) a dict of sessions.
Task = namedtuple("Task", "run ram models timed")
TASKS = {
    "photo_upscale": Task(upscale.run, upscale.ram_bytes, ["realesr-general-x4v3"], False),
    "photo_repair": Task(repair.run, repair.ram_bytes, ["lama-opencv"], False),
    "photo_colorize": Task(colorize.run, colorize.ram_bytes, ["ddcolor-tiny-fp16"], False),
    "photo_face": Task(faces.run, faces.ram_bytes, ["gfpgan-1.4"], False),
    "photo_tint": Task(tint.run, tint.ram_bytes, [], False),
    "photo_film": Task(film.run, film.ram_bytes, film.models, False),
    "photo_edit": Task(edit.run, edit.ram_bytes, [], False),
    "video_scenes": Task(scenes.run, scenes.ram_bytes, [], True),
    "video_preview": Task(movie.preview, movie.ram_bytes, movie.models, True),
    "video_restore": Task(movie.run, movie.ram_bytes, movie.models, True),
    "audio_preview": Task(sound.preview, sound.ram_bytes, sound.models, True),
    "audio_restore": Task(sound.run, sound.ram_bytes, sound.models, True),
}


def models_for(job_type, params):
    names = TASKS[job_type].models
    return names(params) if callable(names) else names
