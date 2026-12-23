"""Starts the backend. The desktop app runs:  python -m windows_engine.api.server

The first line on stdout is JSON with the port and token. RESTOREAI_PARENT_PID names the
app's process; the backend stops when that process is gone.
"""
import json
import os
import secrets
import socket
import sys

import uvicorn

from ai_engine.core import parent
from ai_engine.core.paths import data_dir

from ..processing.jobs import JobQueue
from ..storage.db import Database
from ..storage.temp import GB
from .app import create_app


def lock_data(folder):
    """Only one backend may use the data folder: two queues would run the same jobs."""
    f = open(folder / "backend.lock", "a+")
    try:
        if os.name == "nt":
            import msvcrt
            f.seek(0)
            msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        f.close()
        return None
    return f


def main():
    data = data_dir()
    lock = lock_data(data)
    if not lock:
        print(json.dumps({"error": "RestoreAI Studio is already running."}), flush=True)
        return 5
    if "--clean-temp" in sys.argv:
        db = Database(data / "restoreai.db")
        store = JobQueue(db, None, None, data, lambda _: None).store()  # its start-up removes unneeded files
        print(f"Temporary files left for unfinished jobs: {store.used() / GB:.2f} GB in {store.root}")
        db.close()
        return 0
    token = secrets.token_urlsafe(32)
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    server = uvicorn.Server(uvicorn.Config(create_app(data, token), log_level="warning", access_log=False,
                                           timeout_graceful_shutdown=3))

    if os.environ.get("RESTOREAI_PARENT_PID"):
        parent.watch(int(os.environ["RESTOREAI_PARENT_PID"]), lambda: setattr(server, "should_exit", True))
    sock.listen()
    print(json.dumps({"port": sock.getsockname()[1], "token": token}), flush=True)
    server.run(sockets=[sock])
    lock.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
