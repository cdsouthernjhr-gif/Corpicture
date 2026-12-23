"""Sends a photo through a cloud server in a container, the way the Windows app does it.
python tests/cloud_container.py CONTAINER PORT"""
import subprocess
import sys
import tempfile
from pathlib import Path

from fastapi.testclient import TestClient

from tests.test_backend import TOKEN, photo, wait
from windows_engine.api.app import create_app

name, port = sys.argv[1:]


def server(*words):
    return subprocess.run(["docker", "exec", name, "python", "-m", "cloud.job_service", *words], capture_output=True, text=True, check=True).stdout


folder = Path(tempfile.mkdtemp())
(folder / "app").mkdir()
code = server("pair").split("Code:")[1].split()[0]
with TestClient(create_app(folder / "app", TOKEN, scan_on_start=False), headers={"x-restoreai-token": TOKEN}) as c:
    r = c.post("/cloud/connection", json={"provider": "restoreai_server", "form": {"address": f"127.0.0.1:{port}", "code": code}})
    assert r.status_code == 200 and not r.json()["error"], r.text
    pid = c.post("/projects", json={"name": "A"}).json()["id"]
    media = c.post(f"/projects/{pid}/media", json={"path": str(photo(folder / "a.png"))}).json()
    job = c.post("/cloud/jobs", json={"media_id": media["id"], "type": "photo_upscale", "params": {"scale": 2}, "consent": True}).json()
    done = wait(c, job["id"], "done", "failed", seconds=120)
    assert done["status"] == "done", done
    print("done in the container in", done["stats"]["seconds"], "s:", Path(done["output_path"]).name)
    assert c.delete("/cloud/connection").json()["told"]
print(server("status"))
assert subprocess.run(["docker", "exec", name, "find", "/data/received", "/data/output", "-type", "f"], capture_output=True, text=True).stdout == ""
