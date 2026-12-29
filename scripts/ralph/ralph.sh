#!/bin/bash
# Ralph Wiggum - Long-running AI agent loop
# Usage: ./ralph.sh [--tool amp|claude|codex] [max_iterations]

set -eo pipefail

# Parse arguments
# Default is `claude`: this project has no `amp` installed, and the old default failed
# INSIDE a `|| true`, so `./ralph.sh` looped its full count doing nothing at all and
# reported "Iteration N complete" each time.
TOOL="claude"
MAX_ITERATIONS=10

while [[ $# -gt 0 ]]; do
  case $1 in
    --tool)
      [[ $# -ge 2 ]] || { echo "Error: --tool needs a value."; exit 1; }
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
if [[ "$TOOL" != "amp" && "$TOOL" != "claude" && "$TOOL" != "codex" ]]; then
  echo "Error: Invalid tool '$TOOL'. Must be 'amp', 'claude' or 'codex'."
  exit 1
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/rate-limit.sh"

# Resolve the project root from this runner, regardless of the caller directory.
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

PRD_FILE="$REPO_ROOT/prd.json"
PROGRESS_FILE="$REPO_ROOT/progress.txt"
ARCHIVE_DIR="$REPO_ROOT/archive"
LAST_BRANCH_FILE="$SCRIPT_DIR/.last-branch"

# Fail loudly rather than looping N times over a missing binary or a missing PRD.
command -v "$TOOL" >/dev/null 2>&1 || { echo "Error: '$TOOL' is not on PATH."; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "Error: 'jq' is not on PATH."; exit 1; }
[ -f "$PRD_FILE" ] || { echo "Error: no PRD at $PRD_FILE"; exit 1; }
[ -f "$REPO_ROOT/CLAUDE.md" ] || { echo "Error: missing root CLAUDE.md; stopping before any model call."; exit 1; }

# Automatic approval review allows individual necessary commands to be assessed
# while retaining workspace-write. A rejection remains a blocker.
CODEX_APPROVAL_ARGS=(--approve-for-me)
if [[ "${RALPH_CODEX_APPROVAL:-auto}" == "never" ]]; then
  CODEX_APPROVAL_ARGS=(-a never)
elif [[ "${RALPH_CODEX_APPROVAL:-auto}" != "auto" ]]; then
  echo "Error: RALPH_CODEX_APPROVAL must be auto or never."
  exit 1
fi

RUN_LOG=$(mktemp "${TMPDIR:-/tmp}/ralph-output.XXXXXX")
CODEX_RESULT=""
trap 'rm -f "$RUN_LOG"; if [[ -n "$CODEX_RESULT" ]]; then rm -f "$CODEX_RESULT"; fi' EXIT
if [[ "$TOOL" == "codex" ]]; then
  CODEX_RESULT=$(mktemp "${TMPDIR:-/tmp}/ralph-codex.XXXXXX")
fi
trap 'exit 130' INT
trap 'exit 143' TERM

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

  PASSED_BEFORE=$(jq -c '[.userStories[] | select(.passes == true) | .id] | sort' "$PRD_FILE")
  while true; do
    # Each retry starts a fresh session and re-reads the on-disk progress.
    RUN_STATUS=0
    if [[ "$TOOL" == "amp" ]]; then
      amp --dangerously-allow-all < "$SCRIPT_DIR/iteration-prompt.md" 2>&1 | tee "$RUN_LOG" || RUN_STATUS=$?
    elif [[ "$TOOL" == "codex" ]]; then
      # Keep the final answer separate from tool output (which can quote the completion token).
      : > "$CODEX_RESULT"
      codex "${CODEX_APPROVAL_ARGS[@]}" exec --sandbox "${RALPH_CODEX_SANDBOX:-workspace-write}" \
        --color never --output-last-message "$CODEX_RESULT" \
        - < "$SCRIPT_DIR/iteration-prompt.md" 2>&1 | tee "$RUN_LOG" || RUN_STATUS=$?
    else
      # Claude Code: --dangerously-skip-permissions for autonomous operation, --print for output
      claude --dangerously-skip-permissions --print < "$SCRIPT_DIR/iteration-prompt.md" 2>&1 | tee "$RUN_LOG" || RUN_STATUS=$?
    fi
    OUTPUT=$(cat "$RUN_LOG")

    # Codex tool transcripts may discuss limits during successful work. Only retry failed runs.
    if { [[ "$TOOL" == "claude" ]] || { [[ "$TOOL" == "codex" ]] && (( RUN_STATUS != 0 )); }; } \
      && handle_rate_limit "$OUTPUT" "$TOOL"; then
      continue
    fi

    if (( RUN_STATUS != 0 )); then
      echo "Error: $TOOL exited with status $RUN_STATUS; stopping Ralph."
      exit "$RUN_STATUS"
    fi
    if [[ "$TOOL" == "codex" ]]; then
      OUTPUT=$(cat "$CODEX_RESULT")
    fi
    break
  done
  
  if [[ "$OUTPUT" == *"<promise>BLOCKED</promise>"* ]]; then
    echo "Ralph blocked; inspect progress.txt and resolve the cause before restarting."
    exit 2
  fi

  # Check for completion signal
  if [[ "$OUTPUT" == *"<promise>COMPLETE</promise>"* ]] && \
    jq -e '.userStories | type == "array" and length > 0 and all(.[]; .passes == true)' "$PRD_FILE" >/dev/null; then
    echo ""
    echo "Ralph completed all tasks!"
    echo "Completed at iteration $i of $MAX_ITERATIONS"
    exit 0
  fi
  
  PASSED_AFTER=$(jq -c '[.userStories[] | select(.passes == true) | .id] | sort' "$PRD_FILE")
  if [[ "$PASSED_AFTER" == "$PASSED_BEFORE" ]]; then
    echo "No story completed in this iteration; stopping to avoid repeated blocked runs."
    exit 2
  fi

  echo "Iteration $i complete. Continuing..."
  sleep 2
done

echo ""
echo "Ralph reached max iterations ($MAX_ITERATIONS) without completing all tasks."
echo "Check $PROGRESS_FILE for status."
exit 1
