#!/bin/bash
# Publishes a release: the source of this commit to the public repository,
# and the notarized app as a GitHub release THERE (never on this, the
# private, repository).
#
#   make release NOTES=path/to/notes.md      publish
#   make release DRY_RUN=1                   export + scan only; nothing is built, pushed or released
#
# What it does, in order (the fast checks first):
#   1. Refuses unless: on main, nothing uncommitted, HEAD pushed to origin,
#      and the public repository has no release of this version yet.
#   2. Exports HEAD (git archive, so only tracked files) over a fresh clone
#      of the public repository. Files the public repository has that this
#      one ignores (fixtures named like ignored files) are kept.
#   3. Scans the export for this machine's personal data: the user name, the
#      home folder, the git email, the code-signing team ids, and every
#      pattern in .release-scan (one extended regex per line, git-ignored:
#      client names and the like). A hit on a line the public repository
#      does not have yet stops the release; lines already public are counted.
#   4. make dist, and refuses a build that is not notarized.
#   5. Commits the export as the GitHub no-reply identity, pushes it, and
#      creates the release with the zip.
#
# PUBLIC_REPO names the public repository (owner/name).
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin
cd "$(dirname "$0")/.."
ROOT=$(pwd)
PUBLIC=${PUBLIC_REPO:-ValiDraganescu/orchestrator-public}
DRY_RUN=${DRY_RUN:-}
NOTES=${NOTES:-}
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
TAG=v$VERSION
ZIP=$ROOT/dist/Orchestrator-$VERSION.zip

fail() { echo "release: $*" >&2; exit 1; }
command -v gh >/dev/null || fail "the gh command is not on the PATH."

# 1. The state this is run from.
[ "$(git rev-parse --abbrev-ref HEAD)" = main ] || fail "not on main."
[ -z "$(git status --porcelain)" ] || fail "uncommitted changes. Commit them first: the release is built from HEAD."
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "HEAD is not origin/main. Push first."
if gh release view "$TAG" --repo "$PUBLIC" >/dev/null 2>&1; then
    fail "$PUBLIC already has a release $TAG. Bump the version (Resources/Info.plist) first."
fi
if [ -z "$DRY_RUN" ]; then
    [ -n "$NOTES" ] || fail "NOTES=<file> is required: what is new in $VERSION, for the people who download it."
    [ -f "$NOTES" ] || fail "no notes file at $NOTES."
fi

# 2. The export.
WORK=$(mktemp -d /tmp/orchestrator-release.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
PUB=$WORK/public
gh repo clone "$PUBLIC" "$PUB" -- -q --depth 1
git -C "$PUB" ls-files | sort > "$WORK/public-files"
PUBLIC_HEAD=$(git -C "$PUB" rev-parse HEAD)
git ls-files | sort > "$WORK/private-files"
# In the public repository, not tracked here, and ignored by our rules.
comm -23 "$WORK/public-files" "$WORK/private-files" | git check-ignore --no-index --stdin > "$WORK/keep" || true
git -C "$PUB" rm -rqf .
git archive HEAD | tar -x -C "$PUB"
if [ -s "$WORK/keep" ]; then
    (cd "$PUB" && xargs git checkout -q HEAD -- < "$WORK/keep" && xargs git add -f -- < "$WORK/keep")
fi
# Forced: the folder holds only the export, and a tracked file whose name an
# ignore rule matches (a fixture called Package.resolved) must go too.
git -C "$PUB" add -A -f .

# 3. The scan.
{
    id -un
    echo "$HOME"
    git config user.email || true
    git config user.email | sed 's/@.*//' || true
    security find-identity -v -p codesigning | sed -n 's/.*(\([A-Z0-9]\{10\}\))".*/\1/p' | sort -u
    [ -f .release-scan ] && grep -v -E '^(#|$)' .release-scan
} | grep -v '^$' | sort -u > "$WORK/patterns"
# file:text, without the line number, so a line that only moved still matches.
git -C "$PUB" grep --cached -I -i -E -f "$WORK/patterns" -- . 2>/dev/null | sort -u > "$WORK/hits" || true
git -C "$PUB" grep -I -i -E -f "$WORK/patterns" "$PUBLIC_HEAD" -- . 2>/dev/null | sed "s/^$PUBLIC_HEAD://" | sort -u > "$WORK/known" || true
comm -23 "$WORK/hits" "$WORK/known" > "$WORK/new-hits"
if [ -s "$WORK/new-hits" ]; then
    echo "release: personal data in the export ($(wc -l < "$WORK/new-hits" | tr -d ' ') new lines). Nothing was pushed." >&2
    cut -c1-200 "$WORK/new-hits" | head -40 >&2
    exit 1
fi
echo "release: scan clean ($(wc -l < "$WORK/patterns" | tr -d ' ') patterns over $(git -C "$PUB" ls-files | wc -l | tr -d ' ') files; $(wc -l < "$WORK/known" | tr -d ' ') matching lines were already public)."
echo "release: changes to $PUBLIC:"
git -C "$PUB" diff --cached --stat | tail -15

if [ -n "$DRY_RUN" ]; then
    echo "release: dry run of $TAG. Nothing was built, pushed or released."
    exit 0
fi

# 4. The app.
make dist
[ -f "$ZIP" ] || fail "make dist left no $ZIP."
xcrun stapler validate "$ROOT/dist/Orchestrator.app" >/dev/null 2>&1 \
    || fail "the build is not notarized (no ticket stapled). Store the notary profile: xcrun notarytool store-credentials orchestrator-notary"

# 5. Push and release.
EMAIL=$(gh api user -q '(.id|tostring)+"+"+.login+"@users.noreply.github.com"')
NAME=$(gh api user -q .login)
if ! git -C "$PUB" diff --cached --quiet; then
    git -C "$PUB" -c user.name="$NAME" -c user.email="$EMAIL" commit -q -m "${MESSAGE:-Orchestrator $VERSION}"
    git -C "$PUB" push -q origin main
    echo "release: pushed $(git -C "$PUB" log -1 --format='%h %s') to $PUBLIC."
else
    echo "release: the public source is already at this commit."
fi
{
    cat "$NOTES"
    printf '\n**Install:** download `Orchestrator-%s.zip`, unzip it and drag `Orchestrator.app` to Applications. Apple silicon, macOS 26. Signed with a Developer ID and notarized by Apple.\n' "$VERSION"
} > "$WORK/notes.md"
gh release create "$TAG" "$ZIP" --repo "$PUBLIC" --target main --title "Orchestrator $VERSION" --notes-file "$WORK/notes.md"
