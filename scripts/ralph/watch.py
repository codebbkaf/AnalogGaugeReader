#!/usr/bin/env python3
"""Follow what the Ralph loop is doing, live, in a second terminal.

`ralph.sh` runs `claude --dangerously-skip-permissions --print`, and `--print` emits NOTHING until
the iteration's FINAL message — so for the twenty or forty minutes a story takes, the loop's own
terminal shows one "Ralph Iteration N of M" banner and then nothing at all. It is not hung; it is
buffered.

Claude Code writes a JSONL transcript per session under
`~/.claude/projects/<cwd with / and _ turned into ->/<session id>.jsonl`, one line per turn, AS IT
GOES. This follows the newest one and prints a line per tool call. Every iteration is a fresh
`claude` process and therefore a fresh transcript, so it re-points itself whenever a newer file
appears and says so.

    python3 scripts/ralph/watch.py            # alongside ./scripts/ralph/ralph.sh
    python3 scripts/ralph/watch.py --all      # replay the current transcript from the top first
    python3 scripts/ralph/watch.py --text     # also print the assistant's prose, not just tools

Reads only. It never writes to the transcript, the repo or the loop.
"""

import argparse
import json
import os
import re
import sys
import time
from datetime import datetime

POLL_SECONDS = 0.5
DETAIL_WIDTH = 130

# What to show for a tool call: the field that says what it is about, in the order to try.
DETAIL_FIELDS = {
    "Bash": ("description", "command"),
    "Read": ("file_path",),
    "Write": ("file_path",),
    "Edit": ("file_path",),
    "NotebookEdit": ("notebook_path",),
    "Grep": ("pattern",),
    "Glob": ("pattern",),
    "Agent": ("description",),
    "Task": ("description",),
    "Skill": ("skill",),
    "Artifact": ("file_path",),
    "WebFetch": ("url",),
    "WebSearch": ("query",),
}


def session_dir(root: str) -> str:
    slug = re.sub(r"[/_]", "-", root)
    return os.path.join(os.path.expanduser("~/.claude/projects"), slug)


def newest_transcript(directory: str):
    try:
        names = [n for n in os.listdir(directory) if n.endswith(".jsonl")]
    except OSError:
        return None
    if not names:
        return None
    paths = [os.path.join(directory, n) for n in names]
    return max(paths, key=lambda p: os.path.getmtime(p))


def squash(value, width: int = DETAIL_WIDTH) -> str:
    text = " ".join(str(value).split())
    return text if len(text) <= width else text[: width - 1] + "…"


def stamp_of(record: dict) -> str:
    """The record's OWN instant, in local time — so a replay reads as history and not as now."""
    raw = record.get("timestamp")
    if raw:
        try:
            moment = datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
            return moment.astimezone().strftime("%H:%M:%S")
        except ValueError:
            pass
    return datetime.now().strftime("%H:%M:%S")


def tool_detail(name: str, payload) -> str:
    if not isinstance(payload, dict):
        return ""
    for field in DETAIL_FIELDS.get(name, ()):
        if payload.get(field):
            value = payload[field]
            if field == "file_path":
                value = os.path.relpath(str(value), start=os.getcwd())
            return squash(value)
    if name == "TodoWrite":
        todos = payload.get("todos") or []
        active = [t.get("content", "") for t in todos if t.get("status") == "in_progress"]
        return squash(active[0]) if active else f"{len(todos)} items"
    if not payload:
        return ""
    return squash(json.dumps(payload, ensure_ascii=False))


def render(record: dict, show_text: bool):
    """Return a list of lines for one transcript record, newest-last."""
    kind = record.get("type")
    stamp = stamp_of(record)
    lines = []

    if kind == "assistant":
        for block in record.get("message", {}).get("content") or []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_use":
                name = block.get("name", "?")
                detail = tool_detail(name, block.get("input"))
                lines.append(f"{stamp}  → {name:<12} {detail}")
            elif block.get("type") == "text" and show_text:
                body = squash(block.get("text", ""), 400)
                if body:
                    lines.append(f"{stamp}  » {body}")

    elif kind == "user":
        for block in record.get("message", {}).get("content") or []:
            if isinstance(block, dict) and block.get("type") == "tool_result" and block.get("is_error"):
                body = block.get("content")
                if isinstance(body, list):
                    body = " ".join(
                        b.get("text", "") for b in body if isinstance(b, dict)
                    )
                lines.append(f"{stamp}  ✗ error       {squash(body)}")

    return lines


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--all", action="store_true",
                        help="replay the transcript that is already open, from its first line")
    parser.add_argument("--text", action="store_true",
                        help="print the assistant's prose as well as its tool calls")
    parser.add_argument("--root", default=os.getcwd(),
                        help="repository root whose sessions to follow (default: cwd)")
    args = parser.parse_args()

    directory = session_dir(os.path.abspath(args.root))
    if not os.path.isdir(directory):
        print(f"No Claude Code sessions for {args.root}\n  looked in {directory}", file=sys.stderr)
        return 1

    print(f"Following {directory}\n  (newest transcript; re-points itself at each iteration)\n",
          flush=True)

    current = None
    offset = 0
    while True:
        newest = newest_transcript(directory)
        if newest is None:
            time.sleep(POLL_SECONDS)
            continue

        if newest != current:
            first = current is None
            current = newest
            # A transcript that appears while we are watching is a NEW iteration and is read whole.
            # The one already open when we start is read from its END, unless --all.
            offset = os.path.getsize(current) if (first and not args.all) else 0
            print(f"\n=== {datetime.now().strftime('%H:%M:%S')}  "
                  f"{'following' if first else 'new session'} {os.path.basename(current)}\n",
                  flush=True)

        try:
            size = os.path.getsize(current)
        except OSError:
            current = None
            continue

        if size > offset:
            with open(current, "r", encoding="utf-8", errors="replace") as handle:
                handle.seek(offset)
                chunk = handle.read()
            # Keep a trailing partial line for the next pass rather than failing to parse it.
            keep = 0
            if not chunk.endswith("\n"):
                cut = chunk.rfind("\n")
                keep = len(chunk) - (cut + 1)
                chunk = chunk[: cut + 1] if cut >= 0 else ""
            offset = size - keep

            for line in chunk.splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                for out in render(record, args.text):
                    print(out, flush=True)

        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print()
