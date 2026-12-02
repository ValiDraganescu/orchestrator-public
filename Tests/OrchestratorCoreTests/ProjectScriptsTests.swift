import XCTest
@testable import OrchestratorCore

/// The commands the app offers instead of a typed command line (the New
/// Run Configuration sheet).
final class ProjectScriptsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("project-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testMakefileTargetsSkipSpecialsPatternsVariablesAndRecipes() {
        let mk = """
        APP := Orchestrator
        CFLAGS ?= -O2
        .PHONY: install app clean
        install: app ## daily driver
        \tcp -R x y
        app: $(SRC)
        %.o: %.c
        $(BUILD)/x: y
        relaunch reopen: app
        # comment: not a target
        clean:
        """
        XCTAssertEqual(ProjectScripts.makeTargets(mk).map(\.name), ["install", "app", "relaunch", "reopen", "clean"])
        XCTAssertEqual(ProjectScripts.makeTargets(mk).first?.detail, "daily driver", "a ## help comment")
    }

    func testPackageJSONScriptsKeepFileOrderAndPickPackageManager() throws {
        let dir = try makeTempDir()
        try #"{"name":"x","scripts":{"build":"tsc","test":"vitest","deploy":"wrangler deploy"}}"#
            .write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        let found = ProjectScripts.detect(projectRoot: dir.path)
        XCTAssertEqual(found.map(\.command), ["pnpm run build", "pnpm test", "pnpm run deploy"])
        XCTAssertEqual(Set(found.map(\.source)), ["package.json"])
    }

    func testDetectGroupsBySourceAndDedupes() throws {
        let dir = try makeTempDir()
        try "install: app\napp:\n".write(to: dir.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        try "// swift-tools-version: 6.0".write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "module x".write(to: dir.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("fastlane"), withIntermediateDirectories: true)
        try "platform :ios do\n  lane :beta do\n  end\n  private_lane :hidden do\n  end\nend\n"
            .write(to: dir.appendingPathComponent("fastlane/Fastfile"), atomically: true, encoding: .utf8)
        let found = ProjectScripts.detect(projectRoot: dir.path)
        XCTAssertEqual(found.prefix(2).map(\.command), ["make install", "make app"])
        XCTAssertTrue(found.contains(ProjectScript(source: "Swift Package", name: "build", command: "swift build")))
        XCTAssertTrue(found.contains { $0.source == "Go" && $0.command == "go test ./..." })
        XCTAssertEqual(found.filter { $0.source == "Fastlane" }.map(\.name), ["beta"])
        XCTAssertEqual(found.count, Set(found.map(\.command)).count)
    }

    func testXcodeSharedSchemesAndAndroidGradle() throws {
        let dir = try makeTempDir()
        let schemes = dir.appendingPathComponent("ios/App.xcworkspace/xcshareddata/xcschemes")
        try FileManager.default.createDirectory(at: schemes, withIntermediateDirectories: true)
        try "".write(to: schemes.appendingPathComponent("App.xcscheme"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("android"), withIntermediateDirectories: true)
        try "".write(to: dir.appendingPathComponent("android/gradlew"), atomically: true, encoding: .utf8)
        let found = ProjectScripts.detect(projectRoot: dir.path)
        XCTAssertTrue(found.contains { $0.command == "cd ios && xcodebuild -workspace App.xcworkspace -scheme App build" })
        XCTAssertTrue(found.contains { $0.command == "cd android && ./gradlew assembleRelease" })
    }

    func testJustTaskfileAndRakeParsers() {
        XCTAssertEqual(ProjectScripts.justRecipes("set shell := [\"bash\"]\nbuild:\n  cargo build\n_private:\n@deploy env:\n  echo\nalias b := build\n").map(\.name), ["build", "deploy"])
        XCTAssertEqual(ProjectScripts.taskfileTasks("version: '3'\ntasks:\n  build:\n    cmds:\n      - go build\n  \"test\":\n    cmds: []\nvars:\n  X: 1\n").map(\.name), ["build", "test"])
        XCTAssertEqual(ProjectScripts.rakeTasks("task :default => [:test]\ntask 'deploy' do\nend\ndesc 'x'\ntask(:lint) do end\n").map(\.name), ["default", "deploy", "lint"])
    }

    func testDescriptionsComeFromTheFiles() {
        let mk = """
        # Build the app bundle
        build: deps
        \t@swift build -c release

        test:
        \tswift test
        debug: FLAGS = -O0
        """
        XCTAssertEqual(ProjectScripts.makeTargets(mk).map(\.name), ["build", "test"], "a target-specific variable isn't a target")
        XCTAssertEqual(ProjectScripts.makeTargets(mk).map(\.detail), ["Build the app bundle", "swift test"], "the comment above, else the first recipe line")

        let just = """
        # Compile everything
        build:
            cargo build

        @test filter="": build
            cargo test {{filter}}

        [private]
        helper:
            echo hi
        """
        XCTAssertEqual(ProjectScripts.justRecipes(just).map(\.name), ["build", "test"], "[private] hides one")
        XCTAssertEqual(ProjectScripts.justRecipes(just).map(\.detail), ["Compile everything", "cargo test {{filter}}"])

        let taskfile = """
        version: '3'
        tasks:
          build:
            desc: Build the binary
            cmds:
              - go build ./...
          lint: golangci-lint run
          "docs:serve":
            summary: Serve the docs
          setup:
            internal: true
        """
        XCTAssertEqual(ProjectScripts.taskfileTasks(taskfile).map(\.name), ["build", "lint", "docs:serve"], "internal tasks are left out")
        XCTAssertEqual(ProjectScripts.taskfileTasks(taskfile).map(\.detail), ["Build the binary", "golangci-lint run", "Serve the docs"])

        XCTAssertEqual(ProjectScripts.packageJSONScripts(json: #"{"scripts":{"build":"vite build","post":["a","b"]}}"#).map(\.detail), ["vite build", "a && b"])
        XCTAssertEqual(ProjectScripts.rakeTasks("desc \"Run the specs\"\ntask :spec do\nend\ntask \"db:seed\" do; end\n").map(\.name), ["spec", "db:seed"])
        XCTAssertEqual(ProjectScripts.rakeTasks("desc \"Run the specs\"\ntask :spec do\nend\n").first?.detail, "Run the specs")
    }

    func testDenoMisePoeAndPDM() throws {
        let dir = try makeTempDir()
        try """
        {
          // dev server
          "tasks": { "dev": "deno run -A main.ts", /* x */ "url": "echo http://a" }
        }
        """.write(to: dir.appendingPathComponent("deno.jsonc"), atomically: true, encoding: .utf8)
        try """
        [tools]
        node = "22"

        [tasks.serve]
        description = "Start the dev server"
        run = "pnpm dev"

        [tasks."db:reset"]
        run = "rm -f dev.db"
        """.write(to: dir.appendingPathComponent("mise.toml"), atomically: true, encoding: .utf8)
        try """
        [project]
        name = "x"

        [tool.poe.tasks]
        test = "pytest -q"
        lint = { cmd = "ruff check .", help = "Lint" }

        [tool.poe.tasks.web]
        cmd = "uvicorn app:main"

        [tool.pdm.scripts]
        start = "python -m app"
        _hidden = "x"
        """.write(to: dir.appendingPathComponent("pyproject.toml"), atomically: true, encoding: .utf8)
        let found = ProjectScripts.detect(projectRoot: dir.path)
        XCTAssertEqual(found.filter { $0.source == "deno.jsonc" }.map(\.command), ["deno task dev", "deno task url"])
        XCTAssertEqual(found.filter { $0.source == "mise" }.map(\.command), ["mise run serve", "mise run db:reset"])
        XCTAssertEqual(found.first { $0.command == "mise run serve" }?.detail, "Start the dev server")
        XCTAssertEqual(found.filter { $0.source == "poe" }.map(\.command), ["poe test", "poe lint", "poe web"])
        XCTAssertEqual(found.first { $0.command == "poe lint" }?.detail, "ruff check .")
        XCTAssertEqual(found.filter { $0.source == "PDM" }.map(\.command), ["pdm run start"])
    }

    /// This repository's own Makefile: the documented commands are found.
    func testThisRepositorysMakefile() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        let make = Set(ProjectScripts.detect(projectRoot: root).filter { $0.source == "Makefile" }.map(\.name))
        for target in ["install", "build", "app", "test-app", "extension", "clean"] {
            XCTAssertTrue(make.contains(target), "make \(target)")
        }
    }
}
