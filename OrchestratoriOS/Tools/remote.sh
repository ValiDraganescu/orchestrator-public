#!/bin/zsh
# Drive the iPhone through Remote/RemoteControl.swift (running via
# `xcodebuild test-without-building -scheme OrchestratorRemote`).
#   Tools/remote.sh '{"op":"tap","x":100,"y":200}' [out-prefix]
# Prints the result: the screenshot path (JPEG, in points) or the text.
DEVICE=${REMOTE_DEVICE:-95CCCF44-4599-5260-9FFD-54291F844774}
RUNNER=com.valentineos.orchestratoriOS.remote.xctrunner
OUT=${2:-${TMPDIR:-/tmp}/remote}
n=$(date +%s%N | cut -c1-13)
tmp=$(mktemp -d)
print -r -- "$1" > $tmp/cmd-$n.json
xcrun devicectl device copy to --device $DEVICE --domain-type appDataContainer --domain-identifier $RUNNER \
  --source $tmp/cmd-$n.json --destination Documents/cmd-$n.json >/dev/null 2>&1 || { echo "copy failed"; exit 1; }
for i in {1..60}; do
  for ext in jpg txt; do
    if xcrun devicectl device copy from --device $DEVICE --domain-type appDataContainer --domain-identifier $RUNNER \
         --source Documents/res-$n.$ext --destination $OUT.$ext >/dev/null 2>&1; then
      [[ $ext == txt ]] && cat $OUT.txt || echo $OUT.jpg
      rm -rf $tmp; exit 0
    fi
  done
  sleep 0.3
done
echo "no answer"; rm -rf $tmp; exit 1
