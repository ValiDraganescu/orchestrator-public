#!/bin/bash
# The Video engine's transitions: gl-transitions (MIT), translated to Core Image Metal kernels.
#   scripts/build-video-kernels.sh
# Writes scripts/video-transitions/VideoKernels.metal (generated, checked in to read) and
# Sources/OrchestratorVideo/Resources/VideoKernels.metallib (checked in: building the app needs no Metal compiler).
# Run it after changing scripts/video-transitions/translate.py (which transitions, the fixes) or the pin below.
set -euo pipefail
cd "$(dirname "$0")/.."
PIN=fb93ad347452b5050dfac660ec5a60fe8b3977bf
SRC=.build/gl-transitions
if [ ! -d "$SRC/.git" ] || [ "$(git -C "$SRC" rev-parse HEAD)" != "$PIN" ]; then
  rm -rf "$SRC"; git init -q "$SRC"
  git -C "$SRC" fetch -q --depth 1 https://github.com/gl-transitions/gl-transitions.git "$PIN"
  git -C "$SRC" checkout -q FETCH_HEAD
fi
OUT=scripts/video-transitions
python3 -I "$OUT/translate.py" "$SRC" "$OUT/VideoKernels.metal"
mkdir -p Sources/OrchestratorVideo/Resources
# Stitchable kernels that use a sampler link against Core Image (its Sampler::sample lives there).
xcrun metal -O3 -mmacosx-version-min=26.0 -Wno-unused-variable -framework CoreImage "$OUT/VideoKernels.metal" \
  -o Sources/OrchestratorVideo/Resources/VideoKernels.metallib
cp "$OUT/transitions.txt" Sources/OrchestratorVideo/Resources/VideoTransitions.txt
echo "video kernels: $(wc -l < "$OUT/transitions.txt" | tr -d ' ') transitions"
