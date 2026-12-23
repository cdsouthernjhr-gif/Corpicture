"""Where the program's files and the user's data live."""
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATABASE = ROOT / "database" / "migrations"
MODELS = ROOT / "models"
SCRIPTS = ROOT / "scripts"


def data_dir():
    """The user's data. RESTOREAI_DATA overrides it, for tests and portable use."""
    if os.environ.get("RESTOREAI_DATA"):
        path = Path(os.environ["RESTOREAI_DATA"])
    elif os.environ.get("LOCALAPPDATA"):
        path = Path(os.environ["LOCALAPPDATA"]) / "RestoreAI"
    else:
        path = Path.home() / ".local" / "share" / "RestoreAI"
    path.mkdir(parents=True, exist_ok=True)
    return path.resolve()
