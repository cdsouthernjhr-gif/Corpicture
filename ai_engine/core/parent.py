"""Ends this process when the one that started it is gone.

It polls the parent's process id. Waiting for stdin to close would be simpler, but on
Windows a pending read on stdin blocks child processes and DLLs (NumPy) that look at it.
"""
import threading
import time

import psutil


def watch(pid, on_gone):
    try:
        parent = psutil.Process(pid)
    except psutil.NoSuchProcess:
        on_gone()
        return

    def loop():
        while parent.is_running():  # also false when the id was reused
            time.sleep(1)
        on_gone()

    threading.Thread(target=loop, daemon=True).start()
