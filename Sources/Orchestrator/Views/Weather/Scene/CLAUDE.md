# Weather scene: the moving weather (Mac)

Rain, snow, drifting clouds and the storm flash over the shared Weather scene, in Core Animation (decisions D10 and D14 in the feature's `decisions.md`). The shared `WeatherSceneView` / `PaintedWeather` (`Sources/OrchestratorWeather/Scene/`) decide what moves: the cloud cover from the weather kind, no clouds over a painting that carries its sky, the colours for the light, thunder only when animated. They ask the `weatherSceneMotion` environment value for it. This folder is the Mac's value, `WeatherSceneMotion.mac`. The Weather tab's root sets it with `.environment(\.weatherSceneMotion, .mac)`. The iPhone's value is `.phone` (`TimelineView` layers), which the Mac can't use: a looping SwiftUI render on a tab that stays mounted costs main every frame (root `CLAUDE.md`, render-cycle safety).

- `MacSceneMotion.swift`
  - `.mac`: each closure returns a `WeatherMotionView` (`NSViewRepresentable`) around one layer. `updateNSView` passes the closure's input and `screenIsShown`. It runs when the scene changes, never per frame.
  - `WeatherMotionNSView`: hosts the layer. Hidden screen or no window: the layer's clock stops (`speed = 0`, `timeOffset`) and it is hidden. Shown again, it runs on from where it was. Reduce Motion holds it still but visible. `hitTest` is nil.
  - `WeatherMotionLayer`: the base class, with pause and resume and `layoutMotion()` on resize.
  - `LightningFlashLayer`: one white layer with a 27 s keyframe opacity loop, three uneven 9 s cycles of the iPhone's 0.5 / 0.1 / 0.35 / fade.
- `PrecipitationEmitterLayer`: `PrecipitationParticle` in `.line` `CAEmitterLayer`s.
  - Rain is one emitter. Snow is four, each with its own `seed`, swaying ±18 pt at its own phase (a cell can't sway).
  - Counts follow the iPhone's density: its count per 393 pt of width, and a birth rate from the pane height, so the number on screen holds at any size.
  - New emitters are prefilled by setting their `beginTime` one lifetime back.
- `CloudDriftLayer`: the shared `CloudBank` drawn once into an image.
  - Drawn with `ImageRenderer` on main, outside the layout pass, at most about 2 million pixels (it is blurred). About 10 ms, once per settled size.
  - Two tiles slide left one width per `width / speed` (3 pt/s scattered, 5 otherwise) by an additive `position.x` animation. `animated` false: no slide.
  - A resize stretches the tiles at once, re-times the drift at the same phase and draws the image again 0.3 s after the size settles. Nothing restarts.
  - Opacity is `PaintedWeather`'s.
- **Where it lands**: `WeatherSceneView` lays `PaintedWeather` and the painted-sky flash in the painting's own aspect-fill frame (`PaintingFrame`), so the clouds' rows stay in the painting's sky at any pane shape. On a wide pane that frame is taller than the pane, and the deck is drawn at that size. Rain and snow fall over the pane itself.
- **Tests**
  - `WeatherMotionVisibilityTests` (gate): each layer pauses and hides with the screen, and leaving the window stops it.
  - `WeatherMotionRenderCheck` (opt-in, `ORC_WEATHER_MOTION_SHOTS_OUT=<folder>`): the real `WeatherSceneView` with `.mac`, for every kind, at 900 and 1440 pt. It also measures the main thread: 0 body evaluations, 0 `updateNSView` calls, about 0.05 % of main while animating.
  - How the shots are taken: knowledge document `core-animation-weather`.
