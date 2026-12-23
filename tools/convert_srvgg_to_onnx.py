"""Convert the official Real-ESRGAN "compact" checkpoint (.pth) to ONNX, without PyTorch.

The .pth is a zip with a pickle in it. Pickles can run code, so it is read with an
unpickler that only allows the few names a plain state_dict needs.

    python tools/convert_srvgg_to_onnx.py realesr-general-x4v3.pth out.onnx
"""
import argparse
import collections
import hashlib
import pickle
import zipfile

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper


class _Dtype(str):
    pass


_DTYPES = {"FloatStorage": np.float32, "HalfStorage": np.float16}


def _rebuild(storage, offset, size, stride, *_):
    n = int(np.prod(size)) if size else 1
    expected, acc = [], 1
    for dim in reversed(size):
        expected.insert(0, acc)
        acc *= dim
    if tuple(stride) != tuple(expected):
        raise ValueError("non-contiguous tensor is not supported")
    return storage[offset:offset + n].reshape(size)


class _SafeUnpickler(pickle.Unpickler):
    def __init__(self, f, archive, prefix):
        super().__init__(f)
        self.archive, self.prefix = archive, prefix

    def find_class(self, module, name):
        if (module, name) == ("collections", "OrderedDict"):
            return collections.OrderedDict
        if (module, name) == ("torch._utils", "_rebuild_tensor_v2"):
            return _rebuild
        if module == "torch" and name in _DTYPES:
            return _Dtype(name)
        raise pickle.UnpicklingError(f"blocked: {module}.{name}")

    def persistent_load(self, pid):
        _, dtype, key, _, _ = pid
        return np.frombuffer(self.archive.read(f"{self.prefix}/data/{key}"), _DTYPES[str(dtype)])


def load_state_dict(path):
    with zipfile.ZipFile(path) as z:
        pkl = next(n for n in z.namelist() if n.endswith("/data.pkl"))
        with z.open(pkl) as f:
            data = _SafeUnpickler(f, z, pkl.rsplit("/", 1)[0]).load()
    return data.get("params_ema") or data.get("params") or data


def build(sd, scale=4):
    """SRVGGNetCompact: (conv, prelu) * n, conv, pixel shuffle, plus nearest-upsampled input."""
    idx = sorted({int(k.split(".")[1]) for k in sd})
    nodes, inits, cur = [], [], "input"
    for i in idx:
        w = sd[f"body.{i}.weight"].astype(np.float32)
        out = f"t{i}"
        if w.ndim == 4:
            b = sd[f"body.{i}.bias"].astype(np.float32)
            inits += [numpy_helper.from_array(w, f"w{i}"), numpy_helper.from_array(b, f"b{i}")]
            nodes.append(helper.make_node("Conv", [cur, f"w{i}", f"b{i}"], [out],
                                          kernel_shape=[3, 3], pads=[1, 1, 1, 1]))
        else:
            inits.append(numpy_helper.from_array(w.reshape(-1, 1, 1), f"w{i}"))
            nodes.append(helper.make_node("PRelu", [cur, f"w{i}"], [out]))
        cur = out
    inits.append(numpy_helper.from_array(np.array([1, 1, scale, scale], np.float32), "scales"))
    nodes += [
        helper.make_node("DepthToSpace", [cur], ["residual"], blocksize=scale, mode="CRD"),
        helper.make_node("Resize", ["input", "", "scales"], ["base"], mode="nearest",
                         coordinate_transformation_mode="asymmetric", nearest_mode="floor"),
        helper.make_node("Add", ["residual", "base"], ["output"]),
    ]
    dims = lambda h, w: [1, 3, h, w]
    graph = helper.make_graph(
        nodes, "realesr_compact",
        [helper.make_tensor_value_info("input", TensorProto.FLOAT, dims("h", "w"))],
        [helper.make_tensor_value_info("output", TensorProto.FLOAT, dims("H", "W"))], inits)
    model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)])
    model.ir_version = 8
    onnx.checker.check_model(model, full_check=True)
    return model


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("src")
    p.add_argument("dst")
    a = p.parse_args()
    onnx.save(build(load_state_dict(a.src)), a.dst)
    print(hashlib.sha256(open(a.dst, "rb").read()).hexdigest(), a.dst)
