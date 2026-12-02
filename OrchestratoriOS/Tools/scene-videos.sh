#!/usr/bin/env bash
# Records the Weather page in the Simulator for every season × time of day ×
# weather (the combinations that have their own painting), one short clip
# each, then builds an index.html to watch them side by side.
#
#   Tools/scene-videos.sh [OUT_DIR] [SECONDS]
#
# Needs a booted Simulator with a DEBUG build installed (`-WeatherScene`
# is DEBUG-only) and nix for ffmpeg. SIM overrides the device
# (default: the booted iPhone 17 Pro Max). ONLY=rain-autumn style filters
# on "<weather>-<season>-<phase>".
set -euo pipefail

OUT=${1:-"$PWD/scene-videos"}
SECS=${2:-6}
SIM=${SIM:-86CD2154-CE01-49D7-933D-AC18961D1571}
BUNDLE=com.valentineos.orchestratoriOS
LOCATION=44.43,26.10   # Bucharest: a place with 15-minute data
mkdir -p "$OUT/raw"

# weather name -> WMO code[,°C]
weathers() {
  local season=$1
  echo "clear 0,5"; echo "rain 63,8"; echo "storm 95,12"; echo "fog 45,4"
  if [[ $season == winter ]]; then echo "snow 73,-2"; echo "frozen 0,-6"; fi
}

xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 >/dev/null

for season in spring summer autumn winter; do
  for phase in dawn day dusk night; do
    while read -r -u 3 weather spec; do
      id="$weather-$season-$phase"
      [[ -n ${ONLY:-} && $id != *"$ONLY"* ]] && continue
      [[ -s "$OUT/$id.mp4" ]] && continue
      xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
      xcrun simctl launch "$SIM" "$BUNDLE" -WeatherOnly -WeatherLocation "$LOCATION" \
        -WeatherScene "$season,$phase,$spec" >/dev/null </dev/null
      sleep 5   # forecast loads, the scene settles
      xcrun simctl io "$SIM" recordVideo --codec h264 --force "$OUT/raw/$id.mp4" </dev/null >/dev/null 2>&1 &
      rec=$!
      sleep "$SECS"
      kill -INT "$rec"; wait "$rec" 2>/dev/null || true
      nix --extra-experimental-features "nix-command flakes" shell nixpkgs#ffmpeg -c ffmpeg -nostdin -loglevel error -y -i "$OUT/raw/$id.mp4" \
        -vf "scale=440:-2" -c:v libx264 -crf 28 -preset slow -pix_fmt yuv420p -an -movflags +faststart "$OUT/$id.mp4"
      rm -f "$OUT/raw/$id.mp4"; echo "$id"
    done 3< <(weathers "$season")
  done
done
xcrun simctl status_bar "$SIM" clear

# The index: one row per season and time of day, one column per weather.
{
  echo '<!doctype html><meta charset="utf-8"><title>Weather scenes</title>'
  echo '<style>body{background:#111;color:#eee;font:14px -apple-system,sans-serif;margin:16px}
  table{border-collapse:collapse}td,th{padding:6px;vertical-align:top;text-align:center}
  video{width:180px;border-radius:12px;display:block}th{font-weight:600}</style>'
  echo '<h1>Weather scenes</h1><table><tr><th></th>'
  for w in clear rain storm fog snow frozen; do echo "<th>$w</th>"; done
  echo '</tr>'
  for season in spring summer autumn winter; do
    for phase in dawn day dusk night; do
      echo "<tr><th>$season<br>$phase</th>"
      for w in clear rain storm fog snow frozen; do
        f="$w-$season-$phase.mp4"
        if [[ -s "$OUT/$f" ]]; then echo "<td><video src=\"$f\" autoplay loop muted playsinline></video></td>"; else echo '<td></td>'; fi
      done
      echo '</tr>'
    done
  done
  echo '</table>'
} > "$OUT/index.html"
echo "$OUT/index.html"
