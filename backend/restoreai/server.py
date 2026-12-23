"""Starts the backend. The desktop app runs:  python -m restoreai.server

The first line on stdout is JSON with the port and token. The backend stops when its
stdin closes, so it never stays behind after the app ends.
"""
import json
import os
import secrets
import socket
import sys
import threading

import uvicorn

from .api import create_app
from .db import Database
from .jobs import JobQueue
from .paths import data_dir
from .storage import GB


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
        store = JobQueue(db, None, data, lambda _: None).store()  # its start-up removes unneeded files
        print(f"Temporary files left for unfinished jobs: {store.used() / GB:.2f} GB in {store.root}")
        db.close()
        return 0
    token = secrets.token_urlsafe(32)
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    server = uvicorn.Server(uvicorn.Config(create_app(data, token), log_level="warning", access_log=False,
                                           timeout_graceful_shutdown=3))

    def watch_parent():
        sys.stdin.read()
        server.should_exit = True

    threading.Thread(target=watch_parent, daemon=True).start()
    sock.listen()
    print(json.dumps({"port": sock.getsockname()[1], "token": token}), flush=True)
    server.run(sockets=[sock])
    lock.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
