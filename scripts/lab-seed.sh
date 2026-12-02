#!/usr/bin/env bash
# Copies the daily driver's project tree and setup into Orchestrator Lab's
# Application Support, so the Lab opens on your real projects. Read-only for
# the daily driver. The Lab's own state.json is backed up first, never deleted.
#
# Copied: state.json (sessions come back paused, without their Claude
# conversation ids, so a Lab agent starts a new conversation instead of
# attaching to the one live in the daily driver), Claude profiles, Grok agent
# profiles, PR review instructions, hooks (the Bash denylist), templates, PRDs.
# Not copied: reminders and phone alarms (they would fire twice), the vault,
# Security / PR databases, notes, knowledge base, logs, sockets.
set -euo pipefail

SUPPORT="$HOME/Library/Application Support"
SRC="$SUPPORT/Orchestrator"
DST="$SUPPORT/OrchestratorLab"
LAB_EXE="${LAB_EXE:-/Applications/OrchestratorLab.app/Contents/MacOS/OrchestratorLab}"

if pgrep -f "$LAB_EXE" >/dev/null; then
  echo "lab-seed: Orchestrator Lab is running. Quit it first (it would overwrite the copy on its next save)." >&2
  exit 1
fi
[ -f "$SRC/state.json" ] || { echo "lab-seed: no $SRC/state.json to copy." >&2; exit 1; }

mkdir -p "$DST"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
if [ -f "$DST/state.json" ]; then
  cp -p "$DST/state.json" "$DST/state.json.backup-$stamp-before-lab-seed.json"
  echo "lab-seed: backed up the Lab's state.json to state.json.backup-$stamp-before-lab-seed.json"
fi

/usr/bin/python3 - "$SRC/state.json" "$DST/state.json" <<'PY'
import json, sys

def strip(node):
    if isinstance(node, dict):
        node.pop("claudeSessionID", None)
        for value in node.values():
            strip(value)
    elif isinstance(node, list):
        for value in node:
            strip(value)

with open(sys.argv[1]) as f:
    state = json.load(f)
strip(state)
with open(sys.argv[2], "w") as f:
    json.dump(state, f, indent=2, sort_keys=True)
PY
[ -f "$SRC/claude-profiles.json" ] && cp -p "$SRC/claude-profiles.json" "$DST/claude-profiles.json"
for dir in grok-agents pr-review hooks templates prds; do
  if [ -d "$SRC/$dir" ]; then
    mkdir -p "$DST/$dir"
    rsync -a "$SRC/$dir/" "$DST/$dir/"
  fi
done
echo "lab-seed: copied the daily driver's projects into $DST"
