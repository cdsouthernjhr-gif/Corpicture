"""One version for every part of RestoreAI Studio. It is in the file VERSION.

  python scripts/version.py          shows it, and fails when a part has another one
  python scripts/version.py 1.0.0    writes a new one everywhere
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).parents[1]
PLACES = {  # file: what stands before the version, and after it
    "windows_engine/api/app.py": (r'^VERSION = "', r'"'),
    "apps/windows/pubspec.yaml": (r"^version: ", r"\+(?P<build>\d+)$"),
    "apps/android/pubspec.yaml": (r"^version: ", r"\+(?P<build>\d+)$"),
    "apps/android/lib/app_state.dart": (r"^const appVersion = '", r"'"),
}


def build_number(version):
    """Android only installs an update with a higher number."""
    a, b, c = map(int, version.split("."))
    return a * 10000 + b * 100 + c


def found():
    for name, (before, after) in PLACES.items():
        m = re.search(f"(?P<all>{before}(?P<version>[0-9.]+){after})", (ROOT / name).read_text("utf-8"), re.M)
        yield name, m and m["version"], m and m.groupdict().get("build")


def problems():
    version = (ROOT / "VERSION").read_text().strip()
    out = [f"{name}: {v} is not {version}" for name, v, _ in found() if v != version]
    out += [f"{name}: the build number is not {build_number(version)}" for name, _, b in found() if b and int(b) != build_number(version)]
    if f"## {version}" not in (ROOT / "CHANGELOG.md").read_text("utf-8"):
        out.append(f"CHANGELOG.md has no part about {version}")
    return out


def write(version):
    if not re.fullmatch(r"\d+\.\d{1,2}\.\d{1,2}", version):
        sys.exit("Use three numbers, for example 1.2.0")
    old = (ROOT / "VERSION").read_text().strip()
    if build_number(version) < build_number(old):
        sys.exit(f"{version} is older than {old}. Phones would refuse the update.")
    (ROOT / "VERSION").write_text(version + "\n", newline="\n")
    for name, (before, after) in PLACES.items():
        path = ROOT / name
        text = path.read_bytes().decode("utf-8")
        tail = f"+{build_number(version)}" if "build" in after else after
        path.write_bytes(re.sub(f"({before})[0-9.]+{after}", lambda m: m[1] + version + tail, text, count=1, flags=re.M).encode("utf-8"))


if __name__ == "__main__":
    if len(sys.argv) > 1:
        write(sys.argv[1])
    print((ROOT / "VERSION").read_text().strip())
    if bad := problems():
        sys.exit("\n".join(bad))
