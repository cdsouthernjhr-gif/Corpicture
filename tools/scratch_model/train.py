"""Trains the small network that finds scratches and cracks, and writes it as ONNX.

  python train.py PHOTO_FOLDER OUT.onnx [MINUTES]

Only for making the model again; the app does not need this file or PyTorch. The photos must be undamaged.
"""
import sys
import time
from pathlib import Path

import cv2
import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

sys.path.insert(0, str(Path(__file__).parent))
from damage import sample  # noqa: E402


def block(a, b, dilate=1):
    return nn.Sequential(nn.Conv2d(a, b, 3, padding=dilate, dilation=dilate, bias=False), nn.BatchNorm2d(b), nn.ReLU(True),
                         nn.Conv2d(b, b, 3, padding=1, bias=False), nn.BatchNorm2d(b), nn.ReLU(True))


class Net(nn.Module):
    def __init__(self, c=(10, 20, 40, 64, 96)):
        super().__init__()
        self.down = nn.ModuleList(block(a, b) for a, b in zip((3, *c), c))
        self.deep = block(c[-1], c[-1], 2)
        self.up = nn.ModuleList(block(a + b, b) for a, b in zip(c[:0:-1], c[-2::-1]))
        self.last = nn.Conv2d(c[0], 1, 1)

    def forward(self, x):
        kept = []
        for i, d in enumerate(self.down):
            x = d(x if i == 0 else F.max_pool2d(x, 2))
            kept.append(x)
        x = self.deep(x)
        for u, k in zip(self.up, kept[-2::-1]):
            x = u(torch.cat([F.interpolate(x, scale_factor=2.0, mode="bilinear", align_corners=False), k], 1))
        return self.last(x)


class Whole(nn.Module):
    """What is saved: RGB from 0 to 1 in, the chance of damage for each pixel out."""

    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, image):
        return torch.sigmoid(self.net((image - 0.5) * 4))


class Pieces(torch.utils.data.IterableDataset):
    def __init__(self, files, seed):
        self.files, self.seed = files, seed

    def __iter__(self):
        cv2.setNumThreads(1)
        info = torch.utils.data.get_worker_info()
        r = np.random.default_rng([self.seed, info.id if info else 0])
        while True:
            photo = cv2.imread(str(self.files[r.integers(len(self.files))]))[..., ::-1]
            for _ in range(4):  # reading is the slow part
                x, y = sample(photo, r)
                yield torch.from_numpy(np.ascontiguousarray(x).transpose(2, 0, 1).copy()).float() / 255, torch.from_numpy(y[None].astype(np.float32))


def loss_of(out, y):
    p = torch.sigmoid(out)
    dice = 1 - (2 * (p * y).sum() + 50) / (p.sum() + y.sum() + 50)
    return F.binary_cross_entropy_with_logits(out, y, pos_weight=torch.tensor(2.0)) + dice


def save(net, path):
    net = Whole(net).eval()
    torch.onnx.export(net, torch.rand(1, 3, 256, 256), str(path), input_names=["image"], output_names=["damage"], opset_version=17, dynamo=False,
                      dynamic_axes={"image": {2: "height", 3: "width"}, "damage": {2: "height", 3: "width"}})


def main():
    files, out, minutes = sorted(Path(sys.argv[1]).glob("*.jpg")), Path(sys.argv[2]), float(sys.argv[3]) if len(sys.argv) > 3 else 60
    torch.manual_seed(1)
    test, train = files[:60], files[60:]
    net = Net()
    print(len(train), "photos,", sum(p.numel() for p in net.parameters()), "weights", flush=True)
    fixed = [b for b, _ in zip(torch.utils.data.DataLoader(Pieces(test, 99), 16), range(8))]
    best = torch.optim.AdamW(net.parameters(), 2e-3, weight_decay=1e-4)
    start, n, seen = time.time(), 0, []
    for x, y in torch.utils.data.DataLoader(Pieces(train, 1), 12, num_workers=2, prefetch_factor=4):
        done = (time.time() - start) / 60 / minutes
        if done >= 1:
            break
        for g in best.param_groups:
            g["lr"] = 2e-3 * min(1, (n + 1) / 100) * (0.02 + 0.98 * (1 + np.cos(np.pi * done)) / 2)
        net.train()
        loss = loss_of(net(x), y)
        best.zero_grad()
        loss.backward()
        nn.utils.clip_grad_norm_(net.parameters(), 1)
        best.step()
        seen.append(loss.item())
        n += 1
        if n % 200 == 0:
            net.eval()
            with torch.no_grad():
                p = torch.cat([torch.sigmoid(net(a)) > 0.5 for a, _ in fixed])
            t = torch.cat([b for _, b in fixed]) > 0
            hit = (p & t).sum().item()
            print(f"{n} steps, {done:.0%}: loss {np.mean(seen[-200:]):.3f}; found {hit / t.sum().item():.2f}, right {hit / max(1, p.sum().item()):.2f}", flush=True)
            save(net, out)
    net.eval()
    save(net, out)


if __name__ == "__main__":
    main()
