#!/usr/bin/env python3
"""Counts the learned parameters of compiled Core ML models from their model.mil.

Usage: python3 scripts/count_model_params.py ModelAssets/NeedleModels/*.mlmodelc

Every non-scalar floating-point `const()` tensor is a weight (convolution weights and biases; BatchNorm is
already folded into them by the conversion), except YOLO's anchor and stride tables, which are
recognised by their last dimension being the anchor count (8400 for 640x640 inputs).
"""
import math
import re
import sys
from pathlib import Path

CONST = re.compile(r"tensor<(fp16|fp32), \[([0-9, ]*)\]> (\S+) = const\(\)")
ANCHORS = 8400


def count(mil: Path) -> tuple[int, int]:
    params = skipped = 0
    for line in mil.read_text().splitlines():
        match = CONST.search(line)
        if not match:
            continue
        dims = [int(d) for d in match.group(2).split(",") if d.strip()]
        if not dims:
            continue  # scalars are operation settings (epsilon, scale), not weights
        n = math.prod(dims)
        if dims[-1] == ANCHORS:
            skipped += n
        else:
            params += n
    return params, skipped


for arg in sys.argv[1:]:
    path = Path(arg)
    mil = path / "model.mil" if path.is_dir() else path
    params, skipped = count(mil)
    print(f"{path.name}: {params:,} parameters ({params / 1e6:.1f} M); "
          f"{skipped:,} anchor/stride values not counted")
