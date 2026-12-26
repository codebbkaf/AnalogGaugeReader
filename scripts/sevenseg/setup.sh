#!/bin/bash
# Creates the git-ignored virtual environment scripts/sevenseg/.venv with the pinned packages.
# Usage: scripts/sevenseg/setup.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3.12 -m venv "$HERE/.venv"
"$HERE/.venv/bin/pip" install --quiet -r "$HERE/requirements.txt"
