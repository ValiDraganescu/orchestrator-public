#!/bin/zsh
# Offline build for the Orchestrator IDEA plugin.
#
# No Gradle, no IntelliJ SDK download: compiles the one Java source against
# the jars inside the locally installed IntelliJ IDEA.app using IDEA's own
# bundled JBR javac, then packages the standard plugin-zip layout:
#
#   orchestrator-idea-plugin.zip
#     orchestrator-idea-plugin/lib/orchestrator-idea-plugin.jar
#
# Install via IDEA: Settings → Plugins → ⚙ → Install Plugin from Disk…
#
# Usage: ./build.sh [/path/to/IntelliJ IDEA.app]
set -euo pipefail
cd "$(dirname "$0")"

IDEA_APP="${1:-}"
if [[ -z "$IDEA_APP" ]]; then
  for candidate in \
    "$HOME/Applications/IntelliJ IDEA.app" \
    "/Applications/IntelliJ IDEA.app" \
    "$HOME/Applications/IntelliJ IDEA Ultimate.app" \
    "/Applications/IntelliJ IDEA Ultimate.app"; do
    [[ -d "$candidate" ]] && IDEA_APP="$candidate" && break
  done
fi
[[ -d "$IDEA_APP" ]] || { echo "IntelliJ IDEA.app not found — pass its path as \$1" >&2; exit 1; }

JAVAC="$IDEA_APP/Contents/jbr/Contents/Home/bin/javac"
[[ -x "$JAVAC" ]] || { echo "bundled JBR javac not found at $JAVAC" >&2; exit 1; }

# Classpath: every platform jar + the terminal plugin's jars (its content
# modules too — the reworked-terminal tab API is in intellij.terminal.frontend).
# this robust across IDEA's per-release jar reshuffling.
CP="$IDEA_APP/Contents/lib/*:$IDEA_APP/Contents/plugins/terminal/lib/*:$IDEA_APP/Contents/plugins/terminal/lib/modules/*"

OUT=build
DIST=dist
rm -rf "$OUT" "$DIST"
mkdir -p "$OUT/classes" "$DIST"

echo "compiling against: $IDEA_APP"
"$JAVAC" -classpath "$CP" -d "$OUT/classes" -encoding UTF-8 --release 21 \
  src/main/java/com/orchestrator/idea/*.java

# Assemble the plugin jar (a jar is a zip; the JBR ships no `jar` tool).
cp -R src/main/resources/META-INF "$OUT/classes/META-INF"
(cd "$OUT/classes" && zip -qr ../orchestrator-idea-plugin.jar .)

# Plugin distribution layout.
mkdir -p "$OUT/orchestrator-idea-plugin/lib"
cp "$OUT/orchestrator-idea-plugin.jar" "$OUT/orchestrator-idea-plugin/lib/"
(cd "$OUT" && zip -qr "../$DIST/orchestrator-idea-plugin.zip" orchestrator-idea-plugin)

echo "built: $DIST/orchestrator-idea-plugin.zip"
