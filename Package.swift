// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Pinned to Swift 5 mode. Tools 6.2 lets us target macOS 26, but the
// codebase wasn't written for Swift 6's strict-concurrency checking
// (sendable closures, actor-isolation across `Task { ... }` hops) —
// flipping to v6 would cascade into hundreds of unrelated diagnostics.
let swiftLanguageMode: SwiftLanguageMode = .v5

// Our own targets build release WITHOUT whole-module optimization. WMO runs
// one module's optimizer on a single core and recompiles the whole module on
// any edit: a one-line change in OrchestratorCore took 71s of `make install`
// at ~100% CPU (one core of 16), 14s without it; one in Orchestrator, 37s vs
// 13s. Files are still -O, only cross-file inlining inside a module is lost,
// which UI and glue code don't feel. Dependencies (SwiftTerm's renderer,
// CryptoSwift, FluidAudio) keep WMO: unsafeFlags apply to this package only.
let swiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(swiftLanguageMode),
    .unsafeFlags(["-no-whole-module-optimization"], .when(configuration: .release)),
    // A build taking minutes is a bug. An expression the type checker can't
    // solve in 10s fails with "unable to type-check this expression in
    // reasonable time" at its line, instead of grinding on (a test's
    // `Set(...compactMap(\.width))` against bare literals ran 17 min).
    .unsafeFlags(["-Xfrontend", "-solver-expression-time-threshold=10"]),
]

// Feature-scoped `CLAUDE.md` files live beside the code they describe (Claude
// Code loads them on demand). They are not sources or resources, so every
// one under a target is excluded — found by walking the target, so adding a
// new one never needs a manifest edit.
// SwiftPM's manifest cache doesn't see that walk, so the Makefile builds with
// `--manifest-cache none` (a stale cache warns about moved CLAUDE.md files).
func agentDocs(in targetPath: String) -> [String] {
    let root = URL(fileURLWithPath: Context.packageDirectory).appendingPathComponent(targetPath)
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    return walker.compactMap { item in
        guard let url = item as? URL, url.lastPathComponent == "CLAUDE.md" else { return nil }
        return String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
    }
}

let package = Package(
    name: "Orchestrator",
    platforms: [.macOS(.v26)],
    dependencies: [
        // SwiftTerm is vendored (Vendor/SwiftTerm, upstream v1.14.0) for the
        // display-time diff fold; its patches are marked ORCHESTRATOR PATCH.
        .package(path: "Vendor/SwiftTerm"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.0"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", from: "1.8.3"),
        // Local speech-to-text for the Assistant tab's mic (Parakeet TDT
        // CoreML on the Neural Engine). Runtime is compiled in; model
        // weights download once into Application Support (see
        // AssistantVoiceController).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.12.0"),
        // Syntax highlighting in the file viewer (ADR 0010): tree-sitter via
        // SwiftTreeSitter + Neon, one grammar package per language, every one
        // pinned to an exact version or commit. Neon is vendored (Vendor/Neon):
        // upstream has no tag that builds against current SwiftTreeSitter and
        // its manifest asks for SwiftTreeSitter's `main` branch. css /
        // javascript / python / go stay below 0.25 and yaml below 0.7.1: those
        // manifests drop `scanner.c` under SwiftPM (a cwd-relative
        // `fileExists`). SQL comes from the grammar's `gh-pages` branch, the
        // only ref with a working manifest and the generated parser.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", revision: "cbe31cb3601aa29c1f64b6e4328733511126d6d5"),
        .package(path: "Vendor/Neon"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-javascript", exact: "0.23.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-python", exact: "0.23.6"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-go", exact: "0.23.4"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-rust", exact: "0.24.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", exact: "0.24.8"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", exact: "0.25.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-css", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-html", exact: "0.23.2"),
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.4-with-generated-files"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-yaml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-toml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", exact: "0.5.3"),
        .package(url: "https://github.com/camdencheek/tree-sitter-dockerfile", exact: "0.2.0"),
        .package(url: "https://github.com/DerekStride/tree-sitter-sql", revision: "39fdb006403747241244326e8af3b3e96b85381c"),
        // The Databases tool window speaks the Postgres wire protocol itself
        // (simple query: text results, multi-statement scripts, notices,
        // cancel) on SwiftNIO; TLS after Postgres's SSLRequest is NIOSSL.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
    ],
    targets: [
        .target(
            name: "OrchestratorShared",
            path: "Sources/OrchestratorShared",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorUI",
            path: "Sources/OrchestratorUI",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "CArgon2",
            path: "Sources/CArgon2",
            sources: ["src"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .headerSearchPath("src/blake2"),
            ]
        ),
        .target(
            name: "OrchestratorCore",
            dependencies: [
                "SwiftTerm",
                "OrchestratorShared",
                "CArgon2",
                .product(name: "CryptoSwift", package: "CryptoSwift"),
                // Embedded Kokoro TTS (ANE CoreML chain) for the Narrator —
                // same Kokoro-82M + af_heart voice as the old mlx-audio venv,
                // but in-process. The venv subprocess remains as fallback.
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/OrchestratorCore",
            exclude: agentDocs(in: "Sources/OrchestratorCore"),
            resources: [
                .copy("Resources/jobs-done.mp3"),
                .copy("Resources/work-work.mp3"),
                .copy("Resources/localhost-subdomains"),
                .copy("Resources/default-skills"),
                .copy("Resources/video-workspace"),
                .copy("Resources/default-subagents"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorSyntax",
            dependencies: [
                "OrchestratorShared",
                "OrchestratorUI",
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
                .product(name: "SwiftTreeSitterLayer", package: "SwiftTreeSitter"),
                .product(name: "Neon", package: "Neon"),
                .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
                .product(name: "TreeSitterJavaScript", package: "tree-sitter-javascript"),
                .product(name: "TreeSitterPython", package: "tree-sitter-python"),
                .product(name: "TreeSitterGo", package: "tree-sitter-go"),
                .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
                .product(name: "TreeSitterCSS", package: "tree-sitter-css"),
                .product(name: "TreeSitterHTML", package: "tree-sitter-html"),
                .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
                .product(name: "TreeSitterYAML", package: "tree-sitter-yaml"),
                .product(name: "TreeSitterTOML", package: "tree-sitter-toml"),
                .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
                .product(name: "TreeSitterDockerfile", package: "tree-sitter-dockerfile"),
                .product(name: "TreeSitterSql", package: "tree-sitter-sql"),
            ],
            path: "Sources/OrchestratorSyntax",
            exclude: agentDocs(in: "Sources/OrchestratorSyntax"),
            resources: [
                // Our own copy of each grammar's highlight queries: the grammar
                // packages' resource bundles aren't shipped in the .app (the
                // Makefile copies this folder into Contents/Resources).
                .copy("Resources/syntax-queries"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorCodeIntel",
            dependencies: [
                "OrchestratorShared",
                "OrchestratorCore",
                "OrchestratorSyntax",
            ],
            path: "Sources/OrchestratorCodeIntel",
            exclude: agentDocs(in: "Sources/OrchestratorCodeIntel"),
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorPasswordManager",
            dependencies: [
                "OrchestratorCore",
                "OrchestratorShared",
                "CArgon2",
                .product(name: "CryptoSwift", package: "CryptoSwift"),
            ],
            path: "Sources/OrchestratorPasswordManager",
            exclude: ["CONTEXT.md", "docs"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorPullRequests",
            dependencies: [
                "OrchestratorCore",
                "OrchestratorShared",
            ],
            path: "Sources/OrchestratorPullRequests",
            exclude: ["CONTEXT.md"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorSecurity",
            dependencies: [
                "OrchestratorCore",
                "OrchestratorShared",
            ],
            path: "Sources/OrchestratorSecurity",
            exclude: agentDocs(in: "Sources/OrchestratorSecurity") + ["CONTEXT.md"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorDatabases",
            dependencies: [
                "OrchestratorCore",
                "OrchestratorShared",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            path: "Sources/OrchestratorDatabases",
            exclude: agentDocs(in: "Sources/OrchestratorDatabases") + ["CONTEXT.md"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OrchestratorProjectDocs",
            dependencies: [
                "OrchestratorCore",
                "OrchestratorShared",
            ],
            path: "Sources/OrchestratorProjectDocs",
            exclude: agentDocs(in: "Sources/OrchestratorProjectDocs"),
            resources: [.copy("Resources")],
            swiftSettings: swiftSettings
        ),
        // The Weather tab's model, scene, map and cards, shared with the
        // iPhone app (OrchestratoriOS/project.yml lists these files by path).
        .target(
            name: "OrchestratorWeather",
            dependencies: ["OrchestratorShared", "OrchestratorUI"],
            path: "Sources/OrchestratorWeather",
            exclude: agentDocs(in: "Sources/OrchestratorWeather"),
            resources: [.copy("Resources/Paintings")],
            swiftSettings: swiftSettings
        ),
        // The Video tab's engine: edit.json, the layered scene, the compositor
        // that draws it, the player's item, stills and the final file. Shared
        // by the app (the player) and `orc video` (the agent's renders).
        .target(
            name: "OrchestratorVideo",
            dependencies: [],
            path: "Sources/OrchestratorVideo",
            exclude: agentDocs(in: "Sources/OrchestratorVideo"),
            // The transitions' Metal kernels, made by scripts/build-video-kernels.sh.
            resources: [.copy("Resources/VideoKernels.metallib"), .copy("Resources/VideoTransitions.txt")],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "Orchestrator",
            dependencies: [
                "SwiftTerm",
                "OrchestratorShared",
                "OrchestratorUI",
                "OrchestratorCore",
                "OrchestratorPasswordManager",
                "OrchestratorPullRequests",
                "OrchestratorSecurity",
                "OrchestratorDatabases",
                "OrchestratorProjectDocs",
                "OrchestratorWeather",
                "OrchestratorVideo",
                "OrchestratorSyntax",
                "OrchestratorCodeIntel",
                "OrchestratorTailnet",
                "CArgon2",
                .product(name: "CryptoSwift", package: "CryptoSwift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/Orchestrator",
            exclude: agentDocs(in: "Sources/Orchestrator"),
            swiftSettings: swiftSettings
        ),
        // Tailscale's embeddable C library (Go tsnet), built into a static
        // xcframework by `scripts/build-libtailscale.sh` (git-ignored; `make
        // build` / `app` run the script first). Only OrchestratorTailnet links
        // it, and only the app links that: `orc`, which every hook runs,
        // never loads the Go runtime.
        .binaryTarget(
            name: "CTailscale",
            path: "Vendor/libtailscale/CTailscale.xcframework"
        ),
        // The phone link's route away from home: an embedded Tailscale node
        // (Sources/OrchestratorTailnet/CLAUDE.md). TailnetNode and TailnetPipe
        // are shared with the iPhone app by file path.
        .target(
            name: "OrchestratorTailnet",
            dependencies: [
                "CTailscale",
                "OrchestratorCore",
                "OrchestratorShared",
            ],
            path: "Sources/OrchestratorTailnet",
            exclude: agentDocs(in: "Sources/OrchestratorTailnet"),
            swiftSettings: swiftSettings,
            linkerSettings: [
                .linkedLibrary("resolv"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "DesignLab",
            dependencies: [
                "OrchestratorUI",
            ],
            path: "Sources/DesignLab",
            swiftSettings: swiftSettings
        ),
        // The live wallpaper: a helper app inside the bundle
        // (Contents/Helpers/FlowWallpaper.app), driven by the Wallpaper tab.
        // Copied from the standalone Flow Wallpaper, so it keeps plain
        // Swift 5 settings; its pictures and meshes (Assets) are copied
        // into the helper's Resources by `make app`, not by SwiftPM.
        .executableTarget(
            name: "FlowWallpaper",
            dependencies: [
                "OrchestratorShared",
            ],
            path: "Sources/FlowWallpaper",
            exclude: agentDocs(in: "Sources/FlowWallpaper") + ["Assets"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "orc",
            dependencies: [
                "OrchestratorShared",
                "OrchestratorVideo",
                .product(name: "MCP", package: "swift-sdk"),
                // `orc video words`: Parakeet for the video agent's tools.
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/orc",
            exclude: agentDocs(in: "Sources/orc"),
            swiftSettings: swiftSettings
        ),
        // Linked into every test target: a load-time hook that moves the
        // test process off the live Application Support namespace.
        .target(
            name: "TestProcessIsolation",
            path: "Tests/TestProcessIsolation",
            publicHeadersPath: "include"
        ),
        .testTarget(
            name: "PhoneLinkTests",
            dependencies: ["OrchestratorCore", "TestProcessIsolation"],
            path: "Tests/PhoneLinkTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorCoreTests",
            dependencies: ["OrchestratorCore", "TestProcessIsolation"],
            path: "Tests/OrchestratorCoreTests",
            resources: [
                // ANSI-strip golden-test fixture: real `claude` startup
                // bytes captured by the PRD_17 spike. Loaded via
                // `Bundle.module` in ExpectationRegistryTests.
                .copy("Fixtures/raw.bin"),
                // Claude Code 2.1.308's startup: the dev-channels dialog,
                // then the repaint after Enter (literal spaces in the footer).
                .copy("Fixtures/claude-2.1.308-dialog.bin"),
                .copy("Fixtures/claude-2.1.308-ready.bin"),
                // Claude Code 2.1.327's folder-trust dialog ("No, exit"
                // highlighted), its repaint after Down and after Up
                // (ClaudeTrustDialogTests).
                .copy("Fixtures/TrustDialog"),
                // Claude Code's Code Mode confirmation, as it paints it
                // (ClaudeCodeModeDialogTests).
                .copy("Fixtures/CodeModeDialog"),
                // Dictation cleanup benchmark cases (DictationCleanupTests,
                // DictationBenchmarkTests).
                .copy("Fixtures/dictation-bench.json"),
                // A real X Article and md2draft.py's output for it (keys
                // stripped): XArticleConverterTests' golden test.
                .copy("Fixtures/x-article-release-builds.md"),
                .copy("Fixtures/x-article-release-builds.expected.json"),
                // Real Claude Code 2.1.327 hook payloads and the capture /
                // reply script of the homework-check spike
                // (project-docs/features/homework-check/spike.md).
                .copy("Fixtures/HookReplies"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorSyntaxTests",
            dependencies: [
                "TestProcessIsolation",
                "OrchestratorSyntax",
                "OrchestratorUI",
                .product(name: "SwiftTreeSitterLayer", package: "SwiftTreeSitter"),
            ],
            path: "Tests/OrchestratorSyntaxTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorSecurityTests",
            dependencies: ["OrchestratorSecurity", "OrchestratorCore", "OrchestratorShared", "TestProcessIsolation"],
            path: "Tests/OrchestratorSecurityTests",
            resources: [
                // Real CVE JSON 5 records, lockfiles, OSV responses (decoding golden set).
                .copy("Fixtures"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorPullRequestsTests",
            dependencies: ["OrchestratorPullRequests", "OrchestratorCore", "OrchestratorShared", "TestProcessIsolation"],
            path: "Tests/OrchestratorPullRequestsTests",
            resources: [
                // Real `gh pr list` / `gh pr view --json` output captured from
                // acme-corp/bookings-api (2026-10-16), the
                // decoding golden set. Loaded via `Bundle.module`.
                .copy("Fixtures"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorProjectDocsTests",
            dependencies: ["OrchestratorProjectDocs", "OrchestratorCore", "OrchestratorShared", "TestProcessIsolation"],
            path: "Tests/OrchestratorProjectDocsTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorDatabasesTests",
            dependencies: [
                "TestProcessIsolation",
                "OrchestratorDatabases", "OrchestratorCore", "OrchestratorShared",
                // Wire message tests build and parse ByteBuffers.
                .product(name: "NIOCore", package: "swift-nio"),
            ],
            path: "Tests/OrchestratorDatabasesTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorWeatherTests",
            dependencies: ["OrchestratorWeather", "TestProcessIsolation"],
            path: "Tests/OrchestratorWeatherTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "NativeHostTests",
            // Black-box test: builds the `orc` binary as a side effect via
            // the implicit `swift test` build, then spawns it from each
            // test case so we exercise the actual stdin/stdout wire format
            // exactly the way Chrome/Firefox does. No source-level deps.
            dependencies: ["TestProcessIsolation"],
            path: "Tests/NativeHostTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorAppTests",
            // Hosts views of the app target itself (opt-in visual checks).
            dependencies: ["Orchestrator", "OrchestratorProjectDocs", "OrchestratorCore", "OrchestratorUI", "OrchestratorWeather", "TestProcessIsolation"],
            path: "Tests/OrchestratorAppTests",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OrchestratorPasswordManagerTests",
            dependencies: ["OrchestratorPasswordManager", "OrchestratorCore", "TestProcessIsolation"],
            path: "Tests/OrchestratorPasswordManagerTests",
            swiftSettings: swiftSettings
        ),
    ]
)
