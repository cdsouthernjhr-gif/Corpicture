"""Hardware report, tested inference provider, recommended profile and live usage."""
import json
import os
import platform
import subprocess
import tempfile
import threading
from pathlib import Path

import psutil

from ai_engine.core.clock import now
from ai_engine.core.paths import SCRIPTS, data_dir
from ai_engine.inference import probe as inference_probe

GB = 1024**3


def _windows_report():
    with tempfile.TemporaryDirectory() as out:
        p = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
             str(SCRIPTS / "windows" / "system_diagnostics.ps1"), "-OutDir", out],
            capture_output=True, text=True, errors="replace", timeout=180, stdin=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW)
        if p.returncode:
            raise RuntimeError(f"system_diagnostics.ps1 failed: {p.stderr.strip()[-500:]}")
        return json.loads((Path(out) / "hardware_report.json").read_text(encoding="utf-8"))


def _basic_report():
    """For development on other systems; the app itself targets Windows."""
    mem, disk = psutil.virtual_memory(), psutil.disk_usage(str(data_dir()))
    return {
        "windows": None, "system": f"{platform.system()} {platform.release()}",
        "cpu": {"model": platform.processor() or platform.machine(), "intel_generation": None,
                "physical_cores": psutil.cpu_count(logical=False), "logical_processors": psutil.cpu_count(),
                "avx2": None},
        "ram": {"total_gb": round(mem.total / GB, 1), "available_gb": round(mem.available / GB, 1)},
        "gpus": [], "directx": None, "tools": [], "checks": [], "problems": [],
        "volumes": [{"drive": "/", "type": "unknown", "total_gb": round(disk.total / GB, 1),
                     "free_gb": round(disk.free / GB, 1)}],
    }


def recommend_profile(report):
    cpu = report["cpu"]
    strong = (cpu.get("physical_cores") or 0) >= 4 and cpu.get("avx2") is not False
    return "balanced" if strong and report["ram"]["total_gb"] >= 14 else "lite"


def scan():
    report = _windows_report() if os.name == "nt" else _basic_report()
    with tempfile.TemporaryDirectory() as ref:
        results = [inference_probe.probe(p, inference_probe.MODEL, ref)
                   for p in (inference_probe.CPU, inference_probe.DML)]
    inference = {"results": results, "selected": inference_probe.choose(results)}
    return report, inference


class HardwareService:
    """Keeps the last scan in the database and runs new scans in the background."""

    def __init__(self, db, notify):
        self.db, self.notify = db, notify
        self.scanning, self.error = False, None
        self._lock = threading.Lock()

    def latest(self):
        row = self.db.one("SELECT * FROM hardware_profiles ORDER BY id DESC LIMIT 1")
        out = {"scanning": self.scanning, "error": self.error, "report": None, "inference": None}
        if row:
            report = json.loads(row["report"])
            # Python, Flutter and other tools matter to who builds the app. The app itself brings all it needs.
            tools = {t["name"] for t in report.get("tools", [])}
            report["checks"] = [c for c in report.get("checks", []) if c["name"] not in tools]
            out.update(report=report, inference=json.loads(row["inference"]), scanned_at=row["at"],
                       recommended_profile=recommend_profile(report))
        return out

    def start_scan(self):
        with self._lock:
            if self.scanning:
                return
            self.scanning, self.error = True, None
        threading.Thread(target=self._scan, daemon=True).start()

    def _scan(self):
        try:
            report, inference = scan()
            self.db.execute("INSERT INTO hardware_profiles (report, inference, at) VALUES (?,?,?)",
                            json.dumps(report), json.dumps(inference), now())
        except Exception as e:  # shown to the user, not swallowed
            self.error = f"{type(e).__name__}: {e}"
        finally:
            self.scanning = False
            self.notify({"type": "hardware"})


def live_stats(disk_path):
    mem, disk = psutil.virtual_memory(), psutil.disk_usage(str(disk_path))
    return {"cpu_percent": psutil.cpu_percent(None), "ram_percent": mem.percent,
            "ram_used_gb": round((mem.total - mem.available) / GB, 1), "ram_total_gb": round(mem.total / GB, 1),
            "disk_free_gb": round(disk.free / GB, 1), "disk_percent": disk.percent}
