#!/bin/bash
# Step timer for the Makefile's build/install recipes.
#
#   scripts/step-time.sh start <run>   begin a timed run (e.g. "install")
#   scripts/step-time.sh <label>       print the time since the previous mark
#                                      and since start, and append it to the log
#   scripts/step-time.sh end           print the total; the run's line goes to
#                                      the log too
#
# State lives in .build/step-time.state (start + last mark), so it survives
# the separate shell every recipe line runs in and the recursive $(MAKE).
# Every run is appended to .build/build-timings.log, one line per step,
# so slow steps can be compared across installs:
#   2026-10-16T17:40:02 install swift-build 14.2 14.2
set -euo pipefail
export PATH=/usr/bin:/bin
state=.build/step-time.state
log=.build/build-timings.log
mkdir -p .build
now=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')

if [ "${1:-}" = start ]; then
    printf '%s %s %s\n' "${2:-run}" "$now" "$now" > "$state"
    exit 0
fi
[ -f "$state" ] || printf 'run %s %s\n' "$now" "$now" > "$state"
read -r run start last < "$state"
label="${1:-step}"
step=$(perl -e "printf '%.1f', $now - $last")
total=$(perl -e "printf '%.1f', $now - $start")
if [ "$label" = end ]; then
    printf '::orc::timing %s total %ss\n' "$run" "$total"
    printf '%s %s total %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$run" "$total" "$total" >> "$log"
    rm -f "$state"
else
    printf '::orc::timing %-14s %6ss  (%ss so far)\n' "$label" "$step" "$total"
    printf '%s %s %s %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$run" "$label" "$step" "$total" >> "$log"
    printf '%s %s %s\n' "$run" "$start" "$now" > "$state"
fi
