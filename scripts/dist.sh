#!/bin/bash
# Builds the app other people can install: a release build with this
# machine's paths mapped out of the binaries, signed with a Developer ID
# under the hardened runtime, zipped, and notarized when the notary profile
# exists. Output: dist/Orchestrator-<version>.zip
#
# Notarization needs credentials stored once per machine:
#   xcrun notarytool store-credentials orchestrator-notary
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
cd "$(dirname "$0")/.."
ROOT=$(pwd)
PROFILE=${NOTARY_PROFILE:-orchestrator-notary}
ENTITLEMENTS=$ROOT/Resources/Orchestrator.entitlements

IDENTITY=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: /{print $2; exit}')
if [ -z "$IDENTITY" ]; then
    echo "dist: no 'Developer ID Application' certificate in the keychain." >&2
    exit 1
fi

# Build a copy in a neutral folder: SwiftPM writes the build folder's absolute
# path into the binaries (each resource bundle's fallback), and a path under a
# home folder carries the user's name. Tracked and untracked files, not ignored ones.
SRC=${DIST_BUILD_ROOT:-/Users/Shared/orchestrator-dist-build}
mkdir -p "$SRC"
# A file that left the repository since the last dist build goes from the copy
# too: rsync --files-from never deletes, and stale sources broke the 0.26.0
# build (Library/ProjectDocs/Issues, removed by the ribbon's tool windows).
# What git ignores there is build output (.build, Vendor/helpers,
# Vendor/libtailscale) and stays.
WANT=$(mktemp) HAVE=$(mktemp)
git ls-files -co --exclude-standard | LC_ALL=C sort > "$WANT"
(cd "$SRC" && find . -type f ! -path './.build/*' | sed 's|^\./||') | LC_ALL=C sort > "$HAVE"
LC_ALL=C comm -23 "$HAVE" "$WANT" | git check-ignore --stdin --non-matching -v \
    | awk -F '\t' '$1 == "::" { print $2 }' | while IFS= read -r stale; do rm -f -- "$SRC/$stale"; done
rm -f "$WANT" "$HAVE"
git ls-files -co --exclude-standard -z | rsync -a --from0 --files-from=- . "$SRC/"
cd "$SRC"
make app SWIFT_BUILD_FLAGS="-Xswiftc -file-prefix-map -Xswiftc $SRC=. -Xcc -ffile-prefix-map=$SRC=."

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
OUT=$ROOT/dist
APP=$OUT/Orchestrator.app
ZIP=$OUT/Orchestrator-$VERSION.zip
mkdir -p "$OUT"
if [ -e "$APP" ]; then mv "$APP" "$OUT/.old-$$" && rm -r "$OUT/.old-$$"; fi
cp -R .build/Orchestrator.app "$APP"

codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/MacOS/orc"
# (nested code first: the command-line helpers, and the wallpaper helper, an app inside the app)
for tool in ffmpeg ffprobe uv; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/Helpers/bin/$tool"
done
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/Helpers/FlowWallpaper.app"
codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "dist: notarized and stapled: $ZIP"
else
    echo "dist: signed but NOT notarized (no '$PROFILE' notary profile): $ZIP"
    echo "      macOS will refuse to open it on another Mac until it is notarized."
fi
