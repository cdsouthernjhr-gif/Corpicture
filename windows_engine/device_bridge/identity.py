"""Who this PC is: a name, an id that never changes, and a certificate made here."""
import datetime
import hashlib
import os
import platform
import secrets
import ssl

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

DEFAULTS = {"enabled": False, "keep_files": False, "name": "", "id": ""}


def load(db):
    saved = {**DEFAULTS, **db.setting("bridge", {})}
    if not saved["id"]:
        saved |= {"id": secrets.token_hex(16), "name": (platform.node() or "Windows PC")[:60]}
        db.set_setting("bridge", saved)
    return saved


def save(db, **changes):
    db.set_setting("bridge", {**load(db), **changes})
    return load(db)


def certificate(folder):
    """Paths of the certificate and its key. Phones remember the fingerprint, so both are made only once."""
    folder.mkdir(parents=True, exist_ok=True)
    cert_file, key_file = folder / "certificate.pem", folder / "key.pem"
    if not (cert_file.is_file() and key_file.is_file()):
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "RestoreAI Device Bridge")])
        start = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=1)
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(start)
                .not_valid_after(start + datetime.timedelta(days=365 * 20)).sign(key, hashes.SHA256()))
        part = key_file.with_suffix(".part")
        with os.fdopen(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:  # only this user
            f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                      serialization.NoEncryption()))
        part.replace(key_file)
        cert_file.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    return cert_file, key_file


def fingerprint(cert_file):
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert_file.read_text())).hexdigest()
