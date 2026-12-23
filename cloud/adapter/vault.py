"""Keeps the access token of the cloud. Windows encrypts it for this Windows user; elsewhere only the file is closed to others."""
import base64
import json
import os


def _dpapi(data, protect):
    import ctypes
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.POINTER(ctypes.c_char))]

    crypt32, kernel32 = ctypes.WinDLL("crypt32", use_last_error=True), ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    buffer, out = ctypes.create_string_buffer(data, len(data)), Blob()
    given = Blob(len(data), ctypes.cast(buffer, ctypes.POINTER(ctypes.c_char)))
    call = crypt32.CryptProtectData if protect else crypt32.CryptUnprotectData
    if not call(ctypes.byref(given), None, None, None, None, 1, ctypes.byref(out)):  # 1: never open a window
        raise OSError(ctypes.get_last_error(), "Windows could not use its key store")
    try:
        return ctypes.string_at(out.data, out.size)
    finally:
        kernel32.LocalFree(out.data)


class Vault:
    def __init__(self, file):
        self.file = file

    def save(self, value):
        data = json.dumps(value).encode()
        if os.name == "nt":
            data = _dpapi(data, True)
        part = self.file.with_suffix(".part")
        with os.fdopen(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
            f.write(base64.b64encode(data))
        part.replace(self.file)

    def load(self):
        """None when there is nothing, or when it belongs to another Windows user or PC."""
        try:
            data = base64.b64decode(self.file.read_bytes())
            return json.loads(_dpapi(data, False) if os.name == "nt" else data)
        except (OSError, ValueError):
            return None

    def clear(self):
        self.file.unlink(missing_ok=True)
