#!/usr/bin/env python3
"""Draws synthetic seven-segment display images with YOLO labels for the detector of US-003.

The glyphs are drawn as polygons (no font files). 12 classes, one box per character:
    0-9 -> class 0-9, '.' (decimal point) -> 10, '-' (minus) -> 11
Each label line is "class cx cy w h", normalised to the image size (YOLO format). A box is the
tight box around the LIT segments of that character (so a '1' is narrow and a '-' is flat), the
decimal point box is the dot enlarged by half its size on every side.

Usage (from the repo root, after scripts/sevenseg/setup.sh):
    scripts/sevenseg/.venv/bin/python scripts/sevenseg/generate.py --split train --count 20000 --seed 1
    scripts/sevenseg/.venv/bin/python scripts/sevenseg/generate.py --split val --count 2000 --seed 2
Output: TrainingData/sevenseg/<split>/images/NNNNNN.jpg and labels/NNNNNN.txt (git-ignored).
Image i of a split depends only on (seed, i), so a run is reproducible and can be resumed.
"""
import argparse
import json
import math
import os
import sys
from multiprocessing import Pool

import cv2
import numpy as np

CLASSES = list("0123456789") + [".", "-"]
DOT, MINUS = 10, 11
# Colour of the padding bars when an image is letterboxed; the reader (US-005) pads with the same.
LETTERBOX_GREY = 114

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
DEFAULT_OUT = os.path.join(REPO, "TrainingData", "sevenseg")

# Segments:  a top, b upper right, c lower right, d bottom, e lower left, f upper left, g middle.
DIGIT_SEGMENTS = {
    "0": ["abcdef"], "1": ["bc"], "2": ["abdeg"], "3": ["abcdg"], "4": ["bcfg"],
    "5": ["acdfg"], "6": ["acdefg", "cdefg"], "7": ["abc", "abcf"], "8": ["abcdefg"],
    "9": ["abcdfg", "abcfg"], "-": ["g"],
}
LED_COLOURS = {  # BGR
    "red": (40, 40, 255), "green": (60, 255, 80), "blue": (255, 170, 40),
}


def segment_lines(w, h):
    """End points of each segment's centre line in a cell of width w, height h (y down)."""
    return {
        "a": ((0, 0), (w, 0)), "b": ((w, 0), (w, h / 2)), "c": ((w, h / 2), (w, h)),
        "d": ((0, h), (w, h)), "e": ((0, h / 2), (0, h)), "f": ((0, 0), (0, h / 2)),
        "g": ((0, h / 2), (w, h / 2)),
    }


def segment_polygon(p0, p1, t, gap, bevel):
    """Polygon of one segment along p0->p1 with thickness t, shortened by gap at both ends."""
    (x0, y0), (x1, y1) = p0, p1
    length = math.hypot(x1 - x0, y1 - y0)
    ux, uy = (x1 - x0) / length, (y1 - y0) / length
    nx, ny = -uy, ux
    s, e = gap, length - gap
    half = t / 2
    if bevel:
        pts = [(s, 0), (s + half, -half), (e - half, -half), (e, 0), (e - half, half), (s + half, half)]
    else:
        pts = [(s + half * 0.3, -half), (e - half * 0.3, -half), (e - half * 0.3, half), (s + half * 0.3, half)]
    return np.array([(x0 + ux * a + nx * b, y0 + uy * a + ny * b) for a, b in pts], dtype=np.float64)


def circle_polygon(cx, cy, r, square):
    if square:
        return np.array([(cx - r, cy - r), (cx + r, cy - r), (cx + r, cy + r), (cx - r, cy + r)], dtype=np.float64)
    angles = np.linspace(0, 2 * np.pi, 16, endpoint=False)
    return np.stack([cx + r * np.cos(angles), cy + r * np.sin(angles)], axis=1)


def random_row_text(rng):
    """List of (char, dot_after) for one row: optional leading minus, 1-6 digits, optional dot."""
    n = int(rng.integers(1, 7))
    digits = [str(int(d)) for d in rng.integers(0, 10, n)]
    dot_at = None
    if n >= 2 and rng.random() < 0.55:
        dot_at = int(rng.integers(0, n - 1))
    elif rng.random() < 0.04:
        dot_at = n - 1  # a trailing dot, e.g. "5."
    cells = [(d, i == dot_at) for i, d in enumerate(digits)]
    if rng.random() < 0.3:
        cells.insert(0, ("-", False))
    return cells


def background(rng, h, w):
    kind = rng.choice(["plain", "noise", "gradient"])
    base = rng.integers(0, 256, 3).astype(np.float32)
    if kind == "plain":
        img = np.ones((h, w, 3), np.float32) * base
    elif kind == "noise":
        small = rng.normal(0, rng.uniform(15, 60), (int(rng.integers(3, 24)), int(rng.integers(3, 24)), 3))
        img = cv2.resize(small.astype(np.float32), (w, h), interpolation=cv2.INTER_CUBIC) + base
        img += rng.normal(0, rng.uniform(0, 12), (h, w, 3)).astype(np.float32)
    else:
        other = rng.integers(0, 256, 3).astype(np.float32)
        angle = rng.uniform(0, 2 * np.pi)
        yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
        proj = (xx * math.cos(angle) + yy * math.sin(angle))
        proj = (proj - proj.min()) / max(proj.max() - proj.min(), 1)
        img = base * (1 - proj[..., None]) + other * proj[..., None]
    # Clutter: lines and rectangles that are not characters.
    for _ in range(int(rng.integers(0, 6))):
        colour = tuple(float(c) for c in rng.integers(0, 256, 3))
        p0 = (int(rng.integers(0, w)), int(rng.integers(0, h)))
        p1 = (int(rng.integers(0, w)), int(rng.integers(0, h)))
        if rng.random() < 0.5:
            cv2.line(img, p0, p1, colour, int(rng.integers(1, 6)), cv2.LINE_AA)
        else:
            cv2.rectangle(img, p0, p1, colour, int(rng.choice([-1, 1, 2, 3])))
    return img


def make_display(rng):
    """Draws the display (bezel + panel + glyphs) in its own coordinates.

    Returns (image float32 HxWx3, list of (class, polygons)) where polygons are the lit shapes.
    """
    H = 100.0
    W = H * rng.uniform(0.42, 0.62)
    T = H * rng.uniform(0.07, 0.17)
    gap = T * rng.uniform(0.04, 0.3)
    slant = math.tan(math.radians(rng.uniform(3, 13))) if rng.random() < 0.6 else 0.0
    bevel = rng.random() < 0.7
    dot_r = T * rng.uniform(0.5, 0.85)
    # Space between the inked cells; always wide enough for the decimal point plus a margin.
    pitch = W + T + max(W * rng.uniform(0.25, 0.65), 2 * dot_r + T * rng.uniform(0.3, 0.8))
    dot_square = rng.random() < 0.3
    rows = 2 if rng.random() < 0.15 else 1
    texts = [random_row_text(rng) for _ in range(rows)]
    n_cells = max(len(t) for t in texts) + (int(rng.integers(1, 3)) if rng.random() < 0.35 else 0)
    margin = H * rng.uniform(0.2, 0.6)
    row_gap = H * rng.uniform(0.25, 0.6)
    bezel = H * rng.uniform(0.0, 0.35) if rng.random() < 0.75 else 0.0
    ghost = rng.random() < 0.55

    style = rng.choice(["lcd", "led"], p=[0.45, 0.55])
    if style == "lcd":
        bg = np.array(rng.uniform([130, 150, 140], [215, 225, 220]), np.float32)  # grey/greenish
        if rng.random() < 0.3:
            bg = np.full(3, rng.uniform(150, 220), np.float32)
        ink = np.full(3, rng.uniform(5, 70), np.float32)
        ghost_col = bg - rng.uniform(8, 28)
    else:
        name = rng.choice(list(LED_COLOURS))
        ink = np.array(LED_COLOURS[name], np.float32) * rng.uniform(0.75, 1.0)
        bg = np.full(3, rng.uniform(0, 35), np.float32) + rng.uniform(0, 8, 3).astype(np.float32)
        ghost_col = bg + (ink - bg) * rng.uniform(0.06, 0.2)
    bezel_col = np.array(rng.integers(0, 256, 3), np.float32)

    panel_w = 2 * margin + n_cells * pitch + slant * H
    panel_h = 2 * margin + rows * H + (rows - 1) * row_gap
    total_w, total_h = panel_w + 2 * bezel, panel_h + 2 * bezel
    scale = 4.0  # draw at 4 px per unit, shift for sub-pixel accuracy
    img_w, img_h = int(math.ceil(total_w * scale)), int(math.ceil(total_h * scale))
    img = np.ones((img_h, img_w, 3), np.float32) * bezel_col
    cv2.rectangle(img, (int(bezel * scale), int(bezel * scale)),
                  (int((bezel + panel_w) * scale), int((bezel + panel_h) * scale)), [float(c) for c in bg], -1)
    lit_mask = np.zeros((img_h, img_w), np.float32)

    lines = segment_lines(W, H)
    chars = []  # (class, [polygons in display coords])
    ghost_polys, lit_polys = [], []
    for r, row in enumerate(texts):
        top = bezel + margin + r * (H + row_gap)
        first = n_cells - len(row)
        for i in range(n_cells):
            left = bezel + margin + i * pitch

            def place(poly):
                out = poly.copy()
                out[:, 0] += left + (H - out[:, 1]) * slant
                out[:, 1] += top
                return out

            segs = {k: place(segment_polygon(*lines[k], T, gap, bevel)) for k in "abcdefg"}
            dot = place(circle_polygon(W + (pitch - W) / 2, H - dot_r, dot_r, dot_square))
            if ghost:
                ghost_polys += list(segs.values()) + [dot]
            if i < first:
                continue
            ch, dot_after = row[i - first]
            variant = DIGIT_SEGMENTS[ch][int(rng.integers(0, len(DIGIT_SEGMENTS[ch])))]
            polys = [segs[k] for k in variant]
            lit_polys += polys
            chars.append((CLASSES.index(ch), polys))
            if dot_after:
                lit_polys.append(dot)
                chars.append((DOT, [dot]))

    def fill(target, polys, colour):
        pts = [np.round(p * scale * 16).astype(np.int32) for p in polys]
        cv2.fillPoly(target, pts, colour, cv2.LINE_AA, shift=4)

    if ghost_polys:
        fill(img, ghost_polys, [float(c) for c in ghost_col])
    fill(lit_mask, lit_polys, 1.0)
    if style == "led" and rng.random() < 0.7:  # glow around lit segments
        glow = cv2.GaussianBlur(lit_mask, (0, 0), T * scale * rng.uniform(0.3, 0.9))
        img += glow[..., None] * ink * rng.uniform(0.3, 0.8)
    img = img * (1 - lit_mask[..., None]) + ink * lit_mask[..., None]
    chars = [(c, [p * scale for p in polys]) for c, polys in chars]
    return np.clip(img, 0, 255), chars


def random_quad(rng, w, h, canvas_w, canvas_h):
    """Corners (tl, tr, br, bl) of the display in the scene, or None if it does not fit."""
    aspect = h / w
    frac = rng.uniform(0.3, 0.96)
    dw = canvas_w * frac
    dh = dw * aspect
    if dh > canvas_h * 0.92:
        dh = canvas_h * rng.uniform(0.3, 0.92)
        dw = dh / aspect
    angle = math.radians(rng.normal(0, 4))
    cx = rng.uniform(dw / 2, canvas_w - dw / 2)
    cy = rng.uniform(dh / 2, canvas_h - dh / 2)
    corners = np.array([(-dw / 2, -dh / 2), (dw / 2, -dh / 2), (dw / 2, dh / 2), (-dw / 2, dh / 2)])
    rot = np.array([[math.cos(angle), -math.sin(angle)], [math.sin(angle), math.cos(angle)]])
    corners = corners @ rot.T
    corners += rng.uniform(-1, 1, (4, 2)) * min(dw, dh) * rng.uniform(0, 0.18)
    corners += (cx, cy)
    if corners.min() < 1 or corners[:, 0].max() > canvas_w - 1 or corners[:, 1].max() > canvas_h - 1:
        return None
    return corners.astype(np.float32)


def render(seed, index, size):
    """Returns (BGR uint8 image of size x size, list of (class, cx, cy, w, h) normalised)."""
    rng = np.random.default_rng([seed, index])
    big = size * 2  # draw the scene at twice the size, then shrink (anti-aliasing)
    while True:
        display, chars = make_display(rng)
        # Sometimes the scene does not fill the square: letterbox bars like the reader adds.
        scene_w, scene_h = big, big
        if rng.random() < 0.3:
            if rng.random() < 0.5:
                scene_h = int(big * rng.uniform(0.45, 0.95))
            else:
                scene_w = int(big * rng.uniform(0.45, 0.95))
        quad = random_quad(rng, display.shape[1], display.shape[0], scene_w, scene_h)
        if quad is not None:
            break
    dh, dw = display.shape[:2]
    src = np.array([(0, 0), (dw, 0), (dw, dh), (0, dh)], np.float32)
    homography = cv2.getPerspectiveTransform(src, quad)
    scene = background(rng, scene_h, scene_w)
    warped = cv2.warpPerspective(display, homography, (scene_w, scene_h), flags=cv2.INTER_AREA)
    mask = cv2.warpPerspective(np.ones((dh, dw), np.float32), homography, (scene_w, scene_h),
                               flags=cv2.INTER_LINEAR)[..., None]
    scene = scene * (1 - mask) + warped * mask

    # Glare: a soft bright ellipse somewhere over the display.
    if rng.random() < 0.3:
        gx, gy = quad[int(rng.integers(0, 4))] * rng.uniform(0.3, 0.7) + quad.mean(0) * 0.5
        glare = np.zeros((scene_h, scene_w), np.float32)
        axes = (int(rng.uniform(0.05, 0.3) * scene_w), int(rng.uniform(0.03, 0.15) * scene_h))
        cv2.ellipse(glare, (int(gx), int(gy)), axes, rng.uniform(0, 180), 0, 360, 1.0, -1)
        glare = cv2.GaussianBlur(glare, (0, 0), max(axes) * 0.4 + 1)
        scene += glare[..., None] * rng.uniform(40, 170)

    canvas = np.full((big, big, 3), LETTERBOX_GREY, np.float32)
    ox, oy = (big - scene_w) // 2, (big - scene_h) // 2
    canvas[oy:oy + scene_h, ox:ox + scene_w] = scene
    img = cv2.resize(np.clip(canvas, 0, 255), (size, size), interpolation=cv2.INTER_AREA)

    # Photometric changes at the final size.
    img = img * rng.uniform(0.7, 1.25) + rng.uniform(-30, 30)
    if rng.random() < 0.45:
        if rng.random() < 0.6:
            img = cv2.GaussianBlur(img, (0, 0), rng.uniform(0.4, 1.6))
        else:
            k = int(rng.integers(3, 8))
            kernel = np.zeros((k, k), np.float32)
            kernel[k // 2, :] = 1.0 / k
            rot = cv2.getRotationMatrix2D((k / 2 - 0.5, k / 2 - 0.5), rng.uniform(0, 180), 1.0)
            kernel = cv2.warpAffine(kernel, rot, (k, k))
            img = cv2.filter2D(img, -1, kernel / max(kernel.sum(), 1e-6))
    if rng.random() < 0.5:
        img = img + rng.normal(0, rng.uniform(2, 14), img.shape).astype(np.float32)
    if rng.random() < 0.08:
        img = np.repeat(cv2.cvtColor(np.clip(img, 0, 255).astype(np.uint8), cv2.COLOR_BGR2GRAY)[..., None], 3, 2)
    img = np.clip(img, 0, 255).astype(np.uint8)

    labels = []
    for cls, polys in chars:
        pts = np.concatenate(polys).astype(np.float32).reshape(-1, 1, 2)
        pts = cv2.perspectiveTransform(pts, homography).reshape(-1, 2) + (ox, oy)
        x0, y0 = pts.min(0)
        x1, y1 = pts.max(0)
        if cls == DOT:
            pw, ph = (x1 - x0) * 0.5, (y1 - y0) * 0.5
            x0, y0, x1, y1 = x0 - pw, y0 - ph, x1 + pw, y1 + ph
        x0, y0 = max(x0, 0), max(y0, 0)
        x1, y1 = min(x1, big), min(y1, big)
        labels.append((cls, (x0 + x1) / 2 / big, (y0 + y1) / 2 / big, (x1 - x0) / big, (y1 - y0) / big))
    return img, labels


def write_one(job):
    seed, index, size, out, quality_seed = job
    name = f"{index:06d}"
    img_path = os.path.join(out, "images", name + ".jpg")
    label_path = os.path.join(out, "labels", name + ".txt")
    if os.path.exists(img_path) and os.path.exists(label_path):
        return
    img, labels = render(seed, index, size)
    quality = int(np.random.default_rng([quality_seed, index]).integers(35, 96))  # JPEG artefacts
    # Write to temporary names and rename, label last: an interrupted run never leaves a
    # half-written pair that a resumed run would skip.
    ok, data = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, quality])
    with open(img_path + ".tmp", "wb") as f:
        f.write(data.tobytes())
    os.replace(img_path + ".tmp", img_path)
    with open(label_path + ".tmp", "w") as f:
        for cls, cx, cy, w, h in labels:
            f.write(f"{cls} {cx:.6f} {cy:.6f} {w:.6f} {h:.6f}\n")
    os.replace(label_path + ".tmp", label_path)


def init_worker():
    cv2.setNumThreads(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--split", required=True, help="train, val, ... (sub folder name)")
    parser.add_argument("--count", type=int, required=True)
    parser.add_argument("--seed", type=int, required=True, help="use a different seed per split")
    parser.add_argument("--size", type=int, default=320, help="square image size in px (default 320)")
    parser.add_argument("--out", default=DEFAULT_OUT)
    parser.add_argument("--workers", type=int, default=os.cpu_count())
    args = parser.parse_args()

    out = os.path.join(args.out, args.split)
    os.makedirs(os.path.join(out, "images"), exist_ok=True)
    os.makedirs(os.path.join(out, "labels"), exist_ok=True)
    meta_path = os.path.join(out, "meta.json")
    meta = {"seed": args.seed, "size": args.size, "classes": CLASSES, "letterbox_grey": LETTERBOX_GREY}
    if os.path.exists(meta_path):
        old = json.load(open(meta_path))
        if {k: old.get(k) for k in meta} != meta:
            sys.exit(f"{out} was made with other settings ({old}); delete it or use another --split")
    json.dump({**meta, "count": args.count}, open(meta_path, "w"), indent=1)
    with open(os.path.join(args.out, "classes.txt"), "w") as f:
        f.write("\n".join(CLASSES) + "\n")

    jobs = [(args.seed, i, args.size, out, args.seed + 1_000_003) for i in range(args.count)]
    with Pool(args.workers, initializer=init_worker) as pool:
        for done, _ in enumerate(pool.imap_unordered(write_one, jobs, chunksize=64), 1):
            if done % 1000 == 0 or done == args.count:
                print(f"{args.split}: {done}/{args.count}", flush=True)


if __name__ == "__main__":
    main()
