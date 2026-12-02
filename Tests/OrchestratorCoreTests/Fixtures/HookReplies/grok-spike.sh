#!/bin/sh
# Grok Build hook-reply experiments for the homework-check spike (questions 1, 2, 3, 5, 7).
# Grok agents are a paid service: run this only after the user approved it.
#
#   sh grok-spike.sh <empty scratch folder>      # all experiments
#   sh grok-spike.sh <empty scratch folder> G1   # one of G1 G2 G3a G3b G5 G7
#
# Each experiment is its own throwaway project with its own .claude/settings.local.json
# (Grok reads Claude's settings files). hook.py, beside this script, captures every payload
# to <folder>/<exp>/cap/NNN-<label>.json and prints the reply under test.
# Results: <folder>/<exp>/out.jsonl (grok's streaming JSON) and the cap/ files.
# GROK_MODEL picks the model (default: grok's own default).
set -eu
ROOT=$(cd "$1" && pwd)
ONLY=${2:-}
HOOK="$(cd "$(dirname "$0")" && pwd)/hook.py"
REPLIES="$(dirname "$HOOK")/replies"
MODEL_ARGS=""
[ -n "${GROK_MODEL:-}" ] && MODEL_ARGS="-m $GROK_MODEL"

setup() { # setup <exp> <hooks json, with @CAP@ for the capture folder>
  mkdir -p "$ROOT/$1/.claude"
  printf '{"hooks": %s}\n' "$(printf '%s' "$2" | sed "s#@CAP@#$ROOT/$1/cap#g; s#@HOOK@#$HOOK#g; s#@REPLIES@#$REPLIES#g")" \
    > "$ROOT/$1/.claude/settings.local.json"
}
run() { # run <exp> <prompt>
  [ -n "$ONLY" ] && [ "$ONLY" != "$1" ] && return 0
  echo "== $1"
  start=$(date +%s)
  (cd "$ROOT/$1" && grok --trust --always-approve $MODEL_ARGS --output-format streaming-json -p "$2" \
     > out.jsonl 2> err.txt < /dev/null) || echo "grok exited $?"
  echo "   took $(( $(date +%s) - start )) s; captures: $(ls "$ROOT/$1/cap" 2>/dev/null | tr '\n' ' ')"
}

# Q1: does {"decision":"block"} keep Grok working, does the model see the reason, is stopHookActive set next time?
setup G1 '{"Stop":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ stop block-once"}]}]}'
run G1 "Reply with the single word: hello."

# Q2: which keys does Stop carry, and is lastAssistantMessage clipped (guide: 32,768 characters)?
setup G2 '{"Stop":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ stop capture"}]}]}'
run G2 "Output the integers from 1 to 9000 separated by single spaces, on one line, nothing else. No tools."

# Q3: does UserPromptSubmit additionalContext (JSON) or plain stdout reach the model? Guide: both discarded.
setup G3a '{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ ups ctx-json"}]}]}'
run G3a "If any context given to you contains a codeword, quote that whole context line exactly; otherwise say NONE."
setup G3b '{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ ups ctx-plain"}]}]}'
run G3b "If any context given to you contains a codeword, quote that whole context line exactly; otherwise say NONE."

# Q5: a silent 5 s Stop hook (like orc agent-stop) beside one that blocks at once.
# Guide: handlers run in config order, one after the other; compare t_start / t_end in cap/.
setup G5 '{"Stop":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ slow sleep-silent 5"}]},{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ block block-once"}]}]}'
run G5 "Reply with the single word: hello."

# Q7: Stop additionalContext without a decision. Guide: "non-error feedback" that also keeps Grok working.
setup G7 '{"Stop":[{"hooks":[{"type":"command","command":"@HOOK@ @CAP@ stop raw-once @REPLIES@/ctx.json"}]}]}'
run G7 "Reply with the single word: hello."

echo
echo "Summary (label, start, end, stopHookActive, lastAssistantMessage length):"
for f in "$ROOT"/*/cap/*.json; do
  [ -e "$f" ] || continue
  jq -c '{f: input_filename | split("/") | .[-3:] | join("/"), label, t_start, t_end,
          active: (.payload.stopHookActive // .payload.stop_hook_active),
          lam_len: ((.payload.lastAssistantMessage // .payload.last_assistant_message // "") | length),
          keys: (.payload | keys)}' "$f"
done
