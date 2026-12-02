#!/bin/sh
# Runs its arguments (`open -g /Applications/OrchestratorLab.app`) without the
# caller's CLAUDE* and ORCHESTRATOR_* variables.
#
# `open` hands the caller's environment to the app it starts. Run from an agent
# terminal, that is the agent's own CLAUDECODE, CLAUDE_CODE_SESSION_ID,
# CLAUDE_CODE_CHILD_SESSION, CLAUDE_CONFIG_DIR, ORCHESTRATOR_SOCKET…, and every
# Lab agent inherits them: Claude Code then says "Transcript saving is off —
# inherited CLAUDE_CODE_…" and writes no transcript (found 2026-11-18).
for name in $(env | grep -E -o '^(CLAUDE|ORCHESTRATOR_)[A-Za-z0-9_]*='); do
    unset "${name%=}"
done
exec "$@"
