#!/usr/bin/env python3
"""Draws the YOLO boxes WRITTEN to disk onto generated images, to check the labels by eye.

Usage: scripts/sevenseg/.venv/bin/python scripts/sevenseg/preview.py <split dir> <out dir> [count]
Writes each image at 2x with its boxes and class characters, plus contact sheets of 10 images,
and prints the label text of every previewed image.
"""
import os
import sys

import cv2
import numpy as np

CLASSES = list("0123456789") + [".", "-"]
COLOURS = [(0, 255, 255)] * 10 + [(255, 0, 255), (0, 128, 255)]


def main():
    split, out = sys.argv[1], sys.argv[2]
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 20
    os.makedirs(out, exist_ok=True)
    names = sorted(os.listdir(os.path.join(split, "images")))[:count]
    tiles = []
    for name in names:
        stem = os.path.splitext(name)[0]
        img = cv2.imread(os.path.join(split, "images", name))
        h, w = img.shape[:2]
        img = cv2.resize(img, (w * 2, h * 2), interpolation=cv2.INTER_NEAREST)
        text = []
        for line in open(os.path.join(split, "labels", stem + ".txt")):
            cls, cx, cy, bw, bh = line.split()
            cls = int(cls)
            cx, cy, bw, bh = (float(v) * 2 * s for v, s in zip((cx, cy, bw, bh), (w, h, w, h)))
            p0 = (int(round(cx - bw / 2)), int(round(cy - bh / 2)))
            p1 = (int(round(cx + bw / 2)), int(round(cy + bh / 2)))
            cv2.rectangle(img, p0, p1, COLOURS[cls], 1)
            cv2.putText(img, CLASSES[cls], (p0[0], max(p0[1] - 3, 10)), cv2.FONT_HERSHEY_SIMPLEX, 0.5,
                        COLOURS[cls], 1, cv2.LINE_AA)
            text.append((cx, cy, CLASSES[cls]))
        cv2.putText(img, stem, (4, 16), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (255, 255, 255), 2, cv2.LINE_AA)
        cv2.putText(img, stem, (4, 16), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 0, 0), 1, cv2.LINE_AA)
        cv2.imwrite(os.path.join(out, stem + ".png"), img)
        tiles.append(img)
        rows = {}
        for cx, cy, ch in sorted(text, key=lambda t: t[1]):
            key = next((k for k in rows if abs(k - cy) < 0.04 * 2 * h), cy)
            rows.setdefault(key, []).append((cx, ch))
        print(stem, " / ".join("".join(ch for _, ch in sorted(r)) for r in rows.values()))
    for start in range(0, len(tiles), 10):
        group = tiles[start:start + 10]
        while len(group) < 10:
            group.append(np.zeros_like(tiles[0]))
        sheet = np.vstack([np.hstack(group[:5]), np.hstack(group[5:])])
        cv2.imwrite(os.path.join(out, f"sheet-{start // 10}.png"), sheet)


if __name__ == "__main__":
    main()
