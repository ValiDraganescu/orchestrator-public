#!/bin/sh
# Builds the command-line helpers the app ships in Contents/Helpers/bin
# (docs/architecture/bundled-tooling.md → Helpers):
#
# - ffmpeg + ffprobe 9.1, static, LGPL (no x264, no other GPL part), with
#   dav1d (AV1 decoding) and LAME (MP3 encoding) built in; everything else is
#   FFmpeg's own code or macOS (VideoToolbox, AudioToolbox, zlib, iconv). Used
#   by watch_video, the Audio tab's YouTube downloads (through yt-dlp) and the
#   Video tab's workspace tools.
# - uv 0.14.0, Astral's release binary: runs the video tools (`uv run
#   --script`) and makes watch_video's venv; it fetches Python itself.
#
# ffmpeg has no TLS (FFmpeg 9 dropped SecureTransport; the alternatives are
# more libraries to build): every caller hands it local files. yt-dlp
# downloads with its own HTTP code and gives ffmpeg only the merge and the
# conversion; crv and the video tools read files on disk. Not in it either:
# the GPL filters (boxblur, …) and encoders (x264).
#
# Every download is pinned by its SHA-256. The result goes to
# Vendor/helpers/bin (git-ignored, about 90 MB); re-running does nothing
# while the stamp matches, unless FORCE=1. Build-time only: meson and ninja
# (for dav1d) and pkg-config come from nix; the binaries link nothing outside
# /usr/lib and /System (checked at the end).
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/helpers/bin"
SRC="$ROOT/.build/helpers-src"
WORK="$ROOT/.build/helpers-work"
PREFIX="$WORK/prefix"

FFMPEG=9.1;   FFMPEG_SHA=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
DAV1D=1.5.5;  DAV1D_SHA=ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e
LAME=3.100;   LAME_SHA=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
UV=0.14.0;    UV_SHA=9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1
UV_LICENSE_SHA=1cc45f0d9906624c92d834f7890c75f1f6fc6e5216743a8a26cb089dd0ca72b3
# The app needs macOS 26; the helpers say the same.
TARGET=26.0
WANT="ffmpeg-$FFMPEG dav1d-$DAV1D lame-$LAME uv-$UV macos-$TARGET"
STAMP="$OUT/.versions"

fetch() { # url file sha
    mkdir -p "$SRC"
    if [ ! -f "$SRC/$2" ] || [ "$(shasum -a 256 "$SRC/$2" | cut -d' ' -f1)" != "$3" ]; then
        echo "build-helpers: downloading $2"
        curl -fsSL -o "$SRC/$2.part" "$1"
        mv "$SRC/$2.part" "$SRC/$2"
    fi
    got="$(shasum -a 256 "$SRC/$2" | cut -d' ' -f1)"
    [ "$got" = "$3" ] || { echo "build-helpers: $2 has SHA-256 $got, expected $3"; exit 1; }
}

fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz" "ffmpeg-$FFMPEG.tar.xz" "$FFMPEG_SHA"
fetch "https://downloads.videolan.org/pub/videolan/dav1d/$DAV1D/dav1d-$DAV1D.tar.xz" "dav1d-$DAV1D.tar.xz" "$DAV1D_SHA"
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME/lame-$LAME.tar.gz" "lame-$LAME.tar.gz" "$LAME_SHA"
fetch "https://github.com/astral-sh/uv/releases/download/$UV/uv-aarch64-apple-darwin.tar.gz" "uv-$UV.tar.gz" "$UV_SHA"
fetch "https://raw.githubusercontent.com/astral-sh/uv/$UV/LICENSE-MIT" "uv-$UV-LICENSE-MIT" "$UV_LICENSE_SHA"

# The licences that travel with the binaries (LGPL and MIT ask for their text beside them), copied into
# Contents/Resources/Licenses by `make app`. Made even when the binaries are current.
LICENSES="$ROOT/Vendor/helpers/licenses"
if [ -n "${FORCE:-}" ] || [ ! -f "$LICENSES/.versions" ] || [ "$(cat "$LICENSES/.versions")" != "$WANT" ]; then
    rm -rf "$LICENSES"; mkdir -p "$LICENSES"
    tar -xOf "$SRC/ffmpeg-$FFMPEG.tar.xz" "ffmpeg-$FFMPEG/COPYING.LGPLv2.1" >"$LICENSES/ffmpeg-COPYING.LGPLv2.1"
    tar -xOf "$SRC/ffmpeg-$FFMPEG.tar.xz" "ffmpeg-$FFMPEG/LICENSE.md" >"$LICENSES/ffmpeg-LICENSE.md"
    tar -xOf "$SRC/dav1d-$DAV1D.tar.xz" "dav1d-$DAV1D/COPYING" >"$LICENSES/dav1d-COPYING"
    tar -xOf "$SRC/lame-$LAME.tar.gz" "lame-$LAME/COPYING" >"$LICENSES/lame-COPYING"
    cp "$SRC/uv-$UV-LICENSE-MIT" "$LICENSES/uv-LICENSE-MIT"
    cat >"$LICENSES/README.txt" <<EOF
Command-line helpers in Contents/Helpers/bin:

- ffmpeg and ffprobe $FFMPEG (https://ffmpeg.org), built as LGPL v2.1 or later (no GPL part), static, from the
  unmodified release source https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz with:
  - dav1d $DAV1D (https://code.videolan.org/videolan/dav1d), BSD 2-Clause
  - LAME $LAME (https://lame.sourceforge.io), LGPL v2 or later
  How they were configured: scripts/build-helpers.sh in Orchestrator's source.
- uv $UV (https://github.com/astral-sh/uv), Astral's release binary, MIT or Apache 2.0.

Each one's licence is in this folder.
EOF
    echo "$WANT" >"$LICENSES/.versions"
fi

if [ -z "${FORCE:-}" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ]; then
    exit 0
fi


NIX=""
for n in /nix/var/nix/profiles/default/bin/nix /run/current-system/sw/bin/nix "$HOME/.nix-profile/bin/nix"; do
    [ -x "$n" ] && { NIX="$n"; break; }
done
[ -n "$NIX" ] || { echo "build-helpers: nix is needed for meson, ninja and pkg-config while building"; exit 1; }
TOOLS="$("$NIX" --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths nixpkgs#meson nixpkgs#ninja nixpkgs#pkg-config | sed 's#$#/bin#' | tr '\n' ':')"

rm -rf "$WORK"
mkdir -p "$WORK" "$PREFIX"
# Nothing from nix's libraries or Homebrew may be found: a plain PATH plus
# the three build tools, and pkg-config that sees only our prefix.
export PATH="${TOOLS}/usr/bin:/bin:/usr/sbin:/sbin"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export MACOSX_DEPLOYMENT_TARGET="$TARGET"
export CC=/usr/bin/clang
JOBS="$(sysctl -n hw.ncpu)"

echo "build-helpers: dav1d $DAV1D"
tar -xf "$SRC/dav1d-$DAV1D.tar.xz" -C "$WORK"
(cd "$WORK/dav1d-$DAV1D" && meson setup build --prefix="$PREFIX" --libdir=lib --buildtype=release \
    --default-library=static -Denable_tools=false -Denable_tests=false >/dev/null && ninja -C build install >/dev/null)

echo "build-helpers: LAME $LAME"
tar -xzf "$SRC/lame-$LAME.tar.gz" -C "$WORK"
(cd "$WORK/lame-$LAME" && ./configure --prefix="$PREFIX" --enable-static --disable-shared \
    --disable-frontend --disable-dependency-tracking >/dev/null && make -j"$JOBS" install >/dev/null)

echo "build-helpers: FFmpeg $FFMPEG (a few minutes)"
tar -xf "$SRC/ffmpeg-$FFMPEG.tar.xz" -C "$WORK"
(cd "$WORK/ffmpeg-$FFMPEG" && ./configure --prefix="$PREFIX" \
    --cc=/usr/bin/clang --arch=arm64 --enable-static --disable-shared \
    --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-iconv \
    --enable-libdav1d --enable-libmp3lame \
    --pkg-config-flags=--static \
    --extra-cflags="-I$PREFIX/include -mmacosx-version-min=$TARGET" \
    --extra-ldflags="-L$PREFIX/lib -mmacosx-version-min=$TARGET" --extra-libs=-liconv \
    --disable-ffplay --disable-doc --disable-debug >"$WORK/ffmpeg-configure.log" \
    && make -j"$JOBS" >"$WORK/ffmpeg-make.log" 2>&1 && make install >/dev/null)

tar -xzf "$SRC/uv-$UV.tar.gz" -C "$WORK"

mkdir -p "$OUT"
rm -f "$OUT"/*
cp "$PREFIX/bin/ffmpeg" "$PREFIX/bin/ffprobe" "$OUT/"
cp "$WORK/uv-aarch64-apple-darwin/uv" "$OUT/"
strip -x "$OUT/ffmpeg" "$OUT/ffprobe"

# Nothing may link outside macOS: a path into nix or Homebrew would work here
# and fail on every other Mac.
for bin in "$OUT"/*; do
    if otool -L "$bin" | tail -n +2 | grep -vE '^\s+(/usr/lib/|/System/Library/)' | grep -q .; then
        echo "build-helpers: $bin links outside macOS:"; otool -L "$bin"; exit 1
    fi
done
"$OUT/ffmpeg" -hide_banner -decoders 2>/dev/null | grep -q libdav1d || { echo "build-helpers: ffmpeg has no dav1d"; exit 1; }
"$OUT/ffmpeg" -hide_banner -encoders 2>/dev/null | grep -q libmp3lame || { echo "build-helpers: ffmpeg has no LAME"; exit 1; }

echo "$WANT" >"$STAMP"
echo "build-helpers: $(du -sh "$OUT" | cut -f1) in $OUT ($WANT)"
