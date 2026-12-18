#!/bin/bash
# Downloads the pinned MLX model into ModelAssets/. Safe to re-run: files that already
# match their SHA-256 are kept, and an interrupted download resumes.
# Usage: scripts/download_model.sh

set -euo pipefail

MODEL_ID="mlx-community/Qwen3-VL-2B-Instruct-4bit"
REVISION="9c4f5209e57b31f4b9dfba735de3fb983739c9cc"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$REPO_ROOT/ModelAssets/Qwen3-VL-2B-Instruct-4bit"

# "<sha256>  <file>" at REVISION. Update both together.
MANIFEST="\
ede73d0babc5bc8fa1eeaed1f9564eab6e5094500e5561f94235a15c96aa1cf0  README.md
c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680  added_tokens.json
3636d0f0bd6bef02654cdffdc447b79cb2cef8ab02cc75267345946291a489e4  chat_template.jinja
6f8a6a55027e3da5160105556cda5dd69f6423f1c32645f6730d32de7773d0c4  chat_template.json
6e992843f82cbaf02e8eae2f1c803f8a56f70951fa8a1f30fc1bf8d9ec2d7ec3  config.json
1e241830b48b397cb0900101421df5450baddc7adf01e5fc86b5615865f3bae4  generation_config.json
8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5  merges.txt
30ba24b1c93436450f2e202de402058ecea7417cf66785d4c73e52d1575e6d97  model.safetensors.index.json
93585062a80db5e8ca038efc7726a3e6411d9db948472d81d63c6303993be8c5  preprocessor_config.json
76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd  special_tokens_map.json
aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4  tokenizer.json
81ec7bb9530159b326c0bef1d0b6c33d392090524014ea3f0123a3c1eb9c2af5  tokenizer_config.json
59c5c9eb52182eb14c06ffb10ca9effd29adce5f238a95de23ca14a38dbd2cb1  video_preprocessor_config.json
ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910  vocab.json
4750d95a2162829e127a94e83ac350d498d02070aab216c4687da48804a06ffb  model.safetensors"

sha256() { shasum -a 256 "$1" | cut -d ' ' -f 1; }

matches() { [ -f "$1" ] && [ "$(sha256 "$1")" = "$2" ]; }

mkdir -p "$DEST"

while read -r expected file; do
  target="$DEST/$file"
  # Kept outside DEST so a partial file can never be copied into the app bundle.
  part="$REPO_ROOT/ModelAssets/.$file.part"

  if matches "$target" "$expected"; then
    echo "ok        $file"
    continue
  fi

  if ! matches "$part" "$expected"; then
    echo "download  $file"
    curl --fail --location --silent --show-error --retry 3 --continue-at - --output "$part" \
      "https://huggingface.co/$MODEL_ID/resolve/$REVISION/$file" || {
      status=$?
      # 22/33: the server refused the request or the resume range; start clean next time.
      case $status in 22 | 33) rm -f "$part" ;; esac
      echo "Error: download of $file failed (curl exit $status). Run this script again." >&2
      exit 1
    }
    actual="$(sha256 "$part")"
    if [ "$actual" != "$expected" ]; then
      rm -f "$part"
      echo "Error: SHA-256 mismatch for $file" >&2
      echo "  expected $expected" >&2
      echo "  actual   $actual" >&2
      exit 1
    fi
  fi
  mv -f "$part" "$target"
done <<< "$MANIFEST"

echo "Model ready: $DEST"
