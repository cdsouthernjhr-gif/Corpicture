"""The Device Bridge, used the way a phone uses it: over TLS on a real port."""
import hashlib
import http.client
import json
import secrets
import socket
import ssl
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from tests.test_backend import TOKEN, photo, wait
from windows_engine.api.app import create_app
from windows_engine.device_bridge import server as bridge_server
from windows_engine.device_bridge import transfers
from windows_engine.device_bridge.pairing import proof




class Phone:
    def __init__(self, port, name="Test phone"):
        self.port, self.id, self.name, self.token = port, secrets.token_hex(16), name, None
        context = ssl.create_default_context()
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        self.context, self.seen = context, None

    def send(self, method, path, body=None, raw=False):
        con = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.context, timeout=30)
        try:
            data = body if isinstance(body, bytes) or body is None else json.dumps(body).encode()
            con.request(method, path, data, {"Authorization": f"Bearer {self.token}"} if self.token else {})
            self.seen = hashlib.sha256(con.sock.getpeercert(True)).hexdigest()
            answer = con.getresponse()
            data = answer.read()
            return answer.status, data if raw and answer.status == 200 else json.loads(data or b"null")
        finally:
            con.close()

    def pair(self, code, seen=None):
        mine = secrets.token_hex(16)
        status, first = self.send("POST", "/v1/pair", {"id": self.id, "name": self.name, "nonce": mine})
        if status != 200:
            return status, first
        parts, nonces = [seen or self.seen, first["id"], first["name"], self.id, self.name], [mine, first["nonce"]]
        status, answer = self.send("POST", f"/v1/pair/{first['session']}", {"proof": proof(code, "phone", parts, nonces)})
        if status == 200:
            assert answer["proof"] == proof(code, "pc", parts, nonces)
            self.token = answer["token"]
        return status, answer

    def job(self, file, kind, job_type, params=None, name=None, key=None):
        data = file.read_bytes()
        return data, {"key": key or f"job-{secrets.token_hex(6)}", "name": name or file.name, "kind": kind, "size": len(data),
                      "sha256": hashlib.sha256(data).hexdigest(), "type": job_type, "params": params or {}}

    def upload(self, data, spec, piece=20_000):
        status, state = self.send("POST", "/v1/jobs", spec)
        assert status == 200, state
        at = state["received"]
        while at < len(data):
            status, answer = self.send("PUT", f"/v1/jobs/{spec['key']}/data?offset={at}", data[at:at + piece])
            assert status == 200, answer
            at = answer["received"]

    def wait(self, key, *wanted, seconds=90):
        ends = time.monotonic() + seconds
        while time.monotonic() < ends:
            _, state = self.send("GET", f"/v1/jobs/{key}")
            if state["status"] in wanted and (state["status"] != "done" or state["result"]):
                return state
            time.sleep(0.1)
        raise AssertionError(state)

    def result(self, key, info):
        data = b""
        while len(data) < info["size"]:
            status, piece = self.send("GET", f"/v1/jobs/{key}/result?offset={len(data)}", raw=True)
            assert status == 200 and piece
            data += piece
        assert hashlib.sha256(data).hexdigest() == info["sha256"]
        return data


@pytest.fixture
def pc(tmp_path):
    with TestClient(create_app(tmp_path / "data" if (tmp_path / "data").mkdir() is None else None, TOKEN, scan_on_start=False,
                               bridge_at={"host": "127.0.0.1", "port": 0})) as c:
        c.headers["x-restoreai-token"] = TOKEN
        yield c


def switch_on(c):
    r = c.put("/bridge", json={"enabled": True})
    assert r.status_code == 200, r.text
    return r.json()


def paired(c, name="Test phone"):
    phone = Phone(switch_on(c)["port"], name)
    code = c.post("/bridge/pairing").json()["pairing"]["code"]
    assert phone.pair(code)[0] == 200
    return phone


def test_off_until_the_user_switches_it_on(pc):
    status = pc.get("/bridge").json()
    assert not status["enabled"] and not status["running"] and status["port"] is None and status["devices"] == []
    assert pc.post("/bridge/pairing").status_code == 409
    port = switch_on(pc)["port"]
    with socket.create_connection(("127.0.0.1", port), 5):
        pass
    assert Phone(port).send("GET", "/v1/pc")[0] == 403
    assert not pc.put("/bridge", json={"enabled": False}).json()["running"]
    with pytest.raises(OSError):
        socket.create_connection(("127.0.0.1", port), 2)


def test_only_tls_is_answered(pc):
    con = http.client.HTTPConnection("127.0.0.1", switch_on(pc)["port"], timeout=5)
    with pytest.raises((http.client.HTTPException, OSError)):
        con.request("GET", "/v1/pc")
        con.getresponse()


def test_local_api_is_not_reachable_through_the_bridge(pc):
    phone = paired(pc)
    for path in ("/projects", "/settings", "/jobs", "/bridge", "/health"):
        assert phone.send("GET", path)[0] == 404


def test_pairing(pc):
    phone = Phone(switch_on(pc)["port"], "Telefon Ibu")
    assert phone.pair("AAAAAAAA")[1]["code"] == "PAIRING_CLOSED"
    pairing = pc.post("/bridge/pairing").json()["pairing"]
    assert len(pairing["code"]) == 8 and pairing["code"] in pairing["link"] and 290 < pairing["seconds_left"] <= 300
    assert phone.pair("AAAAAAAA")[1]["code"] == "PAIRING_FAILED"
    # Somebody in between shows the phone another certificate, so the phone's proof does not fit here.
    assert phone.pair(pairing["code"], seen="0" * 64)[1]["code"] == "PAIRING_FAILED"
    assert phone.send("GET", "/v1/pc")[0] == 403
    status, _ = phone.pair(pairing["code"])
    assert status == 200
    about = phone.send("GET", "/v1/pc")[1]
    assert about["name"] and about["functions"]["photo_edit"]["ready"] and about["functions"]["photo_face"]["missing"]
    listed = pc.get("/bridge").json()
    assert [d["name"] for d in listed["devices"]] == ["Telefon Ibu"] and listed["pairing"] is None
    assert Phone(phone.port).pair(pairing["code"])[1]["code"] == "PAIRING_CLOSED"  # one code, one phone
    stored = pc.app.state.db.one("SELECT * FROM paired_devices")
    assert phone.token not in json.dumps(stored)  # only a hash
    assert phone.token not in "".join(p.read_text(errors="replace") for p in (pc.app.state.queue.data / "logs").glob("*"))


def test_code_ends_after_five_tries_and_after_five_minutes(pc, monkeypatch):
    phone = Phone(switch_on(pc)["port"])
    code = pc.post("/bridge/pairing").json()["pairing"]["code"]
    for _ in range(5):
        assert phone.pair("AAAAAAAA")[1]["code"] == "PAIRING_FAILED"
    assert phone.pair(code)[1]["code"] == "PAIRING_CLOSED"
    code = pc.post("/bridge/pairing").json()["pairing"]["code"]
    pc.app.state.bridge.pairing.ends -= 301
    assert phone.pair(code)[1]["code"] == "PAIRING_CLOSED"


def test_photo_there_and_back(pc, tmp_path):
    phone = paired(pc)
    data, spec = phone.job(photo(tmp_path / "Ibu 1970.png"), "photo", "photo_edit", {"brightness": 0.2})
    phone.upload(data, spec)
    state = phone.wait(spec["key"], "done")
    out = tmp_path / "back.png"
    out.write_bytes(phone.result(spec["key"], state["result"]))
    with Image.open(out) as im:
        assert im.size == (150, 110)
    job = pc.get("/jobs").json()[0]
    assert job["type"] == "photo_edit" and job["device_id"] == phone.id
    assert [p["name"] for p in pc.get("/projects").json()] == ["From Test phone"]
    phone.send("POST", f"/v1/jobs/{spec['key']}/received")
    # Nothing of the phone stays on the PC, except the line in the list.
    root = pc.app.state.queue.data
    assert not list((root / "received").rglob("*.*")) and not list((root / "output").rglob("*.*"))
    assert pc.get("/jobs").json() == [] and pc.get("/projects").json() == []
    assert pc.get("/bridge").json()["jobs"][0]["status"] == "delivered"


def test_files_stay_when_the_user_wants_it(pc, tmp_path):
    phone = paired(pc)
    pc.put("/bridge", json={"keep_files": True})
    data, spec = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    phone.upload(data, spec)
    phone.wait(spec["key"], "done")
    phone.send("POST", f"/v1/jobs/{spec['key']}/received")
    project = pc.get(f"/projects/{pc.get('/projects').json()[0]['id']}").json()
    assert not project["media"][0]["missing"] and project["jobs"][0]["status"] == "done"


def test_work_of_the_pc_user_with_a_file_from_a_phone_stays(pc, tmp_path):
    phone = paired(pc)
    data, spec = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    phone.upload(data, spec)
    phone.wait(spec["key"], "done")
    media = pc.get(f"/projects/{pc.get('/projects').json()[0]['id']}").json()["media"][0]
    own = pc.post("/jobs", json={"media_id": media["id"], "type": "photo_edit", "params": {"contrast": 0.3}}).json()
    own = wait(pc, own["id"], "done")
    phone.send("POST", f"/v1/jobs/{spec['key']}/received")
    assert Path(own["output_path"]).is_file() and Path(media["path"]).is_file()
    assert pc.get("/bridge").json()["jobs"][0]["status"] == "delivered"


def test_upload_goes_on_after_a_lost_connection_and_a_restart(tmp_path):
    folder = tmp_path / "data"
    folder.mkdir()
    at = {"bridge_at": {"host": "127.0.0.1", "port": 0}}
    with TestClient(create_app(folder, TOKEN, scan_on_start=False, **at)) as c:
        c.headers["x-restoreai-token"] = TOKEN
        phone = paired(c)
        data, spec = phone.job(photo(tmp_path / "a.png", 400, 300), "photo", "photo_edit")
        assert len(data) > 30_000
        phone.send("POST", "/v1/jobs", spec)
        first = data[:10_000]
        assert phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=0", first)[1] == {"received": 10_000}
        assert phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=0", first)[1] == {"received": 10_000}  # sent twice
        assert phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=20000", first)[1] == {"received": 10_000}  # a gap
        assert phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=10000", b"x" * len(data))[1]["code"] == "INVALID_INPUT"
        con = socket.create_connection(("127.0.0.1", phone.port))  # the Wi-Fi ends in the middle of a piece
        tls = phone.context.wrap_socket(con)
        tls.sendall(f"PUT /v1/jobs/{spec['key']}/data?offset=10000 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {phone.token}\r\n"
                    "Content-Length: 9000\r\n\r\n".encode() + data[10_000:12_000])
        tls.close()
        time.sleep(0.3)
        assert phone.send("GET", f"/v1/jobs/{spec['key']}")[1]["received"] == 10_000
    with TestClient(create_app(folder, TOKEN, scan_on_start=False, **at)) as c:  # the app was closed and opened
        c.headers["x-restoreai-token"] = TOKEN
        phone.port = c.get("/bridge").json()["port"]  # it is on again by itself
        assert phone.send("POST", "/v1/jobs", spec)[1]["received"] == 10_000
        phone.upload(data, spec)
        state = phone.wait(spec["key"], "done")
        phone.result(spec["key"], state["result"])


def test_damaged_upload_starts_again(pc, tmp_path):
    phone = paired(pc)
    data, spec = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    phone.upload(b"\0" + data[1:], spec)
    assert phone.wait(spec["key"], "uploading")["received"] == 0
    phone.upload(data, spec)
    phone.wait(spec["key"], "done")


def test_what_the_pc_refuses(pc, tmp_path, monkeypatch):
    phone = paired(pc)
    data, good = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")

    def code(**changes):
        status, answer = phone.send("POST", "/v1/jobs", {**good, **changes})
        assert status >= 400
        return answer["code"]

    assert code(type="photo_face") == "MODEL_MISSING"
    assert code(type="video_scenes") == "NOT_SUPPORTED"
    assert code(type="audio_restore") == "NOT_SUPPORTED"
    assert code(name="run.exe") == "UNSUPPORTED_FILE"
    assert code(size=2 << 30) == "FILE_TOO_LARGE"
    assert code(params={"brightness": 7}) == "INVALID_INPUT"
    assert code(key="../../x") == "INVALID_INPUT"
    assert phone.send("POST", "/v1/jobs", b"[1")[0] == 422
    assert phone.send("POST", "/v1/jobs", b" " * (5 << 20))[0] == 413
    monkeypatch.setattr(transfers.Transfers, "free", lambda _: 1000)
    assert code() == "INSUFFICIENT_STORAGE"
    monkeypatch.undo()
    assert not list((pc.app.state.queue.data / "received").glob("*"))
    # The name says photo, the content does not.
    text = tmp_path / "b.png"
    text.write_text("no photo " * 100)
    data, spec = phone.job(text, "photo", "photo_edit")
    phone.upload(data, spec)
    assert phone.wait(spec["key"], "failed")["error"]
    assert pc.get("/projects").json() == []


@pytest.mark.parametrize("name, safe", [("..\\..\\Windows\\a.png", "a.png"), ("/etc/passwd.jpg", "passwd.jpg"), ("con.png", "_con.png"),
                                        ("a:b|c?.png", "a_b_c_.png"), ("...", "file"), ("x" * 300 + ".png", "x" * 100 + ".png")])
def test_file_names_stay_in_their_folder(name, safe):
    assert transfers.safe_name(name) == safe


def test_a_phone_cannot_choose_a_folder(pc, tmp_path):
    check = pc.app.state.bridge.transfers.actions.check
    assert check("video_restore", {"export": {"folder": str(tmp_path)}})[0]["export"]["folder"] == ""
    assert "folder" not in check("audio_restore", {"folder": str(tmp_path)})[0]


def test_phones_do_not_see_each_other(pc, tmp_path):
    one, two = paired(pc, "One"), paired(pc, "Two")
    data, spec = one.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    one.upload(data, spec)
    one.wait(spec["key"], "done")
    for method, path in (("GET", ""), ("GET", "/result?offset=0"), ("POST", "/cancel"), ("PUT", "/data?offset=0")):
        assert two.send(method, f"/v1/jobs/{spec['key']}{path}")[0] == 404


def test_removed_phone_is_refused_at_once(pc, tmp_path):
    phone = paired(pc)
    data, spec = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    phone.send("POST", "/v1/jobs", spec)
    phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=0", data[:5000])
    assert pc.delete(f"/bridge/devices/{phone.id}").json()["devices"] == []
    assert phone.send("PUT", f"/v1/jobs/{spec['key']}/data?offset=5000", data[5000:])[1]["code"] == "NOT_PAIRED"
    assert phone.send("GET", f"/v1/jobs/{spec['key']}")[0] == 403
    assert not list((pc.app.state.queue.data / "received").glob("*"))
    other = paired(pc)  # or the phone itself leaves
    assert other.send("DELETE", "/v1/pc")[0] == 200
    assert other.send("GET", "/v1/pc")[0] == 403 and pc.get("/bridge").json()["devices"] == []


def test_cancel_a_running_job(pc, tmp_path, monkeypatch):
    phone = paired(pc)
    import sys
    monkeypatch.setattr(type(pc.app.state.queue), "worker_command",
                        staticmethod(lambda: [sys.executable, "-c", "import time; time.sleep(60)"]))
    data, spec = phone.job(photo(tmp_path / "a.png"), "photo", "photo_edit")
    phone.upload(data, spec)
    phone.wait(spec["key"], "running")
    began = time.monotonic()
    assert phone.send("POST", f"/v1/jobs/{spec['key']}/cancel")[0] == 200
    assert time.monotonic() - began < 10
    assert phone.send("GET", f"/v1/jobs/{spec['key']}")[1]["status"] == "cancelled"
    assert pc.get("/jobs").json() == []
    monkeypatch.undo()
    phone.upload(data, spec)  # the same work once more
    phone.wait(spec["key"], "done")


def test_video_and_sound(pc, tmp_path):
    from ai_engine.video.media import run_ffmpeg
    clip, sound = tmp_path / "clip.mp4", tmp_path / "talk.wav"
    run_ffmpeg(["-f", "lavfi", "-i", "testsrc=s=160x120:r=25:d=1.5", "-f", "lavfi", "-i", "sine=440:d=1.5", "-pix_fmt", "yuv420p",
                "-c:v", "libx264", "-c:a", "aac", clip])
    run_ffmpeg(["-f", "lavfi", "-i", "sine=440:d=2", sound])
    phone = paired(pc)
    data, spec = phone.job(clip, "video", "video_restore", {"settings": {"denoise": 1}, "export": {"quality": "small", "folder": "/tmp"}})
    phone.upload(data, spec)
    assert phone.wait(spec["key"], "done")["result"]["name"].endswith(".mp4")
    data, spec = phone.job(sound, "audio", "audio_restore", {"noise": "gentle", "format": "flac"})
    phone.upload(data, spec)
    assert phone.wait(spec["key"], "done")["result"]["name"].endswith(".flac")


def test_finding_the_pc(pc, monkeypatch):
    free = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    free.bind(("127.0.0.1", 0))
    port = free.getsockname()[1]
    free.close()
    monkeypatch.setattr(bridge_server, "PORT", port)
    status = switch_on(pc)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(5)
        s.sendto(b"something else", ("127.0.0.1", port))
        s.sendto(bridge_server.QUESTION, ("127.0.0.1", port))
        found = json.loads(s.recvfrom(500)[0])
    assert found == {"id": status["id"], "name": status["name"], "port": status["port"]}


@pytest.mark.parametrize("address, ok", [("192.168.1.5", True), ("10.0.2.15", True), ("100.80.1.1", True), ("8.8.8.8", False), ("x", False)])
def test_only_home_networks(address, ok):
    assert bridge_server.local(address) == ok


def ask(phone, job_type, kind="photo", ending=".jpg", size=3_000_000, **facts):
    params = facts.pop("params", {})
    status, answer = phone.send("POST", "/v1/plan", {"type": job_type, "kind": kind, "ending": ending, "size": size, "params": params, **facts})
    assert status == 200, answer
    return answer


def test_the_pc_judges_work_before_it_is_sent(pc, tmp_path):
    assert Phone(switch_on(pc)["port"]).send("POST", "/v1/plan", {})[0] == 403
    phone = paired(pc)
    new = ask(phone, "photo_edit", width=4000, height=3000)
    assert new["problem"] is None and new["seconds"] is None and new["ram_bytes"] > 3e8 and new["waiting"] == 0  # no measurement, no guess
    assert new["disk_free_bytes"] > 0 and new["ram_free_bytes"] > 0 and 0 <= new["cpu_percent"] <= 100
    assert ask(phone, "photo_face", width=800, height=600)["code"] == "MODEL_MISSING"
    assert ask(phone, "photo_edit", ending=".heic", width=800, height=600)["code"] == "UNSUPPORTED_FILE"
    assert ask(phone, "photo_upscale", width=20000, height=20000)["code"] == "INSUFFICIENT_RAM"
    assert ask(phone, "photo_edit", size=2 * 1024**3, width=800, height=600)["code"] == "FILE_TOO_LARGE"
    assert ask(phone, "video_restore", "video", ".mp4", width=640, height=480, seconds=60.0, frames=1500)["problem"] is None
    assert ask(phone, "audio_restore", "audio", ".wav", seconds=60.0, params={"noise": "gentle", "hum": -1})["problem"] is None

    data, spec = phone.job(photo(tmp_path / "a.png", 2000, 1500), "photo", "photo_edit")
    phone.upload(data, spec, 1 << 20)
    phone.wait(spec["key"], "done")
    phone.send("POST", f"/v1/jobs/{spec['key']}/received")  # its file is deleted, what was learned stays
    small, large = (ask(phone, "photo_edit", width=w, height=1000) for w in (1000, 4000))
    assert small["basis"] == "history" and large["seconds"] == pytest.approx(4 * small["seconds"]) and small["seconds"] > 0


def test_first_estimate_comes_from_the_hardware_test():
    from windows_engine.processing import forecast

    class Nothing:
        setting = staticmethod(lambda _, default: default)
        latest = staticmethod(lambda: {"inference": {"selected": "CPU", "results": [
            {"provider": "CPU", "ok": True, "tiles": [{"tile": 256, "seconds": 0.5}]}]}})

    seconds, basis = forecast.seconds(Nothing, Nothing, "photo_upscale", {"width": 2240, "height": 2240}, {"scale": 2})
    assert basis == "test" and seconds == pytest.approx(50)
    assert forecast.seconds(Nothing, Nothing, "photo_colorize", {"width": 800, "height": 600}, {}) == (None, None)
    assert forecast.seconds(Nothing, Nothing, "video_restore", {"width": 800, "height": 600, "frames": None}, {"scenes": []}) == (None, None)


def test_a_file_in_use_is_deleted_a_moment_later(tmp_path, monkeypatch):
    from pathlib import Path

    from ai_engine.core.errors import JobError
    from windows_engine.device_bridge.transfers import _delete
    file, tries, real = tmp_path / "result.png", [], Path.unlink
    file.write_bytes(b"x")

    def in_use(path, missing_ok=False):
        tries.append(path)
        if len(tries) < 3:
            raise PermissionError(13, "Access is denied")
        real(path, missing_ok=missing_ok)

    monkeypatch.setattr(Path, "unlink", in_use)
    _delete(file)
    assert len(tries) == 3 and not file.exists()
    tries.clear()
    with pytest.raises(JobError, match="open in another program"):
        _delete(file, patience=0)
