"""Temporary files: one folder per job, with a size limit and a free-space check."""
import re
import shutil
from pathlib import Path

GB = 1024**3
KEEP_FREE = 2 * GB  # never fill the disk to the last byte


class StorageError(Exception):
    pass


class TempStore:
    def __init__(self, root, limit_bytes):
        # Our own subfolder, so cleaning never touches other files in a folder the user picked.
        self.root = Path(root) / "restoreai-temp"
        self.root.mkdir(parents=True, exist_ok=True)
        self.limit = limit_bytes

    def _dirs(self):
        return [(int(m[1]), p) for p in self.root.iterdir()
                if p.is_dir() and not p.is_symlink() and (m := re.fullmatch(r"job-(\d+)", p.name))]

    def path(self, job_id):
        return self.root / f"job-{int(job_id)}"

    def used(self):
        return sum(f.stat().st_size for _, d in self._dirs() for f in d.rglob("*") if f.is_file())

    def free(self):
        return shutil.disk_usage(self.root).free

    def reserve(self, job_id, need):
        """Create the job's folder if `need` bytes fit, else raise StorageError."""
        folder = self.path(job_id)
        have = sum(f.stat().st_size for f in folder.rglob("*") if f.is_file()) if folder.exists() else 0
        extra = max(0, need - have)
        if self.used() + extra > self.limit:
            raise StorageError(f"This job needs {need / GB:.1f} GB of temporary space, above the limit of "
                               f"{self.limit / GB:.1f} GB. Clean temporary files or raise the limit in Settings.")
        if self.free() < extra + KEEP_FREE:
            raise StorageError(f"Not enough disk space: {self.free() / GB:.1f} GB free, "
                               f"{(extra + KEEP_FREE) / GB:.1f} GB needed on {self.root}.")
        folder.mkdir(exist_ok=True)
        return folder

    def remove(self, job_id):
        folder = self.path(job_id)
        if folder.exists():
            shutil.rmtree(folder)

    def clean(self, keep_ids):
        """Delete folders of jobs that no longer need them; returns the bytes freed."""
        before = self.used()
        for job_id, folder in self._dirs():
            if job_id not in keep_ids:
                shutil.rmtree(folder)
        return before - self.used()
