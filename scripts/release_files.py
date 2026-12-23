"""Checks that a release is complete, and writes SHA256SUMS.txt and the notes.  python scripts/release_files.py FOLDER"""
import hashlib
import os
import re
import sys
from pathlib import Path

ROOT, folder = Path(__file__).parents[1], Path(sys.argv[1])
version = (ROOT / "VERSION").read_text().strip()
tag = os.environ.get("GITHUB_REF", "")
if tag.startswith("refs/tags/v") and tag != f"refs/tags/v{version}":
    sys.exit(f"The tag {tag} does not match the version {version}.")
wanted = {f"RestoreAI-Studio-{version}{end}" for end in ("-Setup.exe", "-arm64-v8a.apk", "-armeabi-v7a.apk", "-x86_64.apk", ".aab")}
found = {f.name for f in folder.iterdir()} - {"SHA256SUMS.txt"}
if found != wanted:
    sys.exit(f"Missing: {sorted(wanted - found)}; not expected: {sorted(found - wanted)}")
lines = []
for name in sorted(wanted):
    with open(folder / name, "rb") as f:
        lines.append(f"{hashlib.file_digest(f, 'sha256').hexdigest()}  {name}")
(folder / "SHA256SUMS.txt").write_text("\n".join(lines) + "\n", newline="\n")
text = (ROOT / "CHANGELOG.md").read_text("utf-8")
part = re.search(rf"^## {re.escape(version)}\b.*?\n(.*?)(?=^## |\Z)", text, re.M | re.S)
Path("notes.md").write_text(part[1].strip() + "\n", "utf-8", newline="\n")
print(*lines, sep="\n")
