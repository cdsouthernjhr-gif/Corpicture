"""Join the three official DeepFilterNet3 ONNX files into one model.

    python tools/convert_deepfilternet_to_onnx.py DeepFilterNet3_onnx.tar.gz out.onnx
"""
import argparse
import hashlib
import tarfile

import onnx
from onnx import compose, helper


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("out")
    a = ap.parse_args()
    with tarfile.open(a.archive) as tar:
        parts = {n: onnx.load_model_from_string(tar.extractfile(f"tmp/export/{n}.onnx").read())
                 for n in ("enc", "erb_dec", "df_dec")}
    ir = max(m.ir_version for m in parts.values())
    for n, m in parts.items():
        m.ir_version = ir
        parts[n] = compose.add_prefix(m, f"{n}/")
    keys = ("emb", "e0", "e1", "e2", "e3")
    shared = [f"enc/{k}" for k in (*keys, "c0", "lsnr")]
    both = compose.merge_models(parts["enc"], parts["erb_dec"], [(f"enc/{k}", f"erb_dec/{k}") for k in keys],
                                outputs=[*shared, "erb_dec/m"])
    model = compose.merge_models(both, parts["df_dec"], [("enc/emb", "df_dec/emb"), ("enc/c0", "df_dec/c0")],
                                 outputs=["erb_dec/m", "df_dec/coefs", "enc/lsnr"])
    g = model.graph
    names = {"enc/feat_erb": "feat_erb", "enc/feat_spec": "feat_spec", "erb_dec/m": "gains", "df_dec/coefs": "coefs",
             "enc/lsnr": "lsnr"}
    for node in g.node:
        node.input[:] = [names.get(x, x) for x in node.input]
        node.output[:] = [names.get(x, x) for x in node.output]
    for v in (*g.input, *g.output):
        v.name = names.get(v.name, v.name)
    del g.output[:]  # the original shapes carry generated names
    shapes = {"gains": [1, 1, "S", 32], "coefs": [1, "S", 96, 10], "lsnr": [1, "S", 1]}
    g.output.extend(helper.make_tensor_value_info(n, onnx.TensorProto.FLOAT, d) for n, d in shapes.items())
    del g.value_info[:]
    model.producer_name, model.doc_string = "restoreai", ""
    onnx.checker.check_model(model)
    onnx.save(model, a.out)
    with open(a.out, "rb") as f:
        print(hashlib.sha256(f.read()).hexdigest())


if __name__ == "__main__":
    main()
