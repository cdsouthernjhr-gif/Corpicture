"""User settings with defaults for a 16 GB PC with a hard disk."""
from pathlib import Path

from pydantic import BaseModel, ConfigDict, Field, field_validator


class Settings(BaseModel):
    model_config = ConfigDict(extra="forbid")

    provider: str = Field("auto", pattern="^(auto|cpu|gpu)$")
    profile: str = Field("auto", pattern="^(auto|lite|balanced)$")
    threads: int = Field(0, ge=0, le=64)  # 0 = number of physical cores
    ram_limit_gb: float = Field(4, ge=1, le=12)
    temp_limit_gb: float = Field(10, ge=1, le=500)
    temp_dir: str = ""  # empty = inside the data folder
    output_dir: str = ""

    @field_validator("temp_dir", "output_dir")
    @classmethod
    def usable_folder(cls, value):
        if value:
            path = Path(value)
            if not path.is_absolute():
                raise ValueError("must be a full path")
            path.mkdir(parents=True, exist_ok=True)
        return value


def load(db):
    return Settings(**db.setting("settings", {}))


def save(db, settings):
    db.set_setting("settings", settings.model_dump())
