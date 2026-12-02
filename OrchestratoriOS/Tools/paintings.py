#!/usr/bin/env python3
"""The Weather tab's painted scenes: extend the base paintings to 1:2 and
make their weather versions with Grok, then install them in the shared
paintings folder (Sources/OrchestratorWeather/Resources/Paintings, read by
the iPhone app and the Mac app) and the widget's asset catalog.

Grok itself is called by the agent through the `grok_image` MCP tool
(Orchestrator's Grok Imagine bridge); this script does everything else and
prints the exact calls to make. Workflow and rules: the `weather-paintings`
skill (.claude/skills/weather-paintings/SKILL.md).

    python3 -I Tools/paintings.py plan [--kind extend|weather] [--only TEXT]
    python3 -I Tools/paintings.py build
    python3 -I Tools/paintings.py redo JOB_ID
    python3 -I Tools/paintings.py preview JOB_ID      # phone-screen before/after
    python3 -I Tools/paintings.py sheet [--kind ...]  # contact sheet to review

Needs Pillow (python3 -c "import PIL").
"""
import argparse
import json
import shutil
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent          # OrchestratoriOS/
ART = ROOT / "Art" / "paintings"
ORIGINALS = ART / "originals"                          # the 2:3 paintings (1024x1536), committed
WORK = ART / "work"                                    # gitignored
PADDED = WORK / "padded"                               # originals with an empty grey strip below
GROK = WORK / "grok"                                   # Grok's raw output, one file per job id
REJECTED = WORK / "rejected"
EXTENDED = WORK / "extended"                           # composed 1:2 bases (also what weather jobs edit)
# The one copy both apps load (ScenePaintings): plain JPGs, `<asset>.jpg` or `<asset>-1k.jpg` / `-2k.jpg`.
PAINTINGS = ROOT.parent / "Sources" / "OrchestratorWeather" / "Resources" / "Paintings"
WIDGET_ASSETS = ROOT / "OrchestratorWeatherWidget" / "Assets.xcassets"

SEASONS = ["spring", "summer", "autumn", "winter"]
PHASES = ["dawn", "day", "dusk", "night"]
# Weather versions: rain, storm and fog for every season, snow and frozen for winter.
WEATHERS = {"rain": SEASONS, "storm": SEASONS, "fog": SEASONS, "snow": ["winter"], "frozen": ["winter"]}

WIDTH = 1024            # base width; the extended base is WIDTH x 2*WIDTH
FADE = 140              # rows over which the original fades into Grok's extension
WIDGET_HEIGHT = 1024    # the widget's copies (memory-limited extension; wide widgets crop the middle band)
GREY = (128, 128, 128)

# --- prompts ---------------------------------------------------------------

KEEP = ("Keep the exact same composition, valley, river, village, church, houses, hills, trees, "
        "footpath, framing and painterly style.")
NOTHING_FALLING = ("IMPORTANT: do NOT paint anything falling: no rain, no snow, no hail, no streaks or diagonal lines, "
                   "no drops, no flakes, no specks or dots in the air (the app animates those on top). "
                   "No lightning anywhere: no bolts, no flashes. No people, no text.")

EXTEND_LIGHT = {"dawn": "dawn", "day": "daylight", "dusk": "dusk", "night": "night"}

WEATHER_LIGHT = {
    "dawn": "Keep the dawn: a dim, cold early-morning light, with a faint warm glow low on the horizon under the clouds.",
    "day": "Daytime light: diffuse and flat, no sun and no shadows.",
    "dusk": "Keep the dusk: fading evening light, a dull warm glow low on the horizon under the clouds.",
    "night": "Keep it night: dark, the clouds only faintly visible, no moon and no stars, the village windows glowing warm.",
}

SEASON_LOOK = {
    "spring": "fresh green grass, young leaves and white and pink blossom",
    "summer": "lush green grass and full green trees",
    "autumn": "golden grass and red, orange and yellow foliage",
}

RAIN_GROUND = {
    "spring": "fresh green fields and blossoming trees glistening wet",
    "summer": "lush green fields and trees glistening wet",
    "autumn": "the autumn foliage darkened by the wet",
    "winter": "the snow cover grey, wet and slushy, with patches of melting snow and dark wet earth showing through",
}


def extend_prompt(season, phase):
    return ("Outpaint this image. The flat grey rectangle filling the bottom quarter is empty canvas: "
            "replace it by continuing the painting downward, as if the camera's view extended lower: "
            f"more of the near foreground hillside below the village (the same {season} meadow, grass, "
            "a few shrubs and the edge of a footpath), receding naturally towards the viewer, in exactly "
            f"the same painterly style, colours and {EXTEND_LIGHT[phase]} light as the rest of the picture. "
            "Leave everything above the grey area exactly as it is. The join must be invisible. "
            "No grey left anywhere, no frame, no border, no people, no text.")


def weather_prompt(season, phase, weather):
    if weather == "rain":
        change = (f"Change only the sky and atmosphere to a rainy {season} {phase}: low, heavy, layered "
                  "grey rain clouds cover the whole sky; the distant hills fade into soft grey mist; the "
                  "ground, paths and roofs look wet and dark, with small puddles reflecting the sky; "
                  f"{RAIN_GROUND[season]}; colours muted and damp.")
    elif weather == "storm":
        what = "a winter storm" if season == "winter" else f"{'an' if season == 'autumn' else 'a'} {season} thunderstorm"
        lit = ("the land barely lit, only the village windows glowing" if phase == "night"
               else "the land lit by a dim greenish-grey storm light")
        change = (f"Change only the sky and atmosphere to the moments before {what}: a towering, dark "
                  "blue-black storm front with a dramatic low shelf cloud fills most of the sky; a thin band "
                  f"of pale, eerie light remains low near the horizon; {lit}; strong wind bending the trees and the grass; the river dark and choppy.")
    elif weather == "snow":
        night = phase == "night"
        # Grok paints snow scenes bright unless the darkness is spelled out (it ignored "dark" once).
        sky = ("a very dark, deep navy-black, low snow-cloud sky with no moon and no stars" if night
               else "a soft, heavy, uniform pale grey-white snow-cloud sky")
        haze = "dark blue-grey night haze" if night else "cold white haze"
        hush = ("deep night: the whole picture as dark as the original night painting, the snow only dimly "
                "blue in the darkness, the only light the warm glow of the village windows on the snow"
                if night else "quiet, hushed, cold blue-grey light")
        change = (f"Change only the sky and atmosphere to a snowy winter {phase}: {sky}; the distant hills "
                  f"softened by {haze}; fresh thick snow piled on roofs, fences, branches and the "
                  f"riverbanks; the river dark and still between snowy banks; {hush}.")
    elif weather == "fog":
        glow = ("; the fog glowing faintly around the village windows" if phase == "night" else "")
        fogsky = "a dark, featureless night fog" if phase == "night" else "a pale, featureless fog-grey"
        change = (f"Change only the atmosphere to a foggy {season} {phase}: thick, soft, low fog fills the valley "
                  "and lies along the river; the far hills and ridges vanish into it; the village roofs and church "
                  f"tower emerge softly from the mist, half veiled; the near meadow stays clear and {'snowy' if season == 'winter' else 'dewy'}; the sky "
                  f"{fogsky}; muted, diffuse light{glow}.")
    elif weather == "frozen":
        return (f"Edit this painting. {KEEP} Keep the sky and the light exactly as in the original. Change "
                "only the land to a hard frost, well below freezing: every branch, twig, grass blade and fence "
                "rimed in thick white hoarfrost and crystallised; the river frozen over with grey-white ice; "
                "icicles hanging from the roofs; crisp, cold, still air. " + NOTHING_FALLING)
    else:
        raise ValueError(weather)
    light = WEATHER_LIGHT[phase] if weather != "snow" or phase != "day" else ""
    # Grok drifts spring and summer towards autumn colours under a dark sky unless told.
    keep_season = (f"Keep it {season}: the same {SEASON_LOOK[season]} as the original, unchanged."
                   if season != "winter" else "")
    return f"Edit this painting. {KEEP} {change} {light} {keep_season} {NOTHING_FALLING}".replace("  ", " ")


# --- jobs ------------------------------------------------------------------

def jobs():
    """Every picture the set needs, in order: the 16 extensions, then the weather versions."""
    out = []
    for s in SEASONS:
        for p in PHASES:
            out.append({"id": f"extend-{s}-{p}", "kind": "extend", "season": s, "phase": p,
                        "asset": f"scene-{s}-{p}", "prompt": extend_prompt(s, p)})
    for w, seasons in WEATHERS.items():
        for s in seasons:
            for p in PHASES:
                out.append({"id": f"{w}-{s}-{p}", "kind": "weather", "season": s, "phase": p, "weather": w,
                            "asset": f"scene-{s}-{p}-{w}", "prompt": weather_prompt(s, p, w)})
    return out


def raw(job):
    return GROK / f"{job['id']}.jpg"


def base(season, phase):
    """The 1:2 clear-sky painting: freshly composed in work/, else the installed one
    (the paintings folder is the source of truth; work/ is scratch and may be gone)."""
    fresh = EXTENDED / f"scene-{season}-{phase}.jpg"
    if fresh.exists():
        return fresh
    return PAINTINGS / f"scene-{season}-{phase}.jpg"


def shipped(asset):
    """The asset's files in the paintings folder (any resolution)."""
    return [f for f in (PAINTINGS / f"{asset}{tag}.jpg" for tag in ("", "-1k", "-2k")) if f.exists()]


def installed(job):
    """The job's picture as the apps ship it, if it's in the paintings folder."""
    return next(iter(shipped(job["asset"])), None)


def reference(job):
    """The image Grok edits: the padded original, or the 1:2 base."""
    if job["kind"] == "extend":
        return PADDED / f"scene-{job['season']}-{job['phase']}.jpg"
    return base(job["season"], job["phase"])


def pad(season, phase):
    src = ORIGINALS / f"scene-{season}-{phase}.jpg"
    dst = PADDED / src.name
    if dst.exists():
        return dst
    im = Image.open(src).convert("RGB")
    canvas = Image.new("RGB", (im.width, im.width * 2), GREY)
    canvas.paste(im, (0, 0))
    PADDED.mkdir(parents=True, exist_ok=True)
    canvas.save(dst, quality=92)
    return dst


def compose(season, phase):
    """Original at full resolution on top, Grok's extension below, blended over FADE rows."""
    o = Image.open(ORIGINALS / f"scene-{season}-{phase}.jpg").convert("RGB")
    w, h = o.size
    g = Image.open(GROK / f"extend-{season}-{phase}.jpg").convert("RGB").resize((w, w * 2), Image.LANCZOS)
    out = g.copy()
    out.paste(o, (0, 0))
    mask = Image.new("L", (w, FADE))
    for y in range(FADE):
        mask.paste(int(255 * (1 - y / (FADE - 1))), (0, y, w, y + 1))
    top = h - FADE
    out.paste(Image.composite(o.crop((0, top, w, h)), g.crop((0, top, w, h)), mask), (0, top))
    EXTENDED.mkdir(parents=True, exist_ok=True)
    dst = EXTENDED / f"scene-{season}-{phase}.jpg"
    out.save(dst, quality=92)
    return dst


def install(asset, image, filename):
    """Write the picture into the paintings folder (replacing any other resolution
    of it) and a WIDGET_HEIGHT copy as an imageset in the widget's catalog."""
    for old in shipped(asset):
        old.unlink()
    PAINTINGS.mkdir(parents=True, exist_ok=True)
    image.save(PAINTINGS / filename, quality=88, optimize=True, progressive=False)
    folder = WIDGET_ASSETS / f"{asset}.imageset"
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    im = image.resize((round(image.width * WIDGET_HEIGHT / image.height), WIDGET_HEIGHT), Image.LANCZOS)
    im.save(folder / filename, quality=88, optimize=True, progressive=False)
    (folder / "Contents.json").write_text(json.dumps({
        "images": [{"filename": filename, "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


# --- commands --------------------------------------------------------------

def cmd_plan(args):
    """Print the grok_image calls still to make (one JSON object per line)."""
    pending = []
    for job in jobs():
        if args.kind and job["kind"] != args.kind:
            continue
        if args.only and args.only not in job["id"]:
            continue
        if raw(job).exists():
            continue
        done = installed(job)
        if done and not args.redo_installed and Image.open(done).height >= Image.open(done).width * 1.9:
            continue
        if job["kind"] == "extend":
            pad(job["season"], job["phase"])
        elif not reference(job).exists():
            print(f"# {job['id']}: waiting for extend-{job['season']}-{job['phase']} (run build first)",
                  file=sys.stderr)
            continue
        pending.append(job)
        print(json.dumps({"id": job["id"], "prompt": job["prompt"],
                          "reference_images": [str(reference(job))],
                          "aspect_ratio": "1:2", "output_dir": str(GROK), "name": job["id"]}))
    print(f"# {len(pending)} to generate", file=sys.stderr)


def cmd_build(args):
    """Compose every extension that has Grok output, install bases and weather versions."""
    GROK.mkdir(parents=True, exist_ok=True)
    stray = sorted(p.name for p in GROK.glob("*-[0-9].jpg"))
    if stray:
        sys.exit(f"Grok wrote numbered copies (an id was generated twice): {stray}. "
                 "Keep one: `redo` the job, or rename the one you want to <id>.jpg.")
    done = missing = 0
    for job in jobs():
        if not raw(job).exists():
            missing += 1
            continue
        w, h = Image.open(raw(job)).size
        if abs(h / w - 2) > 0.02:
            sys.exit(f"{job['id']}: Grok returned {w}x{h}, not 1:2. `redo {job['id']}` and pass aspect_ratio 1:2.")
        if job["kind"] == "extend":
            image = Image.open(compose(job["season"], job["phase"]))
            install(job["asset"], image, f"{job['asset']}.jpg")
        else:
            image = Image.open(raw(job)).convert("RGB")
            # The resolution goes in the file name: Grok Build's image tool only does 1k.
            tag = "2k" if image.height >= 1800 else "1k"
            install(job["asset"], image, f"{job['asset']}-{tag}.jpg")
        done += 1
    print(f"installed {done}, {missing} still to generate")


def cmd_redo(args):
    job = next((j for j in jobs() if j["id"] == args.job), None)
    if not job:
        sys.exit(f"no job {args.job}")
    REJECTED.mkdir(parents=True, exist_ok=True)
    for f in GROK.glob(f"{job['id']}*.jpg"):
        if f.stem == job["id"] or f.stem[len(job["id"]):].lstrip("-").isdigit():
            f.rename(REJECTED / f.name)
    print(f"moved {job['id']} to rejected/; `plan --only {job['id']}` prints the call again")


def phone(im, width=428, height=926, card=True):
    """The picture as the Weather page shows it (fill the height, crop the sides), with the hourly card."""
    s = height * 2 / im.height
    im = im.resize((round(im.width * s), height * 2), Image.LANCZOS)
    x = (im.width - width * 2) // 2
    im = im.crop((x, 0, x + width * 2, height * 2))
    if card:
        d = ImageDraw.Draw(im, "RGBA")
        d.rounded_rectangle((72, int(height * 2 * 0.712), width * 2 - 72, height * 2 - 60), 56,
                            fill=(60, 60, 60, 215))
    return im


def cmd_preview(args):
    job = next((j for j in jobs() if j["id"] == args.job), None)
    if not job or not raw(job).exists():
        sys.exit(f"nothing generated for {args.job}")
    name = f"scene-{job['season']}-{job['phase']}.jpg"
    before = Image.open(ORIGINALS / name) if job["kind"] == "extend" else Image.open(base(job["season"], job["phase"]))
    after = Image.open(base(job["season"], job["phase"])) if job["kind"] == "extend" else Image.open(raw(job))
    a, b = phone(before.convert("RGB")), phone(after.convert("RGB"))
    sheet = Image.new("RGB", (a.width * 2 + 60, a.height), "white")
    sheet.paste(a, (0, 0))
    sheet.paste(b, (a.width + 60, 0))
    dst = WORK / f"preview-{job['id']}.jpg"
    sheet.save(dst, quality=88)
    print(dst)


def cmd_sheet(args):
    """Every generated picture in a grid, as the phone shows it, to review a batch at a glance."""
    items = [j for j in jobs() if (not args.kind or j["kind"] == args.kind)
             and (not args.only or args.only in j["id"])]
    tiles = []
    for j in items:
        path = base(j["season"], j["phase"]) if j["kind"] == "extend" else (raw(j) if raw(j).exists() else installed(j))
        if path and path.exists():
            tiles.append((j["id"], phone(Image.open(path).convert("RGB"), card=False).resize((214, 463))))
    if not tiles:
        sys.exit("nothing to show")
    cols = 4
    rows = (len(tiles) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * 224, rows * 493), "white")
    d = ImageDraw.Draw(sheet)
    for i, (name, t) in enumerate(tiles):
        x, y = (i % cols) * 224 + 5, (i // cols) * 493 + 5
        sheet.paste(t, (x, y))
        d.text((x, y + 466), name, fill="black")
    dst = WORK / f"sheet-{args.kind or 'all'}{'-' + args.only if args.only else ''}.jpg"
    sheet.save(dst, quality=85)
    print(dst)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan"); p.add_argument("--kind", choices=["extend", "weather"]); p.add_argument("--only")
    p.add_argument("--redo-installed", action="store_true", help="also plan pictures already installed")
    sub.add_parser("build")
    p = sub.add_parser("redo"); p.add_argument("job")
    p = sub.add_parser("preview"); p.add_argument("job")
    p = sub.add_parser("sheet"); p.add_argument("--kind", choices=["extend", "weather"]); p.add_argument("--only")
    args = ap.parse_args()
    {"plan": cmd_plan, "build": cmd_build, "redo": cmd_redo, "preview": cmd_preview, "sheet": cmd_sheet}[args.cmd](args)


if __name__ == "__main__":
    main()
