#!/usr/bin/env python3
"""Builds the "Weather Wallpaper" shortcut the app offers in ⋯ → Lock Screen…:
Weather Wallpaper (Lock Screen) → Set Wallpaper Photo on the Lock Screen,
then Weather Wallpaper (Home Screen, picture only) → Set Wallpaper Photo on
the Home Screen; no preview, no crop, no blur. Signed with `shortcuts sign` (macOS, signed
in to iCloud) so iOS imports it; the signed file is committed under
OrchestratoriOS/Resources/. Run again after changing the intent's name.

    python3 Tools/make-weather-shortcut.py
"""
import os, plistlib, subprocess, tempfile, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "OrchestratoriOS", "Resources", "Weather Wallpaper.shortcut")
BUNDLE, TEAM, INTENT = "com.valentineos.orchestratoriOS", "29X2UGCTM8", "WeatherWallpaperIntent"

def make_action(uid, screen):
    return {
        "WFWorkflowActionIdentifier": f"{BUNDLE}.{INTENT}",
        "WFWorkflowActionParameters": {
            "AppIntentDescriptor": {
                "AppIntentIdentifier": INTENT,
                "BundleIdentifier": BUNDLE,
                "TeamIdentifier": TEAM,
                "Name": "Orchestrator",
            },
            "screen": screen,
            "ShowWhenRun": False,
            "UUID": uid,
        },
    }


def set_action(uid, location):
    return {
        "WFWorkflowActionIdentifier": "is.workflow.actions.wallpaper.set",
        "WFWorkflowActionParameters": {
            "WFInput": {
                "Value": {"OutputUUID": uid, "Type": "ActionOutput", "OutputName": "Weather Wallpaper"},
                "WFSerializationType": "WFTextTokenAttachment",
            },
            "WFWallpaperLocation": [location],
            "WFWallpaperShowPreview": False,
            "WFWallpaperSmartCrop": False,
            "WFWallpaperLegibilityBlur": False,
            "WFWallpaperPerspectiveZoom": False,
            "UUID": str(uuid.uuid4()).upper(),
        },
    }


lock, home = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
workflow = {
    "WFWorkflowClientVersion": "3600.0.0",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59765},
    "WFWorkflowTypes": [],
    "WFWorkflowInputContentItemClasses": [],
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowImportQuestions": [],
    "WFWorkflowHasShortcutInputVariables": False,
    "WFQuickActionSurfaces": [],
    # Lock Screen: the weather written on the scene; then the Home Screen:
    # the scene only (setting the Lock Screen alone mirrors it there).
    "WFWorkflowActions": [
        make_action(lock, "lockScreen"),
        set_action(lock, "Lock Screen"),
        make_action(home, "homeScreen"),
        set_action(home, "Home Screen"),
    ],
}

with tempfile.TemporaryDirectory() as tmp:
    raw = os.path.join(tmp, "Weather Wallpaper.shortcut")
    with open(raw, "wb") as f:
        plistlib.dump(workflow, f, fmt=plistlib.FMT_BINARY)
    subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", raw, "--output", OUT], check=True)
print(OUT, os.path.getsize(OUT), "bytes")
