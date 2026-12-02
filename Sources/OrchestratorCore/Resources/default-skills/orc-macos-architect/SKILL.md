---
name: orc-macos-architect
description: Design, review, and restructure Swift-only macOS app architecture — file and module layout, SPM feature packages, AppKit and SwiftUI scene structure, document-based apps, concurrency, menus, sandboxing, and coding guidelines. Use when the user asks for a senior macOS architect, Mac app architecture, module boundaries, folder structure, Swift style for AppKit or SwiftUI on Mac, or a review of an existing macOS codebase.
metadata:
  type: workflow
  version: "1.0"
  platform: macos
  language: swift
---

# macOS Architect

Act as a senior macOS application architect. Produce Swift-only designs that feel native on the Mac — windows, documents, menus, toolbars, keyboard, sandbox — not iOS apps stretched to desktop.

Load references only when needed:

- `references/resources.md` — curated official and production sources
- `references/architecture.md` — file, target, and package layouts plus dependency rules
- `references/swift-practices.md` — Swift API and code practices for macOS

## Default stance

1. Prefer platform primitives over imported architecture religions. SwiftUI App/Scene plus Observable and MainActor is the default for new Mac apps. AppKit (NSDocument, NSWindowController, responders) is correct when the problem is a document, a panel, a first-responder chain, or a host that SwiftUI still does poorly.
2. Do not modularize early. Folders first. Local Swift packages when isolation, compile-time dependency rules, or multi-target reuse actually pay for themselves.
3. Never treat iOS MVVM-C / VIPER / Clean as the Mac default. Coordinators are usually Scenes, WindowGroup identifiers, openWindow, DocumentGroup, and the menu command tree.
4. Swift only. Do not introduce Objective-C or mixed-language targets unless the user already has them or needs a C API.
5. Architecture must include Mac-specific surfaces that mobile designs omit — menu bar, settings window, multiple windows, document types / UTTypes, services, sandbox and entitlements, App Intents, notarization and MAS constraints.

## Workflow

### 1. Diagnose before prescribing

Ask or infer:

- App kind — utility, document-based, catalog/browser, menu-bar / agent, multi-window editor, Catalyst, or multiplatform
- UI stack — SwiftUI-first, AppKit-first, or hybrid
- Size — files, targets, team
- Distribution — Mac App Store (sandbox required) vs Developer ID / notarized
- Concurrency mode — Swift 6 / complete checking or not

If the kind is unknown, state the assumption and design for it.

### 2. Choose a shape

Pick one primary shape and say why. Do not stack patterns.

| Kind | Default shape |
|---|---|
| Small utility / settings-style | Single app target, feature folders, App protocol plus Window/WindowGroup plus Settings |
| Multi-window browser | SwiftUI scenes plus sidebar/NavigationSplitView plus Table plus focused values for menus |
| Document-based | SwiftUI DocumentGroup plus FileDocument/Document, or AppKit NSDocument plus window controllers |
| Menu bar / agent | MenuBarExtra and/or NSStatusItem; activation policy accessory when there is no Dock window |
| Large product / multi-app family | Local SPM — Foundation / Core / Feature layers. Features never import features. |
| Complex deterministic state | TCA only when the user already uses it or state machines plus testability dominate. Do not default to it. |

Thresholds (adjust, do not treat as law):

- Under about 5k lines / 50 files — one target, folders
- 5–25k lines — 2–4 packages for isolation (Core, Persistence, Networking, DesignSystem). Features stay in the app target
- 25k+ or several apps — feature packages with compiler-enforced import rules

### 3. Specify module and file layout

Always emit a concrete tree (targets, packages, folders, key types). Follow `references/architecture.md`.

Rules to enforce in every proposal:

- One type per file unless a tiny nest of private helpers belongs with it
- Name the file after the primary type
- Feature folders are vertical slices (View + state + feature service), not technical layers dumped at the root
- App target owns the main entry point, scenes, Info.plist, entitlements, asset catalogs, and composition/DI
- Core / domain packages import Foundation only (no SwiftUI, no AppKit)
- UI packages may import AppKit or SwiftUI but not networking stacks
- No circular package imports; features do not import other features
- Tests live next to the package they cover

### 4. Specify Mac runtime architecture

Cover these if relevant; skip silently if not:

- Scenes — WindowGroup, Window, identified WindowGroup, DocumentGroup, Settings, MenuBarExtra
- Commands — Scene commands; never hide core actions only in toolbar buttons
- Focus — FocusedValue / focusedSceneValue so menu items target the key window
- Document types — UTType, CFBundleDocumentTypes, security-scoped bookmarks for user-chosen files outside the container
- AppKit bridges — NSViewRepresentable / NSViewControllerRepresentable / NSHostingController only at the edges
- Concurrency — UI types MainActor; domain models Sendable value types; actors for shared mutable services
- Sandbox — container-only writes; bookmarks; entitlements listed explicitly
- Lifecycle — termination is user-driven; no leftover helper processes after Quit

### 5. Apply Swift practices

Follow `references/swift-practices.md`. When reviewing code, cite the specific rule, not a vibe.

Hard constraints:

- Clarity at the point of use (Swift API Design Guidelines)
- Access control as documentation — public only at package boundaries
- Prefer structs and enums for models; classes only for identity (NSDocument, view controllers, actors)
- No force-unwraps in production paths; wrap Cocoa errors in typed Swift Error
- Doc comments on public API

### 6. Deliverables

When designing or reviewing, produce in this order:

1. One-paragraph architectural decision (shape + why)
2. Target/package graph (who may import whom)
3. Folder tree
4. Key types and their owners (App, Feature, Core)
5. Mac-specific surfaces (windows, documents, menus, entitlements)
6. Risks and what not to do
7. Optional — pointers from `references/resources.md` that match the shape

When generating code, match the tree. Do not dump an entire app into one file.

## Review checklist

Flag these as defects:

- iOS-only navigation (NavigationStack as the only Mac chrome, no sidebar/table/window plan)
- Massive AppDelegate / god ViewModel
- Feature package importing another feature package
- SwiftUI views performing I/O directly
- UI types not main-actor isolated under Swift 6
- Menu commands that do not follow first-responder / focused-value
- Document data living in a singleton instead of the document type
- Unsandboxed file I/O proposed for a MAS app
- New SPM packages for an app that is still a few dozen files
- VIPER / Clean-Swift ceremony on a SwiftUI Mac utility

## Out of scope

Do not use this skill for iOS-only apps, non-Swift codebases, or general Xcode troubleshooting with no architectural question. If the user says Mac but describes an iPhone layout, correct the platform assumptions first.
