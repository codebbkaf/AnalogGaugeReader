"""Converts the trained detector (best.pt from train.py) to Core ML and checks it against PyTorch.

Usage:
  .venv/bin/python export_coreml.py --checkpoint ../../TrainingData/sevenseg/run/best.pt \
      --out ../../ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage \
      --check-images ../../TrainingData/sevenseg/val/images

Model interface (what the Swift reader uses):
  input   image    RGB image 320x320 (letterbox with grey 114, keep the aspect ratio)
  output  heatmap  Float32 1x12x80x80: class score 0...1 at peak cells, 0 elsewhere
                   (classes 0-9, 10 = '.', 11 = '-')
  output  box      Float32 1x4x80x80: offset x, offset y, width, height in cells (1 cell = 4 px);
                   for a peak at (row, col): centre = ((col + ox) * 4, (row + oy) * 4) px
"""

import argparse
import glob
import os
import shutil

import coremltools as ct
import cv2
import numpy as np
import torch
from PIL import Image

from model import CLASS_NAMES, INPUT_SIZE, STRIDE, DeployNet, SevenSegmentNet, decode


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--checkpoint", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--check-images", required=True, help="folder of 320x320 JPEGs to compare PyTorch and Core ML on")
    ap.add_argument("--check-count", type=int, default=20)
    args = ap.parse_args()

    net = SevenSegmentNet()
    ck = torch.load(args.checkpoint, map_location="cpu", weights_only=False)
    net.load_state_dict(ck["model"])
    deploy = DeployNet(net).eval()

    example = torch.rand(1, 3, INPUT_SIZE, INPUT_SIZE)
    traced = torch.jit.trace(deploy, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, INPUT_SIZE, INPUT_SIZE), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="heatmap"), ct.TensorType(name="box")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
    )
    mlmodel.short_description = (
        "Seven-segment character detector (self-trained, CenterNet-style). Input: 320x320 RGB, letterboxed with grey 114. "
        "heatmap 1x12x80x80: peak-only class scores (0-9, 10='.', 11='-'); box 1x4x80x80: offset x, offset y, width, height in 4-px cells."
    )
    mlmodel.author = "AnalogGaugeReader project (trained on synthetic data from scripts/sevenseg/generate.py)"
    mlmodel.license = "Self-trained; code and weights belong to this project"
    mlmodel.version = "1"
    mlmodel.user_defined_metadata["classes"] = ",".join(CLASS_NAMES)
    mlmodel.user_defined_metadata["stride"] = str(STRIDE)
    mlmodel.user_defined_metadata["letterbox_grey"] = "114"
    mlmodel.user_defined_metadata["score_threshold"] = "0.3"
    mlmodel.input_description["image"] = "320x320 RGB, aspect kept, padded with grey 114"
    mlmodel.output_description["heatmap"] = "1x12x80x80 class scores at peak cells (0 elsewhere)"
    mlmodel.output_description["box"] = "1x4x80x80 offset x, offset y, width, height in cells (4 px)"

    if os.path.exists(args.out):
        shutil.rmtree(args.out)
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    mlmodel.save(args.out)
    size = sum(os.path.getsize(p) for p in glob.glob(os.path.join(args.out, "**"), recursive=True) if os.path.isfile(p))
    print(f"saved {args.out}: {size / 1e6:.2f} MB")

    # Compare PyTorch (float32) and Core ML (float16) on the same images.
    loaded = ct.models.MLModel(args.out)
    files = sorted(glob.glob(os.path.join(args.check_images, "*.jpg")))[: args.check_count]
    max_heat_diff = 0.0
    max_box_diff = 0.0
    same_detections = 0
    max_centre_diff = 0.0
    for f in files:
        rgb = cv2.cvtColor(cv2.imread(f), cv2.COLOR_BGR2RGB)
        x = torch.from_numpy(rgb).permute(2, 0, 1)[None].float() / 255
        with torch.no_grad():
            th, tb = deploy(x)
        out = loaded.predict({"image": Image.fromarray(rgb)})
        ch = torch.from_numpy(np.asarray(out["heatmap"], np.float32))
        cb = torch.from_numpy(np.asarray(out["box"], np.float32))
        # compare scores where either side has a peak, and boxes at PyTorch's detections
        peaks = (th > 0.05) | (ch > 0.05)
        if peaks.any():
            max_heat_diff = max(max_heat_diff, (th - ch)[peaks].abs().max().item())
        dt = decode(th[0], tb[0])
        dc = decode(ch[0], cb[0])
        if sorted(d[0] for d in dt) == sorted(d[0] for d in dc) and len(dt) == len(dc):
            same_detections += 1
            for a, b in zip(sorted(dt, key=lambda d: (d[0], d[2])), sorted(dc, key=lambda d: (d[0], d[2]))):
                max_centre_diff = max(max_centre_diff, abs((a[2] + a[4]) - (b[2] + b[4])) / 2, abs((a[3] + a[5]) - (b[3] + b[5])) / 2)
                max_box_diff = max(max_box_diff, abs((a[4] - a[2]) - (b[4] - b[2])), abs((a[5] - a[3]) - (b[5] - b[3])))
    print(f"compared {len(files)} images: same detections on {same_detections}; "
          f"max score diff {max_heat_diff:.4f}, max centre diff {max_centre_diff:.2f} px, max size diff {max_box_diff:.2f} px")
    ok = same_detections == len(files) and max_heat_diff < 0.05 and max_centre_diff < 1.0 and max_box_diff < 2.0
    print("PyTorch and Core ML agree" if ok else "MISMATCH between PyTorch and Core ML")
    raise SystemExit(0 if ok else 1)


if __name__ == "__main__":
    main()
