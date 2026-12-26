#!/usr/bin/env python3
"""Draws the synthetic Excel-style chart and table used by the 今日任務 simulation.

Run once (not at app runtime); the PNGs are committed in AnalogGaugeReader/SimulationImages/
and listed in catalog.json with sourceURL "合成" and licence CC0.
Only Pillow is needed:  python3 scripts/simulation/make_synthetic_charts.py
"""
import os
from PIL import Image, ImageDraw, ImageFont

OUT = os.path.join(os.path.dirname(__file__), "..", "..", "AnalogGaugeReader", "SimulationImages")

BAR_DATA = [("一月", 120), ("二月", 95), ("三月", 143), ("四月", 88), ("五月", 167), ("六月", 131)]
TABLE_DATA = [("A 線", 412), ("B 線", 389), ("C 線", 455), ("D 線", 297), ("E 線", 508)]


def font(size):
    for path in ("/System/Library/Fonts/PingFang.ttc", "/System/Library/Fonts/STHeiti Medium.ttc",
                 "/System/Library/Fonts/Hiragino Sans GB.ttc"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    raise SystemExit("No CJK system font found")


def bar_chart(path):
    w, h = 1200, 800
    im = Image.new("RGB", (w, h), "white")
    d = ImageDraw.Draw(im)
    d.text((w / 2, 50), "每月產量（件）", font=font(40), fill="black", anchor="mm")
    left, right, top, bottom = 140, 1140, 120, 680
    vmax = 200
    for v in range(0, vmax + 1, 50):
        y = bottom - (bottom - top) * v / vmax
        d.line((left, y, right, y), fill="#d9d9d9", width=2)
        d.text((left - 15, y), str(v), font=font(26), fill="#595959", anchor="rm")
    d.line((left, top, left, bottom), fill="#595959", width=2)
    slot = (right - left) / len(BAR_DATA)
    for i, (label, value) in enumerate(BAR_DATA):
        x0 = left + slot * i + slot * 0.2
        x1 = left + slot * (i + 1) - slot * 0.2
        y = bottom - (bottom - top) * value / vmax
        d.rectangle((x0, y, x1, bottom), fill="#4472c4")
        d.text(((x0 + x1) / 2, y - 22), str(value), font=font(28), fill="black", anchor="mm")
        d.text(((x0 + x1) / 2, bottom + 35), label, font=font(28), fill="#404040", anchor="mm")
    im.save(path)


def table(path):
    w, h = 1000, 640
    im = Image.new("RGB", (w, h), "white")
    d = ImageDraw.Draw(im)
    d.text((w / 2, 50), "產線日報表", font=font(40), fill="black", anchor="mm")
    cols = [(100, 500), (500, 900)]
    row_h, top = 80, 110
    rows = [("產線", "今日產量（件）")] + [(a, str(b)) for a, b in TABLE_DATA]
    for r, (a, b) in enumerate(rows):
        y0, y1 = top + r * row_h, top + (r + 1) * row_h
        fill = "#4472c4" if r == 0 else ("#d9e1f2" if r % 2 else "white")
        color = "white" if r == 0 else "black"
        for (x0, x1), text in zip(cols, (a, b)):
            d.rectangle((x0, y0, x1, y1), fill=fill, outline="#8ea9db", width=2)
            d.text(((x0 + x1) / 2, (y0 + y1) / 2), text, font=font(32), fill=color, anchor="mm")
    im.save(path)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    bar_chart(os.path.join(OUT, "chart-08.png"))
    table(os.path.join(OUT, "chart-09.png"))
    print("written chart-08.png, chart-09.png to", os.path.abspath(OUT))
