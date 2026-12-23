"""The user's own server, running cloud/job_service. It speaks the protocol of the Device Bridge: TLS with a certificate
that is remembered at the first contact and confirmed by the one-time code."""
import hashlib
import hmac
import http.client
import json
import re
import secrets
import socket
import ssl
from urllib.parse import quote

from ai_engine.core.errors import CODES, JobError
from cloud.adapter.provider import Offline, Provider
from windows_engine.device_bridge.pairing import proof

PORT = 47653


class Link:
    """One connection, kept open between requests. The certificate is compared before anything is sent."""

    def __init__(self, host, port, fingerprint=None, token=None):
        self.host, self.port, self.fingerprint, self.token, self.con = host, port, fingerprint, token, None
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.context.minimum_version = ssl.TLSVersion.TLSv1_2
        self.context.check_hostname, self.context.verify_mode = False, ssl.CERT_NONE  # replaced by the comparison below

    def _open(self, timeout):
        if not self.con:
            con = http.client.HTTPSConnection(self.host, self.port, context=self.context, timeout=timeout)
            con.connect()
            seen = hashlib.sha256(con.sock.getpeercert(True)).hexdigest()
            if self.fingerprint and not hmac.compare_digest(seen, self.fingerprint):
                con.close()
                raise JobError("Another server answers at this address. Nothing was sent. If you set up the server again, "
                               "disconnect and connect again.", "NOT_PAIRED")
            self.fingerprint, self.con = seen, con
        self.con.sock.settimeout(timeout)
        return self.con

    def close(self):
        if self.con:
            self.con.close()
            self.con = None

    def send(self, method, path, body=None, timeout=60):
        data = body if isinstance(body, bytes) or body is None else json.dumps(body).encode()
        headers = {"Authorization": f"Bearer {self.token}"} if self.token else {}
        for old in (self.con is not None, False):
            try:
                con = self._open(timeout)
                con.request(method, path, data, headers)
                answer = con.getresponse()
                content = answer.read()
                break
            except (OSError, http.client.HTTPException) as e:
                self.close()
                if not old:  # a connection that was open for long may have ended, so that one gets a second try
                    raise Offline(str(e)) from e
        if answer.status == 200:
            return content
        try:
            told = json.loads(content)
            text, code = str(told["detail"]), told.get("code")
        except (ValueError, KeyError, TypeError):
            raise Offline(f"HTTP {answer.status}")
        raise JobError(text, code if code in CODES else "PROCESSING_FAILED")

    def json(self, method, path, body=None, timeout=60):
        return json.loads(self.send(method, path, body, timeout))


class RestoreAiServer(Provider):
    id = "restoreai_server"
    title = "Your own RestoreAI server"
    about = ("A computer in the internet that you rent or own, with the RestoreAI job service on it. "
             "Only you and the devices you connect can use it.")

    @staticmethod
    def connect(device_id, device_name, form):
        address = form.get("address", "").strip()
        found = re.fullmatch(r"([A-Za-z0-9.-]{1,253})(?::(\d{1,5}))?", address)
        if not found or not 0 < int(found[2] or PORT) < 65536:
            raise JobError("Type the address of the server, for example 203.0.113.7 or studio.example.com.", "INVALID_INPUT")
        code = re.sub(r"[^A-Z0-9]", "", form.get("code", "").upper())
        link, mine = Link(found[1], int(found[2] or PORT)), secrets.token_hex(16)
        try:
            first = link.json("POST", "/v1/pair", {"id": device_id, "name": device_name, "nonce": mine}, 15)
            if not first.get("cloud"):
                raise JobError("This is a PC at home, not a cloud server.", "INVALID_INPUT")
            parts, nonces = [link.fingerprint, first["id"], first["name"], device_id, device_name], [mine, first["nonce"]]
            done = link.json("POST", f"/v1/pair/{quote(first['session'], safe='')}", {"proof": proof(code, "phone", parts, nonces)}, 20)
            # Only the server that made the code can answer with this.
            if not hmac.compare_digest(done["proof"], proof(code, "pc", parts, nonces)):
                raise JobError("This is not the server that shows the code. Nothing was connected.", "PAIRING_FAILED")
        finally:
            link.close()
        return {"host": link.host, "port": link.port, "fingerprint": link.fingerprint, "name": first["name"], "token": done["token"]}

    def __init__(self, saved):
        self.link = Link(saved["host"], saved["port"], saved["fingerprint"], saved["token"])

    @staticmethod
    def _job(key, rest=""):
        return f"/v1/jobs/{quote(key, safe='')}{rest}"

    def account(self):
        about = self.link.json("GET", "/v1/pc", timeout=15)
        return {**about["cloud"], "functions": about["functions"], "version": about["version"]}

    def plan(self, work):
        return self.link.json("POST", "/v1/plan", work, 20)

    def submit(self, work):
        return self.link.json("POST", "/v1/jobs", work)

    def send(self, key, offset, data):
        return self.link.json("PUT", self._job(key, f"/data?offset={offset}"), data, 120)["received"]

    def state(self, key):
        return self.link.json("GET", self._job(key))

    def fetch(self, key, offset):
        return self.link.send("GET", self._job(key, f"/result?offset={offset}"), timeout=120)

    def pause(self, key):
        self.link.send("POST", self._job(key, "/pause"))

    def cancel(self, key):
        self.link.send("POST", self._job(key, "/cancel"))

    def received(self, key):
        self.link.send("POST", self._job(key, "/received"))

    def delete_all(self):
        self.link.send("DELETE", "/v1/data")

    def leave(self):
        self.link.send("DELETE", "/v1/pc")

    def close(self):
        self.link.close()
