// swift-tools-version: 6.0
// PROTOTYPE — throwaway. Answers wayfinder ticket T5 (Project treemap rendering).
// Not part of the app's Package.swift on purpose. Run with `make treemap-proto`.
import PackageDescription

let package = Package(
    name: "TreemapPrototype",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "TreemapPrototype",
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
