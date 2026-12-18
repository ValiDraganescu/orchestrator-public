# Layers, placement, transitions, effects: the reference

Everything here is drawn by the app's engine (`$ORCHESTRATOR_BIN video …`), the same drawing the Video tab plays, so the tab shows exactly what `tools/render` writes. `tools/look PROJECT T,T,…` shows the finished video at those seconds in about a second: look after every change. `orc video check projects/NAME/edit.json` lists what the engine understood and warns about what it didn't (an unknown key is ignored, not an error).

## The canvas

`size` is the canvas in pixels; `background` its colour where nothing is drawn (`#0B1220`, default black). Boxes on the canvas are `"frame": [x, y, width, height]` from the **top left**, in canvas pixels. Times of layers are seconds of the **finished video**. Colours: `#RGB`, `#RRGGBB`, `#RRGGBBAA` (last pair is opacity), or `white`, `black`, `red`, `blue`, `green`, `yellow`, `orange`, `gray`, `clear`.

Paths of recordings, pictures and sounds can be relative: they start in the video's folder (`projects/NAME/`). Everything a video uses is in its `media/` folder: `tools/add NAME FILE…` brings files in, and what you make (a music bed, a picture) goes there too.

## Placing anything: keys shared by clips and layers

| key | what |
|---|---|
| `frame` | `[x, y, w, h]` on the canvas. Default: the whole canvas. |
| `fit` | `fill` (cropped to the frame; layers' default), `fit` (all shows; main clips' default), `stretch` |
| `crop` | `[x, y, w, h]` of the **source** to use (source pixels, top left), e.g. the camera bubble of a screen recording |
| `opacity` | 0…1 |
| `radius` | rounded corners, canvas px; `"circle": true` rounds it fully |
| `border`, `borderColor` | a line inside the edge, px |
| `shadow` | a soft shadow under it, its size in px |
| `effects` | list, below |
| `enter`, `exit` | how it appears and goes: a name or `{"type": "fade", "dur": 0.4}` |
| `keys` | moves over time: `[{"t": 0, "frame": […]}, {"t": 1.2, "frame": […], "opacity": 1, "scale": 1.1, "rotate": 5, "volume": 0.2}]`; `t` counts from its start; values ease between keys and hold after the last |

`enter` / `exit`: `fade`, `pop`, `zoom`, `slide-left|right|up|down` (moving that way: `enter: slide-right` comes in from the left, `exit: slide-left` leaves to the left), `wipe-left|right|up|down`.

`effects`: `{"type": "blur", "amount": 12}`, `pixelate` (24), `mono`, `noir`, `sepia` (0.8), `vignette` (1), `brightness` (0.1), `contrast` (1.15), `saturation` (1.3), `sharpen` (0.6), `bloom` (0.6), `zoom` (a slow push in over its whole length: `"from": 1, "to": 1.08`), `chroma` (keys out a green screen: `"color": "#00CC33", "amount": 0.12`). The number in brackets is `amount`'s default.

`blend`: how it mixes with what is under it, instead of covering it: `screen` (only its light shows: light leaks, dust, sparks, smoke and film burns shot on black), `multiply` (only its dark shows: paper, grunge, shadows on white), `overlay`, `soft-light`, `hard-light`, `add`, `lighten`, `darken`, `difference`, `exclusion`, `color-dodge`, `color-burn`, `hue`, `saturation`, `color`, `luminosity`. With `opacity` it is gentler. An overlay clip from `tools/stock search video light leak` (or "film grain", "dust particles on black") over the whole canvas with `"blend": "screen"` is the usual way to give footage a look.

## Main clips

The keys above work on clips too (a clip's `keys` count from the clip's start). Plus:

- `transition`: how the clip comes in over the one before: `fade`, `dip` (through the background), `zoom`, `blur`, `slide-…`, `push-…` (pushes the old one out), `wipe-…`; a name or `{"type": "push-left", "dur": 0.5}` (default 0.5 s). Also, ported from gl-transitions: `cross-zoom` (a zoom blur through the cut), `dreamy` (a wavy dissolve), `warp`, `cross-warp`, `circle-open`, `clock-wipe`, `window-slices`, `ripple`, `swirl`, `pixelize`, `glitch`, `film-burn`, `overexposure` (through white), `glow`, `light-streaks`, `lens-flare`, `bokeh`, `defocus`, `whip-pan`, `speed-lines`, `doorway` (the old picture opens like doors), `cube` (a box turning a quarter in perspective). Give the loud ones (`cube`, `doorway`, `swirl`, `speed-lines`, `glitch`) 0.8–1.2 s and use them once; `cross-zoom`, `whip-pan`, `defocus` and `dreamy` suit a talk or a demo. Look at the middle of one with `tools/look` before keeping it. The two clips **overlap** by `dur`, so the video gets shorter by it, and their sounds cross-fade: put transitions where nobody is talking, or the words blur (`check` shows it as WORDS).
- `volume`: the clip's own sound, 1 as recorded.

## Layers

`"layers": [ … ]`, drawn over the main picture, the later over the earlier. Each has `kind`, `name` (shown on the timeline), `at`, `dur`, the placing keys, and its own keys:

`at` is when it starts: seconds (`12.5`), `{"clip": 5, "offset": 0.4}` (from the start of main clip 5, counted from 1), or `{"src": "a", "t": 35.1}` (that moment of a recording, wherever the edit puts it). The last two stay right when cuts before them change: prefer them for anything that belongs to a moment of the footage. In a scene's file all three count in that scene (seconds from its start, its clips, its moments). The whole video's layers can also start at a scene: `{"scene": "signup", "offset": 1.5}`, `{"scene": "signup", "clip": 2, "offset": 0.4}`. A `follow` layer in a scene lasts to the end of that scene's clips unless `dur`.

| kind | keys |
|---|---|
| `video` | `src` (a key of `sources`), `in`, `out`, `speed`, `volume` (silent by default). `"follow": true` instead of `src`: the main picture's recording at the same moment, through every cut, so the same footage can show twice with different crops (the host's camera bubble large, beside the screen). Lasts to the end unless `dur`. |
| `image` | `path` (PNG, JPEG, HEIC…). Fits its frame with `fit` (`fit` when there is no frame). |
| `text` | `text`, `sub` (a smaller line under it), `look`, `style`. Without a `frame` it sits where its look puts it; with one, it is placed inside it by `align`, centred vertically. |
| `color` | `color`: a plain box, for bands and panels behind other layers. |
| `audio` | `path` or `src`, `in`, `volume` (1), `fade` (`[in, out]` seconds, or one for both), `keys` with `volume` to duck it under speech. |

Text `look`s: `lower-third` (name and role, bottom left, dark box with a red bar), `title` (big, centred, shadow), `caption` (bottom centre, dark box), `tag` (small red label, upper case), `ticker` (a band across the bottom with the text moving through it; `scroll` px/s, default 160). `style` changes any of: `font` (a family, `"Avenir Next"`), `size` (px), `weight` (`regular`…`black`), `italic`, `color`, `background` (or `"clear"`), `padding` (`[h, v]`), `radius`, `align` (`left`, `center`, `right`), `shadow`, `uppercase`, `width` (wraps at), `subSize`, `subColor`, `accent` (the bar's colour).

## A news layout

The host's camera bubble from a screen recording, large in the middle at first, then moved aside as the screen slides in beside them, with the usual furniture over it:

```json
"background": "#0B1220",
"clips": [
  { "src": "a", "in": 1.7, "out": 2.8, "opacity": 0, "note": "only the host while they greet" },
  { "src": "a", "in": 3.76, "out": 9.33, "frame": [570, 120, 1300, 840], "radius": 18, "shadow": 40,
    "keys": [ { "t": 0, "opacity": 0, "frame": [1960, 120, 1300, 840] }, { "t": 2.9, "opacity": 0, "frame": [1960, 120, 1300, 840] },
              { "t": 4.1, "opacity": 1, "frame": [570, 120, 1300, 840] } ] },
  { "src": "a", "in": 9.72, "out": 11.65, "frame": [570, 120, 1300, 840], "radius": 18, "transition": { "type": "fade", "dur": 0.4 } }
],
"layers": [
  { "kind": "video", "follow": true, "name": "host", "crop": [66, 1676, 490, 490], "circle": true, "border": 6, "borderColor": "#E11D48",
    "keys": [ { "t": 0, "frame": [660, 150, 600, 600] }, { "t": 3, "frame": [660, 150, 600, 600] }, { "t": 4.2, "frame": [70, 300, 460, 460] } ] },
  { "kind": "text", "look": "title", "at": 0.2, "dur": 3, "text": "Booking a table, by asking", "sub": "A live demo",
    "frame": [0, 780, 1920, 170], "enter": "slide-up", "exit": "fade" },
  { "kind": "text", "look": "lower-third", "at": 4.6, "dur": 6, "text": "Your host", "sub": "What they do", "frame": [70, 790, 460, 110],
    "enter": "slide-right", "exit": "slide-left" },
  { "kind": "text", "look": "tag", "at": 0, "dur": 46, "text": "Live", "frame": [40, 40, 300, 44] },
  { "kind": "video", "src": "b", "in": 60, "out": 68, "at": 14, "frame": [1460, 690, 380, 246], "radius": 12, "border": 3,
    "effects": [ { "type": "mono" } ], "enter": "slide-left", "exit": "slide-right" },
  { "kind": "text", "look": "caption", "at": { "clip": 5, "offset": 0.4 }, "dur": 4, "text": "Install the plugin", "enter": "fade", "exit": "fade" },
  { "kind": "text", "look": "ticker", "at": 0, "dur": 46, "text": "HEADLINE   •   Second item   •   Third item" },
  { "kind": "audio", "path": "media/music.m4a", "at": 0, "dur": 45, "volume": 0.5, "fade": [1.5, 3],
    "keys": [ { "t": 3.5, "volume": 0.5 }, { "t": 5, "volume": 0.12 } ] }
]
```

## Rules of thumb

- A screen recording at 16:9 with UI text: keep it at least 1100 px wide on a 1920 canvas, or the text can't be read.
- Lower thirds and captions stay inside the bottom 15 %; a ticker takes the bottom 8 %; keep 40 px from the edges.
- Music under speech: 0.1–0.15; alone (intro, outro): 0.4–0.6; fade in 1–2 s, out 2–3 s.
- One transition style per video, maybe two. A transition on every cut is tiring: use them between parts, hard cuts inside a part.
- Anything that comes in should go: give layers an `exit` unless they last to the end.
- Text says what the picture can't: names, places, the point of a part. Not what is already on screen.
- Music, pictures and sounds must be the user's or free to use. Make simple ones yourself (`tools/sfx make` for effects, ffmpeg for a tone bed or a gradient); ask the user before anything that costs money.
