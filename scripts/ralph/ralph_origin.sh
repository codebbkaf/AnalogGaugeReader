#!/bin/bash
# Ralph Wiggum - Long-running AI agent loop
# Usage: ./ralph.sh [--tool amp|claude] [max_iterations]

set -e

# Parse arguments
# Default is `claude`: this project has no `amp` installed, and the old default failed
# INSIDE a `|| true`, so `./ralph.sh` looped its full count doing nothing at all and
# reported "Iteration N complete" each time.
TOOL="claude"
MAX_ITERATIONS=10

while [[ $# -gt 0 ]]; do
  case $1 in
    --tool)
      TOOL="$2"
      shift 2
      ;;
    --tool=*)
      TOOL="${1#*=}"
      shift
      ;;
    *)
      # Assume it's max_iterations if it's a number
      if [[ "$1" =~ ^[0-9]+$ ]]; then
        MAX_ITERATIONS="$1"
      fi
      shift
      ;;
  esac
done

# Validate tool choice
if [[ "$TOOL" != "amp" && "$TOOL" != "claude" ]]; then
  echo "Error: Invalid tool '$TOOL'. Must be 'amp' or 'claude'."
  exit 1
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/rate-limit.sh"

# This project's loop lives at the REPO ROOT, not beside this script: `prd.json`,
# `progress.txt`, `archive/` (24 runs) and the real `CLAUDE.md` are all there, and the root
# CLAUDE.md is the loop's actual instruction file — the two generic templates in this
# directory describe a different project. Run from the root so Claude Code auto-loads it and
# every relative path in it resolves.
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

PRD_FILE="$REPO_ROOT/prd.json"
PROGRESS_FILE="$REPO_ROOT/progress.txt"
ARCHIVE_DIR="$REPO_ROOT/archive"
# ONE state file PER GIT BRANCH, and that is the whole of this loop's isolation from the other
# one. This repo runs two Ralph loops out of ONE working tree, on two branches (`develop-digi`
# and `develop-aethra`); a single `.last-branch` is written by whichever ran last, so the next
# run of the OTHER loop sees a branchName that differs from it, archives a run that is not
# finished under the wrong folder name, and RESETS `progress.txt` — which is the handover the
# next iteration reads. Keying the filename on the checked-out branch makes that impossible
# rather than merely unlikely. A missing file means "no previous run", which archives nothing,
# so a fresh branch is safe by default. `|| echo unknown` keeps a detached HEAD (the `git
# worktree` builds screenshots are taken against) from collapsing the name to nothing.
RALPH_GIT_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
LAST_BRANCH_FILE="$SCRIPT_DIR/.last-branch-$(echo "$RALPH_GIT_BRANCH" | tr '/' '-')"

# Fail loudly rather than looping N times over a missing binary or a missing PRD.
command -v "$TOOL" >/dev/null 2>&1 || { echo "Error: '$TOOL' is not on PATH."; exit 1; }
[ -f "$PRD_FILE" ] || { echo "Error: no PRD at $PRD_FILE"; exit 1; }

# Archive previous run if branch changed
if [ -f "$PRD_FILE" ] && [ -f "$LAST_BRANCH_FILE" ]; then
  CURRENT_BRANCH=$(jq -r '.branchName // empty' "$PRD_FILE" 2>/dev/null || echo "")
  LAST_BRANCH=$(cat "$LAST_BRANCH_FILE" 2>/dev/null || echo "")
  
  if [ -n "$CURRENT_BRANCH" ] && [ -n "$LAST_BRANCH" ] && [ "$CURRENT_BRANCH" != "$LAST_BRANCH" ]; then
    # Archive the previous run
    DATE=$(date +%Y-%m-%d)
    # Strip "ralph/" prefix from branch name for folder
    FOLDER_NAME=$(echo "$LAST_BRANCH" | sed 's|^ralph/||')
    ARCHIVE_FOLDER="$ARCHIVE_DIR/$DATE-$FOLDER_NAME"
    
    echo "Archiving previous run: $LAST_BRANCH"
    mkdir -p "$ARCHIVE_FOLDER"
    [ -f "$PRD_FILE" ] && cp "$PRD_FILE" "$ARCHIVE_FOLDER/"
    [ -f "$PROGRESS_FILE" ] && cp "$PROGRESS_FILE" "$ARCHIVE_FOLDER/"
    echo "   Archived to: $ARCHIVE_FOLDER"
    
    # Reset progress file for new run
    echo "# Ralph Progress Log" > "$PROGRESS_FILE"
    echo "Started: $(date)" >> "$PROGRESS_FILE"
    echo "---" >> "$PROGRESS_FILE"
  fi
fi

# Track current branch
if [ -f "$PRD_FILE" ]; then
  CURRENT_BRANCH=$(jq -r '.branchName // empty' "$PRD_FILE" 2>/dev/null || echo "")
  if [ -n "$CURRENT_BRANCH" ]; then
    echo "$CURRENT_BRANCH" > "$LAST_BRANCH_FILE"
  fi
fi

# Initialize progress file if it doesn't exist
if [ ! -f "$PROGRESS_FILE" ]; then
  echo "# Ralph Progress Log" > "$PROGRESS_FILE"
  echo "Started: $(date)" >> "$PROGRESS_FILE"
  echo "---" >> "$PROGRESS_FILE"
fi

echo "Starting Ralph - Tool: $TOOL - Max iterations: $MAX_ITERATIONS"

for i in $(seq 1 $MAX_ITERATIONS); do
  echo ""
  echo "==============================================================="
  echo "  Ralph Iteration $i of $MAX_ITERATIONS ($TOOL)"
  echo "==============================================================="

  while true; do
    # Run the selected tool with the ralph prompt
    # Both branches take the SAME short prompt, which defers to the repo-root CLAUDE.md that
    # is already loaded as project instructions. `prompt.md` and `CLAUDE.md` in this directory
    # are the upstream template's generic versions and describe a different project — piping
    # either one in competes with the real instructions rather than adding to them.
    if [[ "$TOOL" == "amp" ]]; then
      OUTPUT=$(amp --dangerously-allow-all < "$SCRIPT_DIR/iteration-prompt.md" 2>&1 | tee /dev/stderr) || true
    else
      # Claude Code: --dangerously-skip-permissions for autonomous operation, --print for output
      OUTPUT=$(claude --dangerously-skip-permissions --print < "$SCRIPT_DIR/iteration-prompt.md" 2>&1 | tee /dev/stderr) || true
    fi

    if [[ "$TOOL" == "claude" ]] && handle_rate_limit "$OUTPUT"; then
      continue
    fi

    break
  done
  
  # Check for completion signal
  if echo "$OUTPUT" | grep -q "<promise>COMPLETE</promise>"; then
    echo ""
    echo "Ralph completed all tasks!"
    echo "Completed at iteration $i of $MAX_ITERATIONS"
    exit 0
  fi
  
  echo "Iteration $i complete. Continuing..."
  sleep 2
done

echo ""
echo "Ralph reached max iterations ($MAX_ITERATIONS) without completing all tasks."
echo "Check $PROGRESS_FILE for status."
exit 1
