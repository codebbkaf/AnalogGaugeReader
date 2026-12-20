"""Converts the needle models from ONNX to Core ML. Run by convert_needle_models.sh.

usage: convert_needle_models.py <folder with the .onnx files> <output folder>
"""

import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import onnxruntime
import torch
from onnx2torch import convert

# Name, input side, precision, largest accepted difference in the output.
# GaugePose gives pixel coordinates, which 16 bits would shift by up to 7 pixels.
MODELS = [
    ("GaugelensPoints", 256, ct.precision.FLOAT16, 0.002),
    ("GaugePose", 640, ct.precision.FLOAT32, 0.1),
]


source, target = Path(sys.argv[1]), Path(sys.argv[2])
for name, side, precision, tolerance in MODELS:
    path = str(source / f"{name}.onnx")
    shape = (1, 3, side, side)
    torch.manual_seed(0)
    example = torch.rand(shape)
    session = onnxruntime.InferenceSession(path, providers=["CPUExecutionProvider"])
    expected = session.run(None, {session.get_inputs()[0].name: example.numpy()})[0]

    graph = onnx.load(path)
    # onnx2torch does not know the newest versions of Split and Resize. What the models use of
    # them is the same in version 13; the comparison below would show a mistake.
    graph.opset_import[0].version = 13
    model = convert(graph).eval()
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    package = ct.convert(
        traced, inputs=[ct.TensorType(name="image", shape=shape)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS17, compute_precision=precision)
    package.save(str(target / f"{name}.mlpackage"))

    actual = package.predict({"image": example.numpy()})["output"]
    difference = float(np.abs(actual - expected).max())
    print(f"{name}: output {expected.shape}, largest difference from ONNX {difference:.5f}")
    if actual.shape != expected.shape or difference > tolerance:
        sys.exit(f"Error: {name} does not match its ONNX original")
