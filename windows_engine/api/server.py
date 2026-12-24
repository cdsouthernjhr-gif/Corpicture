"""Starts the backend. The desktop app runs:  python -m windows_engine.api.server

The first line on stdout is JSON with the port and token. RESTOREAI_PARENT_PID names the
app's process; the backend stops when that process is gone.
"""
import faulthandler
import json
import os
import secrets
import socket
import sys
import time

BEGAN = time.monotonic()
if __name__ == "__main__":  # a slow or stuck start writes where it is; the app shows it when it gives up
    faulthandler.dump_traceback_later(60, repeat=True)

import uvicorn  # noqa: E402

from ai_engine.core import parent  # noqa: E402
from ai_engine.core.paths import data_dir  # noqa: E402

from ..processing.jobs import JobQueue  # noqa: E402
from ..storage.db import open_database  # noqa: E402
from ..storage.temp import GB  # noqa: E402
from .app import create_app, log  # noqa: E402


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
        db, _ = open_database(data)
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
    faulthandler.cancel_dump_traceback_later()
    log.info("ready after %.1f s", time.monotonic() - BEGAN)
    print(json.dumps({"port": sock.getsockname()[1], "token": token}), flush=True)
    server.run(sockets=[sock])
    lock.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
