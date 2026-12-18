# Welcome tour and feature switches

The first-launch slideshow (`WelcomeSheet`) and Settings ▸ Features (`Views/Settings/FeaturesSettings.swift`). Both write `FeatureSettings` (`Sources/OrchestratorCore/Features/AppFeature.swift`).

## Features

- `AppFeature`: the ten tabs plus `launcher`, `dictation` and `narration`. Projects is required. A tab's feature has the tab's raw value (`AppTab.feature`).
- `FeatureSettings.shared` stores the set that is OFF (`disabledFeatures` in `UserDefaults`), so a feature added later starts on. `FeatureSettings.isOn(_:)` (static) answers off main.
- What off does today: the tab leaves the dock and the View menu's ⌘-numbers (`AppTabsBar`, `WindowCommands`); a window on that tab goes back to Projects (`ContentView`); Security's feeds are not booted (`OrchestratorApp.bootOnce`, booted when switched on); the ⌥Space (Dictation) and ⇧⌥Space (Notes) handlers do nothing; the wallpaper helper is stopped (`WallpaperController`); the launcher's hotkeys are unregistered (`LauncherController`); `Narrator.speak` drops the text. Nothing stored is deleted.
- Not done yet: the hotkeys stay registered while their feature is off (the key is still taken from other apps); a feature switched off keeps what it already started until the next launch (Security's feeds, a mounted tab's view); the Security tool window in a project still shows while Security is off.
- A new feature: a case in `AppFeature` (title, icon, summary, `doctorCheckIDs`), its pages in `WelcomeDeck.pages(for:)`, its place in `WelcomeDeck.features`, and a guard where its work starts.

## The tour

- `WelcomeTour.shared` decides which window shows the sheet (attached in `OrchestratorWindow`). First launch = `welcomeTourSeen` unset and no projects; an install that already has projects is marked as seen without showing it. Help ▸ Welcome to Orchestrator and Settings ▸ Features open it again.
- `WelcomeDeck.slides(disabled:)`: intro, each feature's pages (a feature that is off keeps only its first page), the tools slide, the voice slide (skipped when Dictation and Narration are both off), finish.
- Tools slide: `DoctorRegistry.run(ids:)` over the `doctorCheckIDs` of the features that are on. Fix buttons are `DoctorFixAction` (open a page, copy a command); the tour never installs anything.
- Voice slide: `VoiceModels` (Apple silicon only) with a Download button per model, through the same FluidAudio calls the features make on first use (`VoiceModelDownloads`). Downloading is optional.

## Pictures

`Resources/Welcome/<name>.png` (or `.jpg`) at the repo root, copied to `Contents/Resources/Welcome` by `make app`. The names are the `image:` values in `WelcomeDeck` (`projects`, `assistant`, `notes`, `pull-requests`, `security`, `passwords`, `servers`, `audio`, `weather`, `wallpaper`, `launcher`, `dictation`, `narration`). A page's `focus` is the part of the picture it zooms into, in unit coordinates from the top left; `WelcomeHero` starts on the whole picture and moves in once. With no picture the slide shows the feature's symbol.

**No pictures are in the repo yet.** A window capture from a working machine shows the account email (agent tiles, the tools slide), the home folder in paths and other projects' counts. Take them from a clean macOS user with a demo project, then set each page's `focus`.
