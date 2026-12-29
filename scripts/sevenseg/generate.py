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
--lcd-thin (default 0.35) is the share of Mitutoyo-style LCD images (thin italic segments, yellowish
panel in a dark case, moire). The 20k/2k sets of US-002 were made before it existed = --lcd-thin 0.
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
# Extra key of the random streams used only by the lcd_thin style.
LCD_THIN_STREAM = 0x1CD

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


def render(seed, index, size, lcd_thin=0.0):
    """Returns (BGR uint8 image of size x size, list of (class, cx, cy, w, h) normalised).

    With probability lcd_thin the image is a Mitutoyo-style LCD (render_lcd_thin). That choice and
    the whole lcd_thin image use their OWN random streams, so with lcd_thin = 0 every other image is
    exactly what it was before the style existed.
    """
    if lcd_thin > 0 and np.random.default_rng([seed, index, LCD_THIN_STREAM]).random() < lcd_thin:
        return render_lcd_thin(np.random.default_rng([seed, index, LCD_THIN_STREAM, 1]), size)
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


# ---------------------------------------------------------------------------------------------
# lcd_thin: Mitutoyo-style indicator LCD (US-001 of the fine-tune run). Thin italic segments with
# clear gaps, a yellowish or greenish-grey panel inside a dark round or rounded case, a thin long
# leading minus, a small decimal point low between two digits, sometimes a small unlabelled unit
# text or mark to the right, and moire from photographing a screen. Only lit characters are
# labelled; no dot-like mark is drawn anywhere except a real decimal point.

UNIT_TEXTS = ["in", "mm", "IN", "MM", "inch", "um"]


def put_text(img, word, org, fs, colour, thickness):
    """cv2.putText for a float image (putText only draws on uint8)."""
    (tw, th), base = cv2.getTextSize(word, cv2.FONT_HERSHEY_SIMPLEX, fs, thickness)
    pad = thickness + 2
    x0, y0 = max(org[0] - pad, 0), max(org[1] - th - pad, 0)
    x1, y1 = min(org[0] + tw + pad, img.shape[1]), min(org[1] + base + pad, img.shape[0])
    if x1 <= x0 or y1 <= y0:
        return
    mask = np.zeros((y1 - y0, x1 - x0), np.uint8)  # only the text's own rectangle
    cv2.putText(mask, word, (org[0] - x0, org[1] - y0), cv2.FONT_HERSHEY_SIMPLEX, fs, 255, thickness, cv2.LINE_AA)
    m = (mask.astype(np.float32) / 255)[..., None]
    roi = img[y0:y1, x0:x1]
    roi[:] = roi * (1 - m) + np.asarray(colour, np.float32) * m


def lcd_thin_text(rng):
    """(minus lit?, [(digit, dot_after)]) for one indicator reading: 2-6 digits, mostly a dot."""
    n = int(rng.integers(2, 7))
    digits = [str(int(d)) for d in rng.integers(0, 10, n)]
    if rng.random() < 0.4:
        digits[0] = "0"  # readings like 0.02365
        dot_at = 0
    elif rng.random() < 0.75:
        dot_at = int(rng.integers(0, n - 1))
    else:
        dot_at = None
    return rng.random() < 0.5, [(d, i == dot_at) for i, d in enumerate(digits)]


def make_lcd_thin(rng):
    """Draws the whole indicator (case + panel + glyphs) in its own pixels.

    Returns (image float32 HxWx3, alpha float32 HxW = 1 on the case, list of (class, polygons)).
    """
    H = 100.0
    W = H * rng.uniform(0.42, 0.58)
    T = H * rng.uniform(0.05, 0.09)  # stroke 5-9 % of the digit height
    gap = T * rng.uniform(0.6, 1.2)  # clear gaps between neighbouring segments
    slant = math.tan(math.radians(rng.uniform(6, 14)))
    bevel = rng.random() < 0.8
    dot_r = T * rng.uniform(0.6, 0.95)
    pitch = W + T + max(W * rng.uniform(0.2, 0.45), 2 * dot_r + T * rng.uniform(0.6, 1.2))
    minus_len = W * rng.uniform(0.8, 1.2)
    minus_lit, cells = lcd_thin_text(rng)
    minus_slot = minus_lit or rng.random() < 0.7
    n_cells = len(cells) + (int(rng.integers(1, 3)) if rng.random() < 0.35 else 0)
    unit = rng.choice(["none", "text", "bar", "arrow"], p=[0.45, 0.3, 0.15, 0.1])
    mx, my = H * rng.uniform(0.2, 0.55), H * rng.uniform(0.18, 0.45)
    minus_w = (minus_len + T * rng.uniform(1.0, 2.5)) if minus_slot else 0.0
    unit_w = H * rng.uniform(0.45, 0.7) if unit != "none" else 0.0
    panel_w = 2 * mx + minus_w + n_cells * pitch + slant * H + unit_w
    panel_h = 2 * my + H

    frame = H * rng.uniform(0.06, 0.25)
    round_case = rng.random() < 0.6
    if round_case:
        r_needed = math.hypot(panel_w / 2 + frame, panel_h / 2 + frame)
        radius = max(r_needed * rng.uniform(1.02, 1.15), (panel_w / 2) / rng.uniform(0.5, 0.8))
        case_w = case_h = 2 * radius
        # The panel sits a little above the centre if there is room.
        room = math.sqrt(max(radius ** 2 - (panel_w / 2 + frame) ** 2, 0)) - (panel_h / 2 + frame)
        py = case_h / 2 - panel_h / 2 - rng.uniform(0, 0.8) * max(room, 0)
    else:
        case_w = (panel_w + 2 * frame) / rng.uniform(0.55, 0.85)
        case_h = (panel_h + 2 * frame) * rng.uniform(1.4, 2.6)
        py = (case_h - panel_h) * rng.uniform(0.25, 0.45)
    px = (case_w - panel_w) / 2
    # Pixels per unit: enough detail for the 640 px scene, without drawing a 3000 px case.
    scale = min(4.0, max(1.5, 1800 / max(case_w, case_h)))
    img_w, img_h = int(math.ceil(case_w * scale)), int(math.ceil(case_h * scale))

    def p(x, y):
        return int(round(x * scale)), int(round(y * scale))

    alpha = np.zeros((img_h, img_w), np.float32)
    if round_case:
        cv2.circle(alpha, p(case_w / 2, case_h / 2), int(radius * scale), 1.0, -1, cv2.LINE_AA)
    else:
        rr = min(case_w, case_h) * rng.uniform(0.08, 0.25)
        cv2.rectangle(alpha, p(rr, 0), p(case_w - rr, case_h), 1.0, -1)
        cv2.rectangle(alpha, p(0, rr), p(case_w, case_h - rr), 1.0, -1)
        for cx, cy in [(rr, rr), (case_w - rr, rr), (rr, case_h - rr), (case_w - rr, case_h - rr)]:
            cv2.circle(alpha, p(cx, cy), int(rr * scale), 1.0, -1, cv2.LINE_AA)

    case_col = np.full(3, rng.uniform(25, 85), np.float32) + rng.uniform(-10, 10, 3).astype(np.float32)
    img = np.ones((img_h, img_w, 3), np.float32) * case_col
    # Soft shading across the case.
    yy, xx = np.mgrid[0:img_h, 0:img_w].astype(np.float32)
    shade = 1 + rng.uniform(-0.25, 0.25) * (xx / img_w - 0.5) + rng.uniform(-0.25, 0.25) * (yy / img_h - 0.5)
    img *= shade[..., None]

    # Case decorations, all outside the panel and none dot-sized: brand text above, buttons below.
    light = [float(c) for c in np.full(3, rng.uniform(150, 230))]
    if rng.random() < 0.6 and py > H * 0.5:
        word = "".join(chr(int(c)) for c in rng.integers(97, 123, int(rng.integers(4, 9))))
        fs = H * rng.uniform(0.18, 0.3) * scale / 22
        (tw, th), _ = cv2.getTextSize(word, cv2.FONT_HERSHEY_SIMPLEX, fs, 1)
        org = (int(case_w * scale / 2 - tw / 2), int((py - frame - H * 0.15) * scale))
        if org[1] - th > 0:
            put_text(img, word, org, fs, light, max(1, int(fs * 2)))
    below = case_h - (py + panel_h + frame)
    if rng.random() < 0.6 and below > H * 0.9:
        n_btn = int(rng.integers(2, 4))
        br = H * rng.uniform(0.25, 0.4)
        by = py + panel_h + frame + below * rng.uniform(0.35, 0.5)
        for k in range(n_btn):
            bx = case_w / 2 + (k - (n_btn - 1) / 2) * br * rng.uniform(2.6, 3.4)
            col = [float(c) for c in rng.integers(30, 200, 3)]
            cv2.circle(img, p(bx, by), int(br * scale), [float(c) * 0.5 for c in case_col], -1, cv2.LINE_AA)
            cv2.circle(img, p(bx, by), int(br * 0.8 * scale), col, -1, cv2.LINE_AA)

    # Panel: dark frame, then the LCD background with a gentle gradient.
    cv2.rectangle(img, p(px - frame, py - frame), p(px + panel_w + frame, py + panel_h + frame),
                  [float(c) for c in case_col * rng.uniform(0.2, 0.6)], -1)
    if rng.random() < 0.65:  # yellowish (BGR)
        bg = np.array([rng.uniform(80, 170), rng.uniform(170, 230), rng.uniform(185, 240)], np.float32)
    else:  # greenish grey
        bg = np.array([rng.uniform(130, 185), rng.uniform(160, 210), rng.uniform(140, 195)], np.float32)
    x0, y0 = p(px, py)
    x1, y1 = p(px + panel_w, py + panel_h)
    gy, gx = np.mgrid[0:y1 - y0, 0:x1 - x0].astype(np.float32)
    grad = 1 + rng.uniform(-0.12, 0.12) * (gx / max(x1 - x0, 1) - 0.5) + rng.uniform(-0.12, 0.12) * (gy / max(y1 - y0, 1) - 0.5)
    img[y0:y1, x0:x1] = bg * grad[..., None]
    ink = np.full(3, rng.uniform(15, 75), np.float32) + rng.uniform(-8, 8, 3).astype(np.float32)
    ghost = rng.random() < 0.3
    ghost_col = bg - rng.uniform(5, 14)

    lines = segment_lines(W, H)
    top = py + my

    def place(poly, left):
        out = poly.copy()
        out[:, 0] += left + (H - out[:, 1]) * slant
        out[:, 1] += top
        return out

    chars, lit_polys, ghost_polys, mark_polys = [], [], [], []
    left0 = px + mx
    first = n_cells - len(cells)
    if minus_slot:
        # Right before the first digit (blank leading cells are left of the minus).
        bar = segment_polygon((0, H / 2), (minus_len, H / 2), T, 0.0, bevel)
        bar = place(bar, left0 + first * pitch)
        if minus_lit:
            lit_polys.append(bar)
            chars.append((MINUS, [bar]))
        elif ghost:
            ghost_polys.append(bar)
    for i in range(n_cells):
        left = left0 + (minus_w if i >= first else 0.0) + i * pitch
        segs = {k: place(segment_polygon(*lines[k], T, gap, bevel), left) for k in "abcdefg"}
        if ghost:
            ghost_polys += list(segs.values())  # never a ghost decimal point
        if i < first:
            continue
        ch, dot_after = cells[i - first]
        variant = DIGIT_SEGMENTS[ch][int(rng.integers(0, len(DIGIT_SEGMENTS[ch])))]
        polys = [segs[k] for k in variant]
        lit_polys += polys
        chars.append((CLASSES.index(ch), polys))
        if dot_after:
            dot = place(circle_polygon(W + (pitch - W) / 2, H - dot_r, dot_r, rng.random() < 0.3), left)
            lit_polys.append(dot)
            chars.append((DOT, [dot]))

    # The unlabelled unit text or mark right of the digits.
    ux = left0 + minus_w + n_cells * pitch + slant * H * 0.5
    if unit == "text":
        word = str(rng.choice(UNIT_TEXTS))
        fs = H * rng.uniform(0.2, 0.32) * scale / 22
        uy = top + (H * rng.uniform(0.25, 0.4) if rng.random() < 0.4 else H)
        put_text(img, word, (int(ux * scale), int(uy * scale)), fs, ink, max(1, int(fs * 1.5)))
    elif unit == "bar":
        uy = top + H * rng.choice([0.15, 0.5, 0.85])
        mark_polys.append(segment_polygon((ux, uy), (ux + W * rng.uniform(0.25, 0.4), uy), T, 0.0, bevel))
    elif unit == "arrow":
        uy = top + H * rng.uniform(0.6, 0.9)
        s = H * rng.uniform(0.12, 0.2)
        mark_polys.append(np.array([(ux, uy), (ux + s, uy - s * 0.7), (ux + s, uy + s * 0.7)], np.float64))

    def fill(target, polys, colour):
        pts = [np.round(q * scale * 16).astype(np.int32) for q in polys]
        cv2.fillPoly(target, pts, colour, cv2.LINE_AA, shift=4)

    if ghost_polys:
        fill(img, ghost_polys, [float(c) for c in ghost_col])
    lit_mask = np.zeros((img_h, img_w), np.float32)
    fill(lit_mask, lit_polys + mark_polys, 1.0)
    img = img * (1 - lit_mask[..., None]) + ink * lit_mask[..., None]
    chars = [(c, [q * scale for q in polys]) for c, polys in chars]
    panel = np.array([(px, py), (px + panel_w, py), (px + panel_w, py + panel_h), (px, py + panel_h)]) * scale
    return np.clip(img, 0, 255), alpha, chars, panel


def add_moire(img, rng):
    """Fine sine stripes or a screen-like dot grid; the caller then rescales WITHOUT area averaging."""
    h, w = img.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    amp = rng.uniform(0.08, 0.3)
    if rng.random() < 0.6:
        out = img.copy()
        for _ in range(int(rng.integers(1, 3))):
            period = rng.uniform(1.6, 5.0)
            ang = rng.uniform(0, np.pi)
            phase = (xx * math.cos(ang) + yy * math.sin(ang)) * 2 * np.pi / period
            offsets = rng.uniform(0, 2 * np.pi, 3) if rng.random() < 0.6 else np.zeros(3)
            stripes = np.stack([np.sin(phase + o) for o in offsets], axis=2)
            out = out * (1 + amp * stripes)
        return out
    period = rng.uniform(1.8, 4.5)
    ang = rng.uniform(0, np.pi / 2)
    u = xx * math.cos(ang) + yy * math.sin(ang)
    v = -xx * math.sin(ang) + yy * math.cos(ang)
    dots = (np.cos(u * 2 * np.pi / period) * np.cos(v * 2 * np.pi / period))
    return img * (1 + amp * dots[..., None])


def render_lcd_thin(rng, size):
    """Same output as render(), for one lcd_thin image; rng is this image's own stream."""
    big = size * 2
    while True:
        display, alpha, chars, panel = make_lcd_thin(rng)
        scene_w, scene_h = big, big
        if rng.random() < 0.25:
            if rng.random() < 0.5:
                scene_h = int(big * rng.uniform(0.5, 0.95))
            else:
                scene_w = int(big * rng.uniform(0.5, 0.95))
        # The panel (the display) spans 30-100 % of the canvas width; the case may be cropped.
        panel_w = panel[1, 0] - panel[0, 0]
        frac = rng.uniform(0.3, 1.0) if rng.random() < 0.8 else rng.uniform(0.85, 1.0)
        s = frac * scene_w / panel_w
        ang = math.radians(rng.normal(0, 4))
        rot = np.array([[math.cos(ang), -math.sin(ang)], [math.sin(ang), math.cos(ang)]]) * s
        pc = panel.mean(0)
        target = np.array([rng.uniform(0.3, 0.7) * scene_w, rng.uniform(0.3, 0.7) * scene_h])
        dh, dw = display.shape[:2]
        src = np.array([(0, 0), (dw, 0), (dw, dh), (0, dh)], np.float32)
        dst = (src - pc) @ rot.T + target
        dst += rng.uniform(-1, 1, (4, 2)) * dw * s * rng.uniform(0, 0.06)
        homography = cv2.getPerspectiveTransform(src, dst.astype(np.float32))
        all_pts = np.concatenate([q for _, polys in chars for q in polys]).astype(np.float32).reshape(-1, 1, 2)
        moved = cv2.perspectiveTransform(all_pts, homography).reshape(-1, 2)
        if moved.min() > 2 and moved[:, 0].max() < scene_w - 2 and moved[:, 1].max() < scene_h - 2:
            break
    scene = background(rng, scene_h, scene_w)
    if rng.random() < 0.5:  # warm light, as under indoor lamps
        scene *= np.array([rng.uniform(0.55, 0.9), rng.uniform(0.85, 1.0), rng.uniform(1.0, 1.15)], np.float32)
    warped = cv2.warpPerspective(display, homography, (scene_w, scene_h), flags=cv2.INTER_AREA)
    mask = cv2.warpPerspective(alpha, homography, (scene_w, scene_h), flags=cv2.INTER_LINEAR)[..., None]
    scene = scene * (1 - mask) + warped * mask
    if rng.random() < 0.5:  # the same warm cast over the indicator too
        scene *= np.array([rng.uniform(0.6, 0.95), rng.uniform(0.9, 1.0), rng.uniform(1.0, 1.12)], np.float32)
    if rng.random() < 0.25:
        gx, gy = dst[int(rng.integers(0, 4))] * rng.uniform(0.2, 0.5) + target * (1 - 0.35)
        glare = np.zeros((scene_h, scene_w), np.float32)
        axes = (int(rng.uniform(0.05, 0.3) * scene_w), int(rng.uniform(0.03, 0.15) * scene_h))
        cv2.ellipse(glare, (int(gx), int(gy)), axes, rng.uniform(0, 180), 0, 360, 1.0, -1)
        glare = cv2.GaussianBlur(glare, (0, 0), max(axes) * 0.4 + 1)
        scene += glare[..., None] * rng.uniform(30, 120)

    canvas = np.full((big, big, 3), LETTERBOX_GREY, np.float32)
    ox, oy = (big - scene_w) // 2, (big - scene_h) // 2
    moire = rng.random() < 0.3
    if moire:
        scene = add_moire(scene, rng)
    canvas[oy:oy + scene_h, ox:ox + scene_w] = scene
    interp = cv2.INTER_LINEAR if moire else cv2.INTER_AREA  # linear keeps the aliasing (moire)
    img = cv2.resize(np.clip(canvas, 0, 255), (size, size), interpolation=interp)

    img = img * rng.uniform(0.75, 1.2) + rng.uniform(-25, 25)
    if rng.random() < 0.3:
        if rng.random() < 0.6:
            img = cv2.GaussianBlur(img, (0, 0), rng.uniform(0.5, 1.8))
        else:
            k = int(rng.integers(3, 8))
            kernel = np.zeros((k, k), np.float32)
            kernel[k // 2, :] = 1.0 / k
            krot = cv2.getRotationMatrix2D((k / 2 - 0.5, k / 2 - 0.5), rng.uniform(0, 180), 1.0)
            kernel = cv2.warpAffine(kernel, krot, (k, k))
            img = cv2.filter2D(img, -1, kernel / max(kernel.sum(), 1e-6))
    if rng.random() < 0.5:
        img = img + rng.normal(0, rng.uniform(2, 10), img.shape).astype(np.float32)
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
    seed, index, size, out, quality_seed, lcd_thin = job
    name = f"{index:06d}"
    img_path = os.path.join(out, "images", name + ".jpg")
    label_path = os.path.join(out, "labels", name + ".txt")
    if os.path.exists(img_path) and os.path.exists(label_path):
        return
    img, labels = render(seed, index, size, lcd_thin)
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
    parser.add_argument("--lcd-thin", type=float, default=0.35,
                        help="share of Mitutoyo-style thin italic LCD images (default 0.35; 0 = the "
                             "output of the generator before this style existed)")
    args = parser.parse_args()

    out = os.path.join(args.out, args.split)
    os.makedirs(os.path.join(out, "images"), exist_ok=True)
    os.makedirs(os.path.join(out, "labels"), exist_ok=True)
    meta_path = os.path.join(out, "meta.json")
    meta = {"seed": args.seed, "size": args.size, "classes": CLASSES, "letterbox_grey": LETTERBOX_GREY,
            "lcd_thin": args.lcd_thin}
    if os.path.exists(meta_path):
        old = json.load(open(meta_path))
        old.setdefault("lcd_thin", 0.0)  # splits made before the style existed
        if {k: old.get(k) for k in meta} != meta:
            sys.exit(f"{out} was made with other settings ({old}); delete it or use another --split")
    json.dump({**meta, "count": args.count}, open(meta_path, "w"), indent=1)
    with open(os.path.join(args.out, "classes.txt"), "w") as f:
        f.write("\n".join(CLASSES) + "\n")

    jobs = [(args.seed, i, args.size, out, args.seed + 1_000_003, args.lcd_thin) for i in range(args.count)]
    with Pool(args.workers, initializer=init_worker) as pool:
        for done, _ in enumerate(pool.imap_unordered(write_one, jobs, chunksize=64), 1):
            if done % 1000 == 0 or done == args.count:
                print(f"{args.split}: {done}/{args.count}", flush=True)


if __name__ == "__main__":
    main()
