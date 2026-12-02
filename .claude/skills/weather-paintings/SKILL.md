---
name: weather-paintings
description: Make or redo the iOS Weather tab's painted scenes with Grok — extend a painting to the 1:2 phone framing, make its rain / storm / fog / snow / frozen versions, add a new weather or a new landscape, swap a 1k picture for a 2k one, and install them in the shared paintings folder (iPhone and Mac apps) and the widget's asset catalog with Tools/paintings.py. Use for any change to the Weather backgrounds (scene-*.jpg), or when a painting looks wrong (falling rain painted in, lightning, wrong season, village hidden under the cards).
---

# Weather paintings

The Weather tab (iPhone and Mac) draws its background from bundled paintings, one Romanian river valley with a village:
- `scene-<season>-<phase>`: 16 clear-sky paintings (4 seasons × dawn/day/dusk/night), 1024×2048.
- `scene-<season>-<phase>-<weather>`: the same view redone for the weather by Grok:
  - `rain`, `storm` and `fog` for every season;
  - `snow` and `frozen` (hard frost, below 0 °C) for winter only.

`SceneContext.painting()` picks the weather's version first and falls back to the clear-sky one; `ScenePaintings` loads the file. The code side is in `Sources/OrchestratorWeather/CLAUDE.md` (the loader, the folder) and `OrchestratoriOS/OrchestratoriOS/Weather/CLAUDE.md` → Look.

Everything goes through **`OrchestratoriOS/Tools/paintings.py`**. Run it with `python3 -I` from `OrchestratoriOS/`; it needs Pillow. Grok is called by you, through the `grok_image` MCP tool. The script never calls it: it prints each call ready to make.

## Files

- `Art/paintings/originals/`: the 2:3 source paintings (1024×1536, committed). Extensions start from these.
- `Art/paintings/work/`: gitignored scratch.
  - `padded/`: an original with a grey strip below.
  - `grok/<job id>.jpg`: Grok's raw output.
  - `extended/`: composed 1:2 bases.
  - `rejected/`, plus previews and contact sheets.
  - Deleting it is safe: the paintings folder is the source of truth, and `plan` reads the installed bases.
- `Sources/OrchestratorWeather/Resources/Paintings/scene-*.jpg` (full size, the one copy the iPhone app and the Mac app both load; plain JPGs, no imagesets).
- `OrchestratorWeatherWidget/Assets.xcassets/scene-*.imageset` (widget, 1024 px tall copies). `build` writes both.

## The loop

1. **Plan:**
   ```
   python3 -I Tools/paintings.py plan [--kind extend|weather] [--only rain-autumn]
   ```
   - Prints one JSON line per picture still missing: `id`, `prompt`, `reference_images`, `aspect_ratio`, `output_dir`, `name`.
   - Pictures already installed at 1:2 are skipped. `--redo-installed` plans them anyway.
   - Weather jobs wait for their base extension to exist.
2. **Generate:** call `grok_image` with exactly those fields, about eight at a time in parallel. Each call takes 15 s and costs about $0.01.
3. **Look at every image Grok returns** before moving on.
   - If one breaks the rules below, run `python3 -I Tools/paintings.py redo <id>`. It moves the bad one to `rejected/`.
   - Then plan that id again and regenerate it.
4. **Build:**
   ```
   python3 -I Tools/paintings.py build
   ```
   - Composes the extensions and installs everything into the paintings folder and the widget's catalog.
   - Refuses a non-1:2 output or a numbered duplicate (`<id>-2.jpg`).
5. **Review:**
   - `python3 -I Tools/paintings.py sheet [--kind …] [--only …]` makes a phone-framed contact sheet.
   - `preview <id>` shows a before/after with the Hourly card drawn in.
   - For the sky, crop at full resolution: faint streaks only show there.
   - Then check in the Simulator with `-WeatherScene autumn,day,63` (rain). For frozen add the temperature: `winter,dawn,0,-6`. Codes: 63 rain, 95 storm, 45 fog, 73 snow.

## Rules (from the user)

- **Paint only the sky, clouds and air**: wet ground, snow cover, haze, storm light.
  - **Never paint falling rain, snow or hail.** The app's `PrecipitationLayer` animates those on top.
  - **Never paint lightning.** `LightningFlash` flashes over storms.
  - The prompts say so explicitly (`NOTHING_FALLING`). Grok still slips about one picture in ten, mostly diagonal streaks in rainy night skies: redo those.
- **Keep the season.** Under a dark storm or fog sky Grok drifts spring and summer to autumn colours. The prompts carry `SEASON_LOOK`; check the foliage anyway.
- **The resolution is in the file name.**
  - Weather versions are installed as `<asset>-1k.jpg`. The loader asks for `<asset>` and finds `<asset>.jpg`, `-2k.jpg` or `-1k.jpg`, so code never changes; installing a new resolution removes the old file.
  - The `grok_image` tool (Grok Build CLI) only makes 1k images: 704×1408 at 1:2. Asking for 2k in the prompt does nothing; the CLI hard-codes it.
  - A future 2k path needs the xAI API directly (`/v1/images/edits`, `"resolution": "2k"`) and an `XAI_API_KEY`.
  - `build` tags a picture 2k when it's ≥1800 px tall. To upgrade, drop the 2k file in `work/grok/<id>.jpg` and build.
- **Framing.**
  - The paintings are 1:2 so the village sits at mid-height, above the page's Hourly card.
  - The extension is Grok outpainting a grey strip under the original. `compose` keeps the original's pixels on top and blends the join over `FADE` rows.
  - The Lock Screen wallpaper uses `.classic` framing, the top 3:4, which is the old 2:3 view.

## Adding things

- **A new weather** (e.g. hail sky, heat haze):
  1. Add it to `WEATHERS` and to `weather_prompt` in the script.
  2. In `SceneContext`, add a `PaintedSky` case and its mapping in `paintedSky`.
  3. Set `carriesSky`: true when the painting carries its own sky, which turns off the grey overlay, clouds and fog layer.
- **A new landscape** (the user plans other places later): it needs its own originals and a way for `SceneContext` to choose the landscape. Today there is only the one valley.
- Always `plan` first and generate only what's missing: Grok calls cost money.
