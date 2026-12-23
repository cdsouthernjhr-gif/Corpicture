"""Pairing with a one-time code, and the tokens of paired phones.

The phone proves that it knows the code, and the proof includes the certificate the phone saw. Somebody in
between, with another certificate, gets a proof that is worth nothing here and learns nothing about the code
that could be guessed in time. The PC answers with its own proof, so the phone knows the PC is the right one.
"""
import hashlib
import hmac
import secrets
import threading
import time

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError

LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # none that look alike
LENGTH, SECONDS, TRIES, ROUNDS = 8, 300, 5, 200_000


def proof(code, role, parts, nonces):
    key = hashlib.pbkdf2_hmac("sha256", code.encode(), "".join(nonces).encode(), ROUNDS)
    return hmac.new(key, "\n".join(["restoreai-pair-1", role, *parts, *nonces]).encode(), "sha256").hexdigest()


def hashed(token):
    return hashlib.sha256(token.encode()).hexdigest()


class Pairing:
    def __init__(self, db, identity, fingerprint, changed):
        self.db, self.identity, self.fingerprint, self.changed = db, identity, fingerprint, changed
        self.lock = threading.Lock()
        self.code, self.ends, self.tries, self.waiting = None, 0, 0, {}

    def open(self):
        with self.lock:
            self.code = "".join(secrets.choice(LETTERS) for _ in range(LENGTH))
            self.ends, self.tries, self.waiting = time.monotonic() + SECONDS, 0, {}
        return self.state()

    def close(self):
        with self.lock:
            self.code, self.waiting = None, {}

    def state(self):
        with self.lock:
            left = max(0, round(self.ends - time.monotonic()))
            return {"code": self.code, "seconds_left": left} if self.code and left else None

    def _active(self):
        if not self.code or time.monotonic() > self.ends:
            self.code = None
            raise JobError("Pairing is not open. Press 'Pair a phone' on the PC.", "PAIRING_CLOSED")

    def start(self, device_id, name, nonce):
        with self.lock:
            self._active()
            if len(self.waiting) >= 20:
                raise JobError("Too many attempts. Make a new code on the PC.", "PAIRING_CLOSED")
            session, mine = secrets.token_hex(16), secrets.token_hex(16)
            self.waiting[session] = (device_id, name, nonce, mine)
        me = self.identity()
        return {"session": session, "nonce": mine, "id": me["id"], "name": me["name"]}

    def finish(self, session, given):
        with self.lock:
            self._active()
            found = self.waiting.pop(session, None)
            if not found:
                raise JobError("This attempt has ended. Try again.", "PAIRING_FAILED")
            self.tries += 1  # counted before the slow check, so that parallel guesses do not help
            code, last = self.code, self.tries >= TRIES
            if last:
                self.code = None
        device_id, name, *nonces = found
        me = self.identity()
        parts = [self.fingerprint, me["id"], me["name"], device_id, name]
        if not hmac.compare_digest(proof(code, "phone", parts, nonces), given):
            raise JobError("The code is wrong." + (" Make a new code on the PC." if last else ""), "PAIRING_FAILED")
        with self.lock:
            if self.code not in (code, None):
                raise JobError("This attempt has ended. Try again.", "PAIRING_FAILED")
            self.code, self.waiting = None, {}  # one code, one phone
        token = secrets.token_urlsafe(32)
        self.db.execute("INSERT INTO paired_devices (id, name, token_hash, paired_at, last_seen_at) VALUES (?,?,?,?,?) "
                        "ON CONFLICT(id) DO UPDATE SET name=excluded.name, token_hash=excluded.token_hash, "
                        "paired_at=excluded.paired_at, last_seen_at=excluded.last_seen_at", device_id, name, hashed(token), now(), now())
        self.db.log("paired")
        self.changed()
        return {"token": token, "proof": proof(code, "pc", parts, nonces)}

    def device(self, token):
        """The phone this token belongs to, or None. Asked for every request, so removing works at once."""
        row = self.db.one("SELECT * FROM paired_devices WHERE token_hash=?", hashed(token)) if token else None
        if row and row["last_seen_at"] != now():
            self.db.execute("UPDATE paired_devices SET last_seen_at=? WHERE id=?", now(), row["id"])
        return row

    def remove(self, device_id):
        """From now on every request with this phone's token is refused, also one that is under way."""
        self.db.execute("DELETE FROM paired_devices WHERE id=?", device_id)
        self.db.log("unpaired")
        self.changed()
