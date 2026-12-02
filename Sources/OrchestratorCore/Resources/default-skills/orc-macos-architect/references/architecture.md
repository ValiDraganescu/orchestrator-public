# macOS file, module, and target architecture

## Dependency rules (non-negotiable)

Layer imports flow downward only.

```
App (executable)
  -> Feature packages        (UI + feature state; no Feature-to-Feature imports)
    -> AppUI / DesignSystem  (SwiftUI/AppKit components, tokens)
    -> AppCore / Domain      (models, use cases, protocols)
      -> Foundation packages (pure types, extensions, logging facades)
```

- A Feature may import Core, DesignSystem, and Foundation. Never another Feature.
- Core may import Foundation packages only. No SwiftUI, no AppKit, no URLSession wrappers leaking into domain types.
- Foundation packages import nothing in the workspace.
- The app target composes features and installs live adapters (network, keychain, file manager).

Dashlane’s published rule set is the same idea with different names (Foundation / Core / Feature).

## When to use folders vs packages

| Situation | Structure |
|---|---|
| Prototype or < ~50 files | One app target. Groups/folders only. |
| Need to hide I/O from UI | Extract `Core` (or `Networking` + `Persistence`) as local packages. Features stay in the app. |
| Second executable (CLI, helper, XPC) needs domain types | `Core` package is mandatory. |
| Multiple apps share features | Feature packages + a thin app per product. |
| Package.swift is > ~100 noisy lines | Split into several packages (Common / DomainA / DomainB / App). |

Do not create a package per screen.

## Recommended trees

### A. Small SwiftUI Mac app (default)

```
MyApp/
├── MyApp.xcodeproj
├── MyApp/
│   ├── App/
│   │   ├── MyAppApp.swift          # @main, scenes, commands
│   │   ├── AppDelegate.swift       # only if needed (activation policy, Apple Events)
│   │   └── AppModel.swift          # @MainActor @Observable composition root
│   ├── Features/
│   │   ├── Sidebar/
│   │   ├── Gallery/
│   │   └── Inspector/
│   ├── Models/                     # app-specific value types if no Core package
│   ├── Services/                   # live adapters (files, network, process)
│   ├── Shared/
│   │   ├── Views/
│   │   ├── Commands/
│   │   └── Extensions/
│   ├── Resources/
│   └── MyApp.entitlements
└── MyAppTests/
```

Scene skeleton:

```swift
@main
struct MyApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
        .commands {
            SidebarCommands()
            InspectorCommands()
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
```

### B. Document-based SwiftUI

```
WritingApp/
├── App/WritingApp.swift            # DocumentGroup
├── Document/
│   ├── WritingDocument.swift       # FileDocument / Document
│   └── WritingDocument+UTType.swift
├── Features/
│   ├── Editor/
│   └── Preview/
└── Commands/
```

Keep document state on the document type. Do not stash the open file in a process-wide singleton.

AppKit equivalent — `Document: NSDocument` owns a `Content` model object; `makeWindowControllers()` attaches UI. See Apple’s “Developing a Document-Based App”.

### C. Local SPM product (medium / large)

```
MyApp/
├── MyApp.xcodeproj                 # app + test + optional helper targets
├── MyApp/
│   ├── App/                        # @main only
│   └── Composition/                # live Dependency values / factories
├── Packages/
│   ├── AppCore/                    # Sendable models, errors, protocols
│   ├── AppPersistence/             # SwiftData / files — depends on AppCore
│   ├── AppNetworking/              # URLSession — depends on AppCore
│   ├── AppDesignSystem/            # SwiftUI/AppKit tokens — depends on AppCore
│   └── Features/
│       ├── FeatureLibrary/         # Feature + FeatureInterface if you need compile firewalls
│       └── FeatureSettings/
└── MyAppTests/
```

Prefer one umbrella `Package.swift` per package folder, not a package per file.

Interface-module variant (Spotify-style) only when multiple features must talk without linking implementations:

```
FeatureLibraryInterface   # public protocols + DTOs
FeatureLibrary            # implementation, imported only by the app target
```

### D. Multiplatform (Mac + iPad + iPhone)

Follow Food Truck / Fruta:

```
MyApp/
├── MyApp.swift                     # single @main
├── Multiplatform/
│   ├── Navigation/
│   ├── Features/
│   └── Models/
├── macOS/                          # Window / Table / menu extras
├── iOS/                            # compact navigation
└── MyAppKit/                       # shared package
```

Use `#if os(macOS)` at scene and chrome edges, not inside domain types.

## File hygiene

- File name == primary type. `GalleryView.swift` contains `GalleryView`.
- Split a type into extensions when a single file exceeds a few hundred lines — `Document+Reading.swift`, `Document+Writing.swift`.
- `// MARK: -` for top-level sections; `// MARK:` inside a type (Microsoft swift-guide).
- Member order in a type — public API first, then lifecycle, then private helpers. Access level is the outline.
- One `enum` of constants nested on the type that uses them, not a global `Constants.swift` dump.
- Previews and mocks live with the feature (`GalleryView+Preview.swift`, `GalleryMocks.swift`).

## Mac composition patterns

**Windows.** Separate scenes for distinct jobs (`Window("Inspector", id: "inspector")`). Do not fake an inspector as an iOS sheet if a panel or split column is the Mac idiom.

**Menus.** Every important action is a `Command`. Wire enabled state through `@FocusedValue` / `focusedSceneValue` so the key window owns the action. Toolbar buttons call the same methods.

**Hybrid UI.** AppKit at the edge (`NSViewRepresentable` for `PDFView`, `WKWebView`, `NSOutlineView` when SwiftUI `Table`/`List` is insufficient). Domain stays Swift.

**Agents / menu bar.** `MenuBarExtra` or `NSStatusItem`. Set activation policy to accessory when there is no Dock-facing window. Provide a real Settings scene.

**XPC / helpers.** Privileged or crash-isolated work belongs in an XPC service with a small Swift protocol. The app target should not link that code directly.

## State placement

- Document state → document type
- Window state → the scene’s root model or focused values
- Process state (accounts, preferences) → one `@MainActor` app model or a small set of actors in Core
- Ephemeral view state → the view

Avoid a single global store unless the user is already on TCA and the graph is reducer-shaped.

## Testing layout

```
AppCore/Tests/AppCoreTests/
FeatureLibrary/Tests/FeatureLibraryTests/
MyAppTests/                         # launch, document round-trip, command enablement
```

Core tests must run without AppKit or SwiftUI. Feature tests may use the SwiftUI test host. UI tests are last and few.
