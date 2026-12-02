#!/bin/bash
# The gate before a merge, as one command (`make gate`): lint, build, the
# full test suite on parallel processes (scripts/test-fast.py). Prints the
# three success lines and the total time; exits non-zero at the first step
# that fails.
#
#   make gate                 # everything
#   make gate WORKERS=8       # fewer test processes at once
#
# The build is `swift build --build-tests`: the debug build of every target
# plus the test bundle, so the tests need no second build.
set -u
cd "$(dirname "$0")/.."
start=$(date +%s)
step() { printf '\n== %s\n' "$1"; }

step "1/3 make lint"
scripts/lint.sh || { echo "gate: FAILED at lint"; exit 1; }
echo "lint: ok"

step "2/3 swift build --build-tests"
log=$(mktemp -t orc-gate-build)
swift build --build-tests >"$log" 2>&1
status=$?
if [ $status -ne 0 ] || ! grep -q '^Build complete!' "$log"; then
    grep -E 'error|warning: unre' "$log" | head -60
    tail -5 "$log"
    rm -f "$log"
    echo "gate: FAILED at build"
    exit 1
fi
grep '^Build complete!' "$log" | tail -1
rm -f "$log"

step "3/3 tests (scripts/test-fast.py)"
scripts/test-fast.py ${WORKERS:+--workers "$WORKERS"} || { echo "gate: FAILED at tests after $(( $(date +%s) - start )) s"; exit 1; }

printf '\ngate: PASSED in %s s (load:%s)\n' "$(( $(date +%s) - start ))" "$(uptime | sed 's/.*load averages*://')"
