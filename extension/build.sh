#!/bin/bash
# Build Orchestrator extension for Chrome and Firefox
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DIST_DIR="$SCRIPT_DIR/dist"

VERSION="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SCRIPT_DIR/manifest.chrome.json" | head -1)"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Building Orchestrator extension v$VERSION ($BUILT_AT)..."

# Clean
rm -rf "$DIST_DIR"

# --- Chrome ---
echo "Building Chrome..."
CHROME_DIR="$DIST_DIR/chrome"
mkdir -p "$CHROME_DIR"

cp -r "$SCRIPT_DIR/src" "$CHROME_DIR/src"
cp -r "$SCRIPT_DIR/icons" "$CHROME_DIR/icons"
cp "$SCRIPT_DIR/manifest.chrome.json" "$CHROME_DIR/manifest.json"
"$SCRIPT_DIR/scripts/vanish-assets.sh" "$CHROME_DIR"
# Chrome injects a script file once per frame, whichever world asks first, so
# Photo Cam's page world gets the shared core under a second name.
cp "$CHROME_DIR/src/photocam/photo-cam-core.js" "$CHROME_DIR/src/photocam/photo-cam-core.page.js"
printf '{"version":"%s","builtAt":"%s"}\n' "$VERSION" "$BUILT_AT" > "$CHROME_DIR/build.json"

echo "Chrome build: $CHROME_DIR"

# --- Firefox ---
echo "Building Firefox..."
FIREFOX_DIR="$DIST_DIR/firefox"
mkdir -p "$FIREFOX_DIR"

cp -r "$SCRIPT_DIR/src" "$FIREFOX_DIR/src"
rm -rf "$FIREFOX_DIR/src/vanish" "$FIREFOX_DIR/src/photocam"  # Vanish Cam + Photo Cam are Chrome-only (insertable streams, MAIN world at document_start)
cp -r "$SCRIPT_DIR/icons" "$FIREFOX_DIR/icons"
cp "$SCRIPT_DIR/manifest.firefox.json" "$FIREFOX_DIR/manifest.json"
printf '{"version":"%s","builtAt":"%s"}\n' "$VERSION" "$BUILT_AT" > "$FIREFOX_DIR/build.json"

echo "Firefox build: $FIREFOX_DIR"
echo "Done!"
