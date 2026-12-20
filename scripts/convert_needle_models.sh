#!/bin/bash
# Downloads two needle models made for analog gauges, converts them to Core ML, and puts the
# compiled models with their licences into ModelAssets/NeedleModels. Needs Xcode and Python 3.12.
# Usage: scripts/convert_needle_models.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$REPO_ROOT/ModelAssets/NeedleModels"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Usage: fetch <url> <sha256> <file>
fetch() {
  curl --fail --location --silent --show-error --retry 3 --output "$3" "$1"
  echo "$2  $3" | shasum -a 256 --check --quiet
}

LENS="https://huggingface.co/Turhan123/gaugelens-dial-reader/resolve/450171401d390ab379b87f4d94f3356fc0d37150"
POSE="https://huggingface.co/uhyon/mv2npp-gauge-pose/resolve/f35311d3d839c346ac12fb73aa34048c44df9741"
fetch "$LENS/point_heatmaps.onnx" \
  b0b918cd0228e589be736953ebe79640ea768d08eb233c0cfe33ffe9336c8436 "$WORK/GaugelensPoints.onnx"
fetch "$POSE/best.onnx" \
  b4f6583ddf25f5b67fb8e006704ed7a0e5eeeadd8c0430db83f21ceef27c945b "$WORK/GaugePose.onnx"

python3.12 -m venv "$WORK/venv"
"$WORK/venv/bin/pip" install --quiet coremltools==9.0 torch==2.7.0 torchvision==0.22.0 \
  onnx==1.24.0 onnx2torch==1.5.15 onnxruntime==1.32.0 numpy==2.2.6
mkdir "$WORK/out"
"$WORK/venv/bin/python" -W ignore "$REPO_ROOT/scripts/convert_needle_models.py" "$WORK" "$WORK/out"

for name in GaugelensPoints GaugePose; do
  xcrun coremlcompiler compile "$WORK/out/$name.mlpackage" "$WORK/out" > /dev/null
done
curl --fail --location --silent --show-error --output "$WORK/out/GaugelensPoints-LICENSE.txt" "$LENS/LICENSE"
cat > "$WORK/out/NOTICE.txt" <<'NOTICE'
GaugelensPoints: point_heatmaps.onnx from https://huggingface.co/Turhan123/gaugelens-dial-reader,
converted to Core ML. Apache License 2.0, see GaugelensPoints-LICENSE.txt.

GaugePose: best.onnx from https://huggingface.co/uhyon/mv2npp-gauge-pose, converted to Core ML.
Its model card says MIT, but the file itself names the AGPL-3.0 License of Ultralytics YOLO11
(https://ultralytics.com/license). Clarify this before distributing the app.
NOTICE

rm -rf "$DEST"
mkdir -p "$DEST"
mv "$WORK/out/"*.mlmodelc "$WORK/out/"*.txt "$DEST/"
echo "Models ready: $DEST"
