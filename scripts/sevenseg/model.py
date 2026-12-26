"""Seven-segment character detector: a small single-stage anchor-free network (CenterNet style).

Input: 1x3x320x320 RGB, values 0...1 (letterboxed with grey 114, see generate.py).
Outputs at stride 4 (80x80 cells):
  heatmap  1x12x80x80  sigmoid score per class (0-9, '.'=10, '-'=11)
  box      1x4x80x80   (offset x, offset y, width, height) in cells; centre = (cell + offset) * 4 px

Written from scratch for this project (no Ultralytics code).
"""

import torch
import torch.nn as nn
import torch.nn.functional as F

INPUT_SIZE = 320
STRIDE = 4
NUM_CLASSES = 12
CLASS_NAMES = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "-"]


def conv_bn(cin, cout, stride=1, k=3):
    return nn.Sequential(
        nn.Conv2d(cin, cout, k, stride, k // 2, bias=False),
        nn.BatchNorm2d(cout),
        nn.ReLU(inplace=True),
    )


class Residual(nn.Module):
    def __init__(self, ch):
        super().__init__()
        self.a = conv_bn(ch, ch)
        self.b = nn.Sequential(nn.Conv2d(ch, ch, 3, 1, 1, bias=False), nn.BatchNorm2d(ch))

    def forward(self, x):
        return F.relu(x + self.b(self.a(x)))


def stage(cin, cout, blocks):
    return nn.Sequential(conv_bn(cin, cout, stride=2), *[Residual(cout) for _ in range(blocks)])


class Head(nn.Module):
    def __init__(self, cin, cout, bias=0.0):
        super().__init__()
        self.body = conv_bn(cin, cin)
        self.out = nn.Conv2d(cin, cout, 1)
        nn.init.constant_(self.out.bias, bias)

    def forward(self, x):
        return self.out(self.body(x))


class SevenSegmentNet(nn.Module):
    def __init__(self):
        super().__init__()
        self.stem = nn.Sequential(conv_bn(3, 24, stride=2), conv_bn(24, 24))  # 160
        self.s2 = stage(24, 48, 1)    # 80
        self.s3 = stage(48, 96, 2)    # 40
        self.s4 = stage(96, 128, 2)   # 20
        self.s5 = stage(128, 160, 2)  # 10
        self.lat5 = conv_bn(160, 96, k=1)
        self.lat4 = conv_bn(128, 96, k=1)
        self.lat3 = conv_bn(96, 96, k=1)
        self.lat2 = conv_bn(48, 96, k=1)
        self.fuse4 = conv_bn(96, 96)
        self.fuse3 = conv_bn(96, 96)
        self.fuse2 = conv_bn(96, 64)
        self.heat = Head(64, NUM_CLASSES, bias=-2.19)
        self.box = Head(64, 4)

    def features(self, x):
        x = x - 0.5
        c2 = self.s2(self.stem(x))
        c3 = self.s3(c2)
        c4 = self.s4(c3)
        c5 = self.s5(c4)
        p = self.lat5(c5)
        p = self.fuse4(F.interpolate(p, scale_factor=2.0, mode="nearest") + self.lat4(c4))
        p = self.fuse3(F.interpolate(p, scale_factor=2.0, mode="nearest") + self.lat3(c3))
        p = self.fuse2(F.interpolate(p, scale_factor=2.0, mode="nearest") + self.lat2(c2))
        return p

    def forward(self, x):
        """Returns raw logits (heatmap) and raw box values; used for training."""
        p = self.features(x)
        return self.heat(p), self.box(p)


class DeployNet(nn.Module):
    """What Core ML runs: sigmoid heatmap with non-peak cells set to 0, plus boxes."""

    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, x):
        logits, box = self.net(x)
        heat = torch.sigmoid(logits)
        peak = F.max_pool2d(heat, 3, stride=1, padding=1)
        heat = heat * (heat >= peak).float()
        return heat, box


def _inside(px, py, d):
    return d[2] <= px <= d[4] and d[3] <= py <= d[5]


def decode(heat, box, threshold=0.3, top_k=64, suppress=True):
    """heat (12,80,80) already peak-filtered, box (4,80,80) -> list of (cls, score, x0, y0, x1, y1) in px,
    highest score first.

    suppress: one digit per place. Going from the highest score down, a DIGIT (class 0-9) is dropped
    when its centre lies inside the box of an already kept digit, or that digit's centre lies inside
    its box. This removes the second-best class guess on an unclear digit. '.' and '-' are never
    suppressed (a dot sits right next to a digit). The app's decoder must do the same
    (SevenSegmentDecoder, US-004)."""
    scores, idx = heat.flatten().topk(top_k)
    out = []
    cells = heat.shape[1] * heat.shape[2]
    width = heat.shape[2]
    for s, i in zip(scores.tolist(), idx.tolist()):
        if s < threshold:
            break
        c, r = divmod(i, cells)
        cy, cx = divmod(r, width)
        ox, oy, w, h = box[:, cy, cx].tolist()
        x = (cx + ox) * STRIDE
        y = (cy + oy) * STRIDE
        w *= STRIDE
        h *= STRIDE
        d = (c, s, x - w / 2, y - h / 2, x + w / 2, y + h / 2)
        if suppress and c < 10 and any(k[0] < 10 and (_inside(x, y, k) or _inside((k[2] + k[4]) / 2, (k[3] + k[5]) / 2, d)) for k in out):
            continue
        out.append(d)
    return out


def parameter_count(model):
    return sum(p.numel() for p in model.parameters())


if __name__ == "__main__":
    m = SevenSegmentNet()
    print("parameters:", parameter_count(m))
    h, b = m(torch.zeros(1, 3, INPUT_SIZE, INPUT_SIZE))
    print(h.shape, b.shape)
