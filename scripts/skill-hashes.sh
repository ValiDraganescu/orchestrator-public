#!/bin/bash
# Records the git blob hash of every version of every bundled default skill
# file in Resources/default-skills/shipped-hashes.txt. DefaultSkillsSync reads
# it: a project's copy whose hash is listed is an older shipped version nobody
# edited, so the app replaces it with the current one; any other content is
# the user's and stays. Run it after changing a bundled skill (`make lint`
# fails until you do). Append-only: hashes already in the file are kept.
set -eu
cd "$(dirname "$0")/.."
dir=Sources/OrchestratorCore/Resources/default-skills
out=$dir/shipped-hashes.txt
tmp=$(mktemp)
{
    cat "$out" 2>/dev/null || true
    git log --format= --raw --no-abbrev -- "$dir" | awk '{ print $3; print $4 }'
    find "$dir" -type f ! -name .DS_Store ! -name shipped-hashes.txt -print0 | xargs -0 git hash-object --no-filters
} | grep -E '^[0-9a-f]{40}$' | grep -v '^0*$' | sort -u > "$tmp"
{
    echo "# git blob hashes of every shipped version of the bundled default skills."
    echo "# Written by scripts/skill-hashes.sh; never edit or shorten by hand."
    cat "$tmp"
} > "$out"
rm -f "$tmp"
echo "skill-hashes: $(grep -c -E '^[0-9a-f]{40}$' "$out") hashes in $out"
