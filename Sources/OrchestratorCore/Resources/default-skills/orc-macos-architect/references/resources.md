# Resources for senior macOS architects

Official sources first. Production codebases second. Opinion pieces last. Swift only.

## Apple — architecture and samples

- Swift API Design Guidelines — https://swift.org/documentation/api-design-guidelines/
  Canonical naming and API shape. Start here for every public type.
- Cocoa Design Patterns (Swift) — https://developer.apple.com/documentation/swift/cocoa-design-patterns
  Delegates, KVO, singletons, Cocoa errors from Swift.
- App organization / `App` / Scenes — https://developer.apple.com/documentation/swiftui/app
  Entry point, `WindowGroup`, `Settings`, environment injection.
- Documents (SwiftUI) — https://developer.apple.com/documentation/swiftui/documents
  `Document`, `DocumentGroup`, URL-based read/write, SwiftData documents.
- Building a document-based app with SwiftUI — https://developer.apple.com/documentation/swiftui/building-a-document-based-app-with-swiftui
  Multiplatform document sample; macOS uses the system document browser.
- Developing a Document-Based App (AppKit) — https://developer.apple.com/documentation/appkit/developing-a-document-based-app
  `NSDocument`, content model object, window controllers. Still the reference for heavy documents.
- AppKit integration with SwiftUI — https://developer.apple.com/documentation/swiftui/appkit-integration
  `NSHostingController`, `NSHostingView`, `NSViewRepresentable`.
- Food Truck (multiplatform SwiftUI) — https://developer.apple.com/documentation/swiftui/food-truck-building-a-swiftui-multiplatform-app
  Source — https://github.com/apple/sample-food-truck
  Single app target, shared `FoodTruckKit` package, `NavigationSplitView`.
- Fruta — https://developer.apple.com/documentation/appclip/fruta-building-a-feature-rich-app-with-swiftui
  Shared `App` + commands + `#if` platform slices.
- Backyard Birds — https://developer.apple.com/documentation/swiftui/backyard-birds-sample
  SwiftData + widgets + StoreKit in a multiplatform target.
- Building a Great Mac App with SwiftUI (WWDC21 sample) — https://developer.apple.com/documentation/swiftui/building_a_great_mac_app_with_swiftui
- WWDC21 SwiftUI on the Mac — fundamentals — https://developer.apple.com/videos/play/wwdc2021/10062/
- WWDC21 SwiftUI on the Mac — finishing touches — https://developer.apple.com/videos/play/wwdc2021/10063/
- What’s new in AppKit (ongoing) — https://developer.apple.com/videos/play/wwdc2023/10054/
  Main-actor AppKit, `Sendable` value types, hosting.

## Apple — design, review, security

- Human Interface Guidelines — https://developer.apple.com/design/human-interface-guidelines/
  macOS-specific pages for windows, menus, panels, materials, the menu bar.
- Designing for macOS (HIG) — https://developer.apple.com/design/human-interface-guidelines
- App Review Guidelines §2.4.5 (Mac App Store) — https://developer.apple.com/app-store/review/guidelines/
  Sandbox, no unattended login items, no custom updaters on MAS, no root.
- File system / sandbox expectations (MAS) — same §2.4.5(i) plus File System programming docs.
- Enabling enhanced security — https://developer.apple.com/documentation/xcode/enabling-enhanced-security-for-your-app

## Swift style and API practice (Swift only)

- Swift API Design Guidelines — https://www.swift.org/documentation/api-design-guidelines/
- WWDC19 Modern Swift API Design — https://developer.apple.com/videos/play/wwdc2019/415/
- Google Swift Style Guide — https://google.github.io/swift/
  Column limit, wrapping, formatting used by a large Swift org.
- Airbnb Swift Style Guide — https://github.com/airbnb/swift
  Also https://swift.airbnb.tech — SwiftFormat + SwiftLint configs you can adopt.
- Kodeco (raywenderlich) Swift Style Guide — https://github.com/kodecocodes/swift-style-guide
  Readability-first; good teaching default.
- Microsoft swift-guide — File Organization — https://microsoft.github.io/swift-guide/FileOrganization.html
  `// MARK:`, member order, constant grouping.
- Swift by Sundell — Designing Swift APIs — https://www.swiftbysundell.com/articles/designing-swift-apis

## Module and package architecture

- Dashlane — How to Organize Your Swift Packages — https://www.dashlane.com/blog/organize-swift-packages/
  Foundation / Core / Feature layers; features must not import features. They ship a macOS app on this graph.
- FlineDev — Organizing SwiftPM modules — https://fline.dev/blog/organizing-my-swiftpm-modules/
  Helper vs feature targets; `@_exported import` umbrella targets (use sparingly).
- NativeFirst — SPM modular architecture, when to split — https://nativefirstapp.com/learn/field-notes/spm-modular-architecture-when-to-split/
  Honest size thresholds. Do not package a 3k-line app.
- Kyle Browning — Multi-Package Architecture — https://kylebrowning.com/posts/multi-package-architecture/
  Several packages vs one mega `Package.swift`.
- Cocoa with Love — Module-separated layers in SwiftUI — https://www.cocoawithlove.com/blog/app-submodules.html
  Model / Toolbox / ViewToolbox as SPM targets.
- DECODE — Modularize with Swift Package Manager — https://decode.agency/article/project-modularization-swift-package-manager/
- PARA Garden — SwiftUI project structure from Apple guidance — https://agenthicks.com/research/swiftui-project-structure-apple-guidance
  Feature folders + Food Truck-style multiplatform layout.

## Production codebases worth reading

- IceCubesApp — https://github.com/Dimillian/IceCubesApp
  SwiftUI multiplatform (including macOS). Local packages — `Models`, `Network`, `Env`, `DesignSystem`, feature kits. Architecture notes in repo `CLAUDE.md`.
- Apple sample-food-truck — https://github.com/apple/sample-food-truck
  `FoodTruckKit` extracted from the app target.
- IINA — https://github.com/iina/iina
  Large native macOS player. AppKit-heavy, real window/menu/plugin architecture. Study structure, not every pattern.
- objc.io App Architecture samples — https://github.com/objcio/app-architecture
  Same app in MVC, MVVM-C, TEA, etc. Use to compare, not to copy iOS-isms onto Mac.
- Point-Free TCA — https://github.com/pointfreeco/swift-composable-architecture
  Examples directory. Adopt only when the product needs reducer composition and exhaustive tests.
- SwiftUI + TCA template (iOS/macOS packages) — https://github.com/ethanhuang13/SwiftUI-TCA-Template
- Modern DDD modularisation example — https://github.com/sergdort/ModernCleanArchitectureSwiftUI
  Feature modules + coordinator as a delegate. iOS-leaning; steal the package graph, not the navigation.
- Awesome Swift macOS apps list — https://github.com/jaywcjlove/awesome-swift-macos-apps
  Index of open-source Mac apps to mine for structure.
- Sarah Reichelt / TrozWare — macOS Apps Step by Step — https://troz.net/books/mac_apps_sample
  Code — https://github.com/trozware/mos_book_code
  Sidebar + detail + menus + document-based SwiftUI on the Mac.

## WWDC and talks that change structure

- WWDC19-415 Modern Swift API Design
- WWDC21-10062 / 10063 SwiftUI on the Mac
- WWDC23-10054 What’s new in AppKit (concurrency + hosting)
- WWDC notes mirrors — https://wwdcnotes.com (search session numbers above)

## How to use this list

When recommending reading, pick 2–4 links that match the app kind. Do not dump the whole list. Prefer Apple sample source over blog diagrams when they conflict.
