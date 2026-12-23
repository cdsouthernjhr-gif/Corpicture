"""What every cloud provider must be able to do. The rest of the app knows only this, so a provider can be added or
replaced without changing anything else. A provider belongs in this list only when it works with a real server."""
from abc import ABC, abstractmethod


class Offline(Exception):
    """The server cannot be reached right now. The same request can be made again later."""


class Provider(ABC):
    """A connection to one account. Every request can be repeated safely. Refusals are JobErrors, a lost connection is Offline.

    The state of a job is a dict: status (uploading, queued, running, interrupted, done, failed, cancelled, delivered),
    received (bytes of the file that arrived), progress (0 to 1), note, error, error_code, and when it is done
    result (name, size, sha256), seconds and cost (None when unknown).
    """
    id = title = about = ""  # shown to the user before connecting

    @staticmethod
    @abstractmethod
    def connect(device_id, device_name, form):
        """Signs in with what the user typed. Returns what is needed later, as JSON; it is stored encrypted.
        name and host in it are shown to the user."""

    @abstractmethod
    def __init__(self, saved): ...

    @abstractmethod
    def account(self):
        """used_seconds, left_seconds, minutes_per_month, jobs, price_per_hour, currency, keep_hours, functions."""

    @abstractmethod
    def plan(self, work):
        """What this work would mean: problem, code, seconds, basis, cost, currency, waiting. Only facts of the file are sent."""

    @abstractmethod
    def submit(self, work):
        """Announces work (key, name, kind, size, sha256, type, params) or continues it. Returns its state."""

    @abstractmethod
    def send(self, key, offset, data):
        """Sends one piece of the file. Returns how many bytes the server has."""

    @abstractmethod
    def state(self, key): ...

    @abstractmethod
    def fetch(self, key, offset):
        """One piece of the result."""

    @abstractmethod
    def pause(self, key): ...

    @abstractmethod
    def cancel(self, key):
        """Stops the work and deletes its files there."""

    @abstractmethod
    def received(self, key):
        """The result is saved here, so the server deletes the file and the result."""

    @abstractmethod
    def delete_all(self):
        """Deletes all files and jobs of this account."""

    @abstractmethod
    def leave(self):
        """Deletes everything there and ends the access of this device."""

    def close(self):
        pass
