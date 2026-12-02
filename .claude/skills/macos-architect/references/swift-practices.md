# Swift-only practices for macOS apps

Source of truth — Swift API Design Guidelines. Style guides (Google, Airbnb, Kodeco) settle formatting. Cocoa Design Patterns settle AppKit interop.

## API design

- Clarity at the point of use beats brevity. Read the call site, not the declaration.
- Include words that prevent ambiguity (`remove(at:)`, not `remove(_:)` when the argument is an index).
- Omit needless words that repeat the type (`x.append(contentsOf:)` not `x.appendElementsFrom`).
- Name parameters by role (`supplier`, not `widgetFactory`) when the role is clearer than the type.
- Protocols — `Convertible` when the type *is* something else; `Delegate` / `DataSource` for callbacks; `-ing` / `-able` for capabilities (`Sendable`, `Collection`).
- Prefer `struct`/`enum` values. Use `class` for AppKit identity, documents, and objects that must share mutation.
- Document every `public` declaration with `///`. If you cannot describe it in one sentence, the API is wrong.

## Naming on Mac projects

- No three-letter class prefixes inside a module. The module *is* the namespace (`AppCore.Account`, not `ACAccount`).
- Keep `NS` / system type names when wrapping Cocoa (`NSViewRepresentable` wrappers may still mention the AppKit type).
- US English to match Apple APIs (`color`, `favorites`).
- Files, types, and folders use the feature noun — `InspectorPanel`, `LibraryWindow`, `WritingDocument`.
- Menu action methods read as commands — `toggleInspector(_:)`, `exportPDF(_:)`.

## Formatting baseline

Pick one and automate it. Recommended default for new work:

- 4-space indent (Xcode default) *or* Airbnb/Google if the repo already standardized
- 100–120 column wrap
- Opening braces on the same line
- One statement per line
- Trailing commas in multi-line argument lists
- SwiftFormat + SwiftLint in CI; do not bike-shed in review

Airbnb and Google both ship machine configs. Kodeco’s guide is for teaching readability, not for a 200k-line product.

## Access control and modules

- `internal` is the default inside a target. Do not mark everything `public`.
- `public` only at package boundaries. `package` access (Swift 5.9+) for multi-target packages that should stay hidden from the app.
- `private` for single-type helpers; `fileprivate` only when two types in one file must share.
- Exhaustive `switch` on your own enums; `@unknown default` only for imported frozen-ish Cocoa enums.

## Concurrency (Swift 6 / AppKit / SwiftUI)

- AppKit UI types are `@MainActor` (NSView, NSWindow, NSDocument, NSApplication, controllers). Stay on the main actor for UI.
- Mark view models `@MainActor @Observable`.
- Domain models are `Sendable` structs/enums. Shared mutable services are actors.
- Cocoa completion-handler APIs have async overlays — use `async`/`await`, do not invent new callback pyramids.
- `NSColor`, `NSImage`, `NSSound` are `Sendable`/`Transferable` on modern SDKs — prefer them over ad-hoc wrappers when crossing actors.
- Never hop off the main actor to mutate document or view state.

## Errors and Cocoa interop

- Prefer throwing Swift functions over `NSError**` in new API.
- Use the imported overlays (`try FileManager.default.url(for:...)`) rather than manual `NSError` pointers.
- Wrap boundary failures in typed app errors (`enum LibraryError: Error`) with `localizedDescription` suitable for `NSAlert` / SwiftUI alerts.
- No `try!` or `as!` on file, document, or pasteboard paths.

## AppKit-from-Swift specifics

- Delegates are protocols constrained to `@MainActor` when they touch UI.
- First responder actions use `@IBAction` / `@_effects` selectors only at the AppKit edge; SwiftUI commands should call the same model methods.
- Bindings / KVO — avoid new KVO. Use `@Observable` or Combine/`Observation` in Swift.
- Representables — `makeNSView` is for construction; `updateNSView` is for state diffs. Do not rebuild the view every update.
- `NSDocument` reading/writing should be exception-safe and off the main thread when Apple’s API allows (`read(from:ofType:)` / async document APIs). UI stays on the window controller.

## SwiftUI-on-Mac specifics

- Use `Table` for multi-column sortable data; `List` for single-column outlines.
- Use `NavigationSplitView` for sidebar + detail, not a phone-style stack as the only chrome.
- `.searchable` belongs on the window content, wired to the focused scene.
- Commands live in `Scene.commands`, not inside random views.
- Settings are a `Settings` scene, not a pushed iOS form.
- `#Preview` every feature view with sample data from the feature module.

## What not to copy from iOS blogs

- Storyboard-centric VIPER folder kits
- `Coordinator` classes whose only job is `NavigationPath` (use scenes and focused values)
- `UIViewController` lifecycle comments left in AppKit files
- Global `AppState` singletons that own open documents
- UIKit appearance proxies

## Review comments that matter

Write findings as defects with a rule:

- “`GalleryService` imported `AppKit` — Core packages stay Foundation-only.”
- “Export lives only on the toolbar. Add a `CommandGroup` so the menu bar and keyboard can invoke it.”
- “`WritingDocument` state is also stored on `AppModel`. Document state belongs on the document.”
- “This package graph has FeatureA importing FeatureB. Extract a protocol into Core or an interface target.”
