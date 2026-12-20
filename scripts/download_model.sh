#!/bin/bash
# Downloads the pinned MLX models into ModelAssets/. Safe to re-run: files that already
# match their SHA-256 are kept, and an interrupted download resumes.
# Usage: scripts/download_model.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

sha256() { shasum -a 256 "$1" | cut -d ' ' -f 1; }

matches() { [ -f "$1" ] && [ "$(sha256 "$1")" = "$2" ]; }

# Usage: fetch <model id> <revision> <manifest>. The manifest has a line "<sha256>  <file>" for
# each file at that revision. Update both together.
fetch() {
  local model_id="$1" revision="$2" manifest="$3"
  local name="${model_id#*/}"
  local dest="$REPO_ROOT/ModelAssets/$name"
  local expected file target part actual status
  mkdir -p "$dest"
  while read -r expected file; do
    target="$dest/$file"
    # Kept outside dest so a partial file can never be copied into the app bundle.
    part="$REPO_ROOT/ModelAssets/.$name.$file.part"

    if matches "$target" "$expected"; then
      echo "ok        $file"
      continue
    fi

    if ! matches "$part" "$expected"; then
      echo "download  $file"
      curl --fail --location --silent --show-error --retry 3 --continue-at - --output "$part" \
        "https://huggingface.co/$model_id/resolve/$revision/$file" || {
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
  done <<< "$manifest"

  echo "Model ready: $dest"
}

fetch mlx-community/Qwen3-VL-2B-Instruct-4bit 9c4f5209e57b31f4b9dfba735de3fb983739c9cc "\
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

fetch mlx-community/Qwen3.5-0.8B-4bit da28692b5f139cb0ec58a356b437486b7dac7462 "\
5614ff1cdf39fd970ade36d9499d99024c089e7add90931e018b8cd8de6dd265  README.md
273d8e0e683b885071fb17e08d71e5f2a5ddfb5309756181681de4f5a1822d80  chat_template.jinja
ba7770da23eae5ebd6827571f086e331956b33f4442a9e876fb4aa10969a6772  config.json
6e48f2fa5d6f033a6d77bf833abfa9698ca24d1715ecea4c67447bcfaee44650  model.safetensors.index.json
27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516  preprocessor_config.json
14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b  processor_config.json
87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4  tokenizer.json
e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182  tokenizer_config.json
7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13  video_preprocessor_config.json
ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003  vocab.json
f5a0d9dd3efa73510542a8023d610ff26be2b4b020d181cfc4bedaa1fcc5dd9e  model.safetensors"

fetch mlx-community/SmolVLM2-500M-Video-Instruct-mlx fa57db46815177fbdfd65cc85a2b3416a8332268 "\
12d6cb437b591abd3cdd9142a4f1c2a8627d2abb37691c483fcfdcad1a95930e  README.md
74135b8664b56088c0006f1c8e848d79a8eba003411f72ebf1dc2ee96227be3a  added_tokens.json
b585e3598909a5687f9f9d738d35223724dedef256b9b274e1cbfb32b13c74bf  chat_template.json
36159a671d8834df337219b588c03a1dde01e4b472f1e305746e837aaf75ec5d  config.json
0b54e8aa4e53d5383e2e4bc635a56b43f9647f7b13832d5d9ecd8f82dac4f510  merges.txt
87dd860d59f2e9818f09bc6a844c22d5aa65d2a226656d89749952b12df4db38  model.safetensors.index.json
149e315d9410368e5491455bb06e0f763426e9e56cca731c13b24404a29b6374  preprocessor_config.json
f3ad45028447b3562b4752be0d5916d6806c1ef589091a469608dcf0faa1737c  processor_config.json
2dfea2a426162316ff1567c82bc6d36d9690cd9f90455f075c77daca78b45c60  special_tokens_map.json
5ece781dc8d2b2f3e2f289ca0ae50b17cfc27dd27bfe7971bb8241e0b964331a  tokenizer.json
dd9ce2ab89a3dd881bd9378f1a79b943a064b9275a7e1706d5b7b47b68977913  tokenizer_config.json
82b84012e3add4d01d12ba14442026e49b8cbbaead1f79ecf3d919784f82dc79  vocab.json
a9839c8f79ecc93e54a00dc73cc0e68ba477debcd065d50c1c289fbb1075f981  model.safetensors"
