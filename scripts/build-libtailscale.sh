#!/bin/sh
# Builds Tailscale's embeddable C library (libtailscale, Go + cgo) for the Mac,
# the iPhone and the iPhone Simulator and packs both into Vendor/libtailscale/CTailscale.xcframework,
# the binary target the Mac app (SwiftPM `CTailscale`) and the iPhone app
# (project.yml) link. It lets the phone link reach the Mac away from home over
# the user's tailnet without the Tailscale app (Sources/OrchestratorTailnet/CLAUDE.md).
#
# The xcframework is git-ignored (about 100 MB of static archives); this script
# makes it again from the pinned commit. Needs Go (the toolchain go.mod names is
# fetched by `go` itself) and Xcode's iOS SDK. Re-running with the framework
# present does nothing unless FORCE=1.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/libtailscale"
XCF="$OUT/CTailscale.xcframework"
# libtailscale main on 2026-12-08. Bump it on purpose, then FORCE=1.
# ts_omit_logtail compiles out tsnet's log upload to log.tailscale.io: the
# node keeps its logs on this device (the log fd) and sends none to Tailscale.
TAGS="ts_omit_logtail"
# Bump when the slices change, so an older framework is rebuilt.
LAYOUT="macos,ios,ios-sim"
COMMIT="6e39932dde8ba75d13a79281cb0792d78e74e79f"
SRC="$ROOT/.build/libtailscale-src"
WORK="$ROOT/.build/libtailscale-work"
STAMP="$XCF/.commit"
WANT="$COMMIT $TAGS $LAYOUT"

if [ -z "${FORCE:-}" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ]; then
    exit 0
fi

# Go may sit outside the non-login PATH make runs with.
for dir in /usr/local/go/bin "$HOME/go/bin" "$HOME/.nix-profile/bin" /run/current-system/sw/bin /nix/var/nix/profiles/default/bin; do
    [ -x "$dir/go" ] && PATH="$PATH:$dir"
done
command -v go >/dev/null || { echo "build-libtailscale: Go is not installed (nix-shell -p go)"; exit 1; }

if [ ! -d "$SRC/.git" ]; then
    rm -rf "$SRC"
    git clone --quiet https://github.com/tailscale/libtailscale.git "$SRC"
fi
git -C "$SRC" fetch --quiet origin "$COMMIT" 2>/dev/null || git -C "$SRC" fetch --quiet origin
git -C "$SRC" checkout --quiet --detach "$COMMIT"

rm -rf "$WORK"
mkdir -p "$WORK/macos" "$WORK/ios" "$WORK/headers"
export CGO_ENABLED=1
cd "$SRC"

echo "build-libtailscale: macOS arm64"
MACOSX_DEPLOYMENT_TARGET=26.0 CGO_CFLAGS="-mmacos-version-min=26.0" CGO_LDFLAGS="-mmacos-version-min=26.0" \
    GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags -w -tags "$TAGS" -buildmode=c-archive -o "$WORK/macos/libtailscale.a"

echo "build-libtailscale: iOS arm64"
GOOS=ios GOARCH=arm64 CC="$SRC/swift/script/clangwrap-ios.sh" \
    go build -trimpath -ldflags -w -tags "ios,$TAGS" -buildmode=c-archive -o "$WORK/ios/libtailscale.a"

# The Simulator slice keeps Simulator builds linking (the Weather tab's
# `-WeatherOnly` previews); Away from home itself needs a real phone.
echo "build-libtailscale: iOS Simulator arm64"
mkdir -p "$WORK/ios-sim"
GOOS=ios GOARCH=arm64 CC="$SRC/swift/script/clangwrap-ios-sim-arm.sh" \
    go build -trimpath -ldflags -w -tags "ios,$TAGS" -buildmode=c-archive -o "$WORK/ios-sim/libtailscale.a"

cp "$SRC/tailscale.h" "$WORK/headers/tailscale.h"
cat > "$WORK/headers/module.modulemap" <<'EOF'
module CTailscale {
    header "tailscale.h"
    link "resolv"
    export *
}
EOF

rm -rf "$XCF"
xcodebuild -create-xcframework \
    -library "$WORK/macos/libtailscale.a" -headers "$WORK/headers" \
    -library "$WORK/ios/libtailscale.a" -headers "$WORK/headers" \
    -library "$WORK/ios-sim/libtailscale.a" -headers "$WORK/headers" \
    -output "$XCF" >/dev/null
echo "$WANT" > "$STAMP"
rm -rf "$WORK"
echo "build-libtailscale: $XCF"
