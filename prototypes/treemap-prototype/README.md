# Treemap prototype (THROWAWAY)

Answers wayfinder ticket **T5**: how should the Project treemap be drawn natively?

    make treemap-proto            # treemap of this repo
    make treemap-proto ROOT=~/git/foo   # any other checkout

**Verdict (2026-09-13): variant C won.** This directory keeps only C as the
reference artifact; the losing variants A (Canvas, full depth, fixed labels) and
B (CoreGraphics NSView, full depth, scaled labels) plus screenshots of all three
live on the throwaway branch `prototype/treemap-variants` (commit 7568bcf).

- **C — Two levels, big tiles, zoom to go deeper.** SwiftUI `Canvas`, squarified
  layout depth-limited to the zoom root's grandchildren, 8pt padding, 24pt title
  band, 6pt corner radius, name + line count on every tile (two lines when both
  fit, title only otherwise, nothing under 24×12pt).

Shared: hover tooltip (path, lines, bytes, files), click a folder to zoom (breadcrumb
on top, Esc to zoom out), click a file prints "open <path>" in the status line.
Area = raw newline count; binaries (NUL in first 8 KB) hidden; exclusions:
dot-folders, node_modules, dist, build, .build.
