#!/bin/bash
# Source lints that run before every build (`make lint`; `build`, `app`, `run`
# depend on it). Each rule is a crash we already shipped once. Plain grep: no
# tools to install, well under a second.
set -u
cd "$(dirname "$0")/.."
status=0

# Dictionary(uniqueKeysWithValues:) traps on a duplicate key and takes the
# whole app down (CVE Watch, 2026-10-22: one advisory filed for three
# versions of a package crashed every load of the Security tool window). Say which
# entry wins instead: Dictionary(pairs, uniquingKeysWith: { first, _ in first }).
hits=$(grep -rn --include='*.swift' 'uniqueKeysWithValues' Sources | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*//')
if [ -n "$hits" ]; then
    echo "lint: Dictionary(uniqueKeysWithValues:) crashes on a duplicate key; use Dictionary(_:uniquingKeysWith:)" >&2
    echo "$hits" >&2
    status=1
fi

# An NSCell subclass with stored properties must override copy(with:).
# NSCell.copy is NSCopyObject: it bit-copies Swift stored properties without
# retaining them, so AppKit's own copies (header drawing, tracking) release
# them twice on dealloc (Databases result grid, GridHeaderCell, 2026-11-10:
# SIGSEGV in __ivar_destroyer, twice in a row).
hits=$(grep -rlE --include='*.swift' 'class [A-Za-z0-9_]+ *: *NS[A-Za-z]*Cell\b' Sources | while read -r f; do
    awk -v file="$f" '
        /class [A-Za-z0-9_]+ *: *NS[A-Za-z]*Cell([^A-Za-z]|$)/ {
            match($0, /^[ \t]*/); ind = RLENGTH; inCell = 1; name = $0; stored = 0; copies = 0; next
        }
        inCell {
            match($0, /^[ \t]*/)
            if ($0 ~ /^[ \t]*}[ \t]*$/ && RLENGTH == ind) {
                if (stored && !copies) print file ": " name
                inCell = 0; next
            }
            if (RLENGTH == ind + 4 && $0 ~ /^[ \t]*((private|fileprivate|internal|public)(\(set\))? +)*(let|var) / && $0 !~ /static|class var|\{/) stored = 1
            if ($0 ~ /override func copy\(with/) copies = 1
        }
    ' "$f"
done)
if [ -n "$hits" ]; then
    echo "lint: NSCell subclass with stored properties needs override func copy(with:) (NSCopyObject double-releases them)" >&2
    echo "$hits" >&2
    status=1
fi

# Every popover is solidPopover (OrchestratorUI/SolidPopover.swift): the
# system's glass popover let the terminal or file tree behind show through
# and its rows' grey text stopped reading (2026-11-10).
hits=$(grep -rn --include='*.swift' '\.popover(' Sources | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*//' | grep -v 'Sources/OrchestratorUI/SolidPopover.swift')
if [ -n "$hits" ]; then
    echo "lint: use .solidPopover(...) instead of .popover(...) (opaque ground, not glass)" >&2
    echo "$hits" >&2
    status=1
fi

# A colour background names its shape: `.background(color, in: Rectangle())`.
# On macOS 26 a bare `.background(<colour or token>)` fills a rounded shape,
# so a header strip inside a content sheet got rounded bottom corners
# (file viewer header, 2026-11-11). Views and explicit shapes are fine.
hits=$(grep -rnE --include='*.swift' '\.background\((AppShellTokens\.[A-Za-z]+|Color[.(][^{]*|\.[a-z]+)\)[[:space:]]*$' Sources | grep -v ', in: ' | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*//')
if [ -n "$hits" ]; then
    echo "lint: give colour backgrounds a shape: .background(color, in: Rectangle()) (a bare one is rounded on macOS 26)" >&2
    echo "$hits" >&2
    status=1
fi

# No Swift source over 256KB (the largest real one is ~130KB). A runaway
# generated or mangled file (2026-11-11: a scripted edit inserted text
# between every character of a test, 6.7MB) otherwise compiles for tens of
# minutes instead of failing. Split big files (CLAUDE.md: about 1000 lines).
hits=$(find Sources Tests -name '*.swift' -size +256k 2>/dev/null)
if [ -n "$hits" ]; then
    echo "lint: Swift file over 256KB; split it, or it's a mangled/generated file" >&2
    echo "$hits" >&2
    status=1
fi

# Every bundled default skill file is listed in shipped-hashes.txt. A project's
# copy is only updated when its content is a listed (shipped, unedited)
# version, so a version that was never recorded stays stale in every project
# forever (shopfront kept an old orc-supervisor, 2026-11-12).
# The same for the video workspace's tools, skill and notes.
for skills in Sources/OrchestratorCore/Resources/default-skills Sources/OrchestratorCore/Resources/video-workspace; do
    hits=$(find "$skills" -type f ! -name .DS_Store ! -name shipped-hashes.txt -print0 | xargs -0 git hash-object --no-filters 2>/dev/null | grep -v -x -F -f "$skills/shipped-hashes.txt")
    if [ -n "$hits" ]; then
        echo "lint: a bundled file in $skills changed; run scripts/skill-hashes.sh and commit shipped-hashes.txt" >&2
        status=1
    fi
done

# Every New Scratch File language opens from Finder's Open With
# (Resources/Info.plist): a system type listed in the plist's "System types
# cover:" line, or our own imported type com.orchestrator.text.<ext>.
system_exts=" $(grep -o 'System types cover:.*' Resources/Info.plist | sed 's/System types cover://') "
missing=""
for ext in $(grep -oE '\.init\(name: "[^"]+", ext: "[^"]+"\)' Sources/OrchestratorCore/Scratches/Scratches.swift | sed -E 's/.*ext: "([^"]+)".*/\1/'); do
    case "$system_exts" in *" $ext "*) continue ;; esac
    grep -q "<string>com.orchestrator.text.$ext</string>" Resources/Info.plist || missing="$missing $ext"
done
if [ -n "$missing" ]; then
    echo "lint: scratch languages Orchestrator can't be picked for in Open With; add them to Resources/Info.plist:$missing" >&2
    status=1
fi

# FileHandle.write(_:) / seekToEndOfFile() / readDataToEndOfFile() raise an
# Objective-C exception on an I/O error, which Swift can't catch: a full disk
# aborted the app from LoggedProcess (CVE Watch's dependency scan, 2026-11-27).
# Use the throwing write(contentsOf:) / seekToEnd() / readToEnd().
hits=$(grep -rnE --include='*.swift' '([hH]andle|standard(Output|Error)|fileHandleForWriting)\??\.(write\([^c]|seekToEndOfFile\(\))' Sources | grep -v -E '^[^:]+:[0-9]+:[[:space:]]*//')
if [ -n "$hits" ]; then
    echo "lint: FileHandle.write(_:) / seekToEndOfFile() abort on a full disk; use try write(contentsOf:) / seekToEnd()" >&2
    echo "$hits" >&2
    status=1
fi

exit $status
