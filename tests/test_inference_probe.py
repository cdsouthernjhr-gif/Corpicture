import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from restoreai import inference_probe as ip  # noqa: E402


def r(provider, ok, seconds=1.0):
    return {"provider": provider, "ok": ok, "tiles": [{"tile": 256, "seconds": seconds}]}


def test_choose_provider():
    assert ip.choose([r(ip.CPU, True, 2), r(ip.DML, True, 1)]) == ip.DML
    assert ip.choose([r(ip.CPU, True, 1), r(ip.DML, True, 2)]) == ip.CPU
    assert ip.choose([r(ip.CPU, True), r(ip.DML, False)]) == ip.CPU
    assert ip.choose([r(ip.CPU, False), r(ip.DML, True)]) is None


def test_real_cpu_inference(tmp_path):
    result = ip.probe(ip.CPU, ip.MODEL, tmp_path)
    assert result["ok"], result
    assert [t["tile"] for t in result["tiles"]] == list(ip.TILES)


def test_unknown_provider_is_reported(tmp_path):
    result = ip.probe("NoSuchProvider", ip.MODEL, tmp_path)
    assert not result["ok"] and "not available" in result["error"]


def test_child_failure_is_reported(tmp_path):
    bad = tmp_path / "bad.onnx"
    bad.write_bytes(b"not a model")
    result = ip.probe(ip.CPU, bad, tmp_path)
    assert not result["ok"] and "process ended" in result["error"]


def test_hang_is_reported(tmp_path):
    result = ip.probe(ip.CPU, ip.MODEL, tmp_path, timeout=0.01)
    assert not result["ok"] and "no answer" in result["error"]
