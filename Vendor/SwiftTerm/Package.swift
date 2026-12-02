// swift-tools-version:5.9

// Vendored copy of migueldeicaza/SwiftTerm at 849e8a4f3d6f79ddee07152400137f1370c32621
// (v1.14.0; Sources/SwiftTerm + LICENSE, the DocC catalog dropped). Vendored so
// the terminal can fold Claude Code's edit diffs at display time; the local
// changes are marked `ORCHESTRATOR PATCH`. See Sources/OrchestratorCore/DiffFold/CLAUDE.md.

import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v11)],
    products: [
        .library(name: "SwiftTerm", targets: ["SwiftTerm"]),
    ],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTerm",
            exclude: ["Mac/README.md"],
            resources: [
                .process("Apple/Metal/Shaders.metal"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
