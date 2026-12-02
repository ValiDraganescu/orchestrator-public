#!/bin/bash
# Vanish Cam's MediaPipe runtime + models, copied into a Chrome build.
#   scripts/vanish-assets.sh <dist/chrome>
# The runtime (vision_bundle.mjs + SIMD wasm) comes from the pinned
# @mediapipe/tasks-vision in package.json; the models from Google's
# mediapipe-models bucket, pinned by sha256 and cached in .cache/ so a build
# downloads them once. Nothing is fetched at run time: the extension ships
# everything it runs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$1/vendor/vanish"
CACHE="$SCRIPT_DIR/.cache/vanish-models"
PKG="$SCRIPT_DIR/node_modules/@mediapipe/tasks-vision"
BASE="https://storage.googleapis.com/mediapipe-models"

MODELS=(
  "hand_landmarker.task|hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task|fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1"
  "selfie_segmenter_landscape.tflite|image_segmenter/selfie_segmenter_landscape/float16/1/selfie_segmenter_landscape.tflite|490e9ea734313e0de10fa0cd9e3c6133e36ea4db2b7a49bde9ef019f72796b8e"
)

if [ ! -f "$PKG/vision_bundle.mjs" ]; then
  echo "Installing extension dependencies (@mediapipe/tasks-vision)..."
  (cd "$SCRIPT_DIR" && pnpm install --frozen-lockfile)
fi

mkdir -p "$CACHE" "$OUT/models"
for entry in "${MODELS[@]}"; do
  IFS='|' read -r name path sha <<< "$entry"
  file="$CACHE/$name"
  if [ ! -f "$file" ] || [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$sha" ]; then
    echo "Downloading $name..."
    curl -sSfL "$BASE/$path" -o "$file.part"
    got="$(shasum -a 256 "$file.part" | cut -d' ' -f1)"
    if [ "$got" != "$sha" ]; then
      rm -f "$file.part"
      echo "error: $name sha256 $got, expected $sha" >&2
      exit 1
    fi
    mv "$file.part" "$file"
  fi
  cp "$file" "$OUT/models/$name"
done

cp "$PKG/vision_bundle.mjs" "$PKG/wasm/vision_wasm_internal.js" "$PKG/wasm/vision_wasm_internal.wasm" "$OUT/"
echo "Vanish Cam assets: $OUT"
