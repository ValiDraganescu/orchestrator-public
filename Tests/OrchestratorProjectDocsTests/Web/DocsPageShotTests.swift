import CoreGraphics
import ImageIO
import XCTest
@testable import OrchestratorProjectDocs

/// `docs_page_shot`: the argument checks (no WebKit), and real renders in a web view that is
/// in no window. Set `ORC_DOCS_SHOT_KEEP=<folder>` to keep the pictures and look at them;
/// `ORC_SKIP_WEBKIT_TESTS=1` skips the renders.
@MainActor
final class DocsPageShotTests: XCTestCase {
    private var root: URL!
    private var main: URL!
    private var docs: URL!
    private var temporary: URL!
    private let project = UUID()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orc-docs-shot-\(UUID().uuidString.prefix(8))")
            .resolvingSymlinksInPath()
        main = root.appendingPathComponent("main", isDirectory: true)
        docs = main.appendingPathComponent("project-docs", isDirectory: true)
        temporary = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try write("features/demo/design/01-screen.html", Self.screen)
        try write("features/demo/how-it-works.html", Self.screen)
        try write("features/demo/feature.md", "# Demo\n\n**Status**: Building\n\n## The `serve` key\n\nText with `code`.\n")
        try write("knowledge/glossary.md", "---\nsummary: Words.\narea: docs\n---\n# Glossary\n\n" +
                  (1...80).map { "## Term \($0)\n\nWhat term \($0) means, in a sentence long enough to wrap on a phone.\n" }.joined(separator: "\n"))
        try write("project.md", "# Project\n")
        try write("notes.txt", "not a page")
        try write("features/demo/.hidden.html", "<p>hidden</p>")
        try "secret".write(to: main.appendingPathComponent("outside.html"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ text: String) throws {
        let file = docs.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func plan(_ path: String, width: Int? = nil, theme: String? = nil, fullPage: Bool? = nil,
                      output: String? = nil) throws -> DocsPageShotPlan {
        try DocsPageShotPlan.make(projectID: project, mainCheckout: main, docs: docs, path: path, width: width, theme: theme,
                                  fullPage: fullPage, output: output, temporary: temporary)
    }

    private func refusal(_ path: String, width: Int? = nil, theme: String? = nil, output: String? = nil) -> DocsPageShotError? {
        do {
            _ = try plan(path, width: width, theme: theme, output: output)
            XCTFail("\(path) \(output ?? "") should have been refused")
            return nil
        } catch {
            return error as? DocsPageShotError
        }
    }

    // MARK: - Arguments

    func testDefaults() throws {
        let screen = try plan("features/demo/design/01-screen.html")
        XCTAssertEqual(screen.width, 1440)
        XCTAssertEqual(screen.theme, "light")
        XCTAssertTrue(screen.fullPage)
        XCTAssertFalse(screen.isMarkdown)
        XCTAssertEqual(screen.output.path, docs.appendingPathComponent("features/demo/shots/01-screen-1440-light.png").path)
        XCTAssertEqual(screen.url.path, "/project-docs/features/demo/design/01-screen.html")
        XCTAssertEqual(screen.viewportHeight, 900)

        let phone = try plan("features/demo/how-it-works.html", width: 390, theme: "DARK", fullPage: false)
        XCTAssertEqual(phone.output.lastPathComponent, "how-it-works-390-dark.png")
        XCTAssertEqual(phone.theme, "dark")
        XCTAssertFalse(phone.fullPage)
        XCTAssertEqual(phone.viewportHeight, 844)

        // A page outside a feature folder goes to the temporary folder.
        let document = try plan("knowledge/glossary.md", width: 1280)
        XCTAssertTrue(document.isMarkdown)
        XCTAssertEqual(document.output.path, temporary.appendingPathComponent("orc-docs-shots")
            .appendingPathComponent(String(project.uuidString.prefix(8)).lowercased()).appendingPathComponent("glossary-1280-light.png").path)
    }

    func testThePathStaysInTheDocsFolder() {
        for path in ["../outside.html", "features/../../outside.html", "/etc/hosts.html", "features/demo/.hidden.html",
                     ".git/config.html", "features\\demo\\design\\01-screen.html", ""] {
            XCTAssertEqual(refusal(path), .badPath(path), path)
        }
        XCTAssertEqual(refusal("notes.txt"), .notAPage("notes.txt"))
        XCTAssertEqual(refusal("features/demo/shots/x.png"), .notAPage("features/demo/shots/x.png"))
        XCTAssertEqual(refusal("features/demo/design/02-none.html"), .missing("features/demo/design/02-none.html"))
        XCTAssertEqual(refusal("features/demo"), .notAPage("features/demo"))
    }

    func testASymlinkOutOfTheDocsFolderIsNotAPage() throws {
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("features/demo/design/09-link.html"),
                                                   withDestinationURL: main.appendingPathComponent("outside.html"))
        XCTAssertEqual(refusal("features/demo/design/09-link.html"), .badPath("features/demo/design/09-link.html"))
    }

    func testWidthAndTheme() throws {
        XCTAssertEqual(refusal("project.md", width: 319), .badWidth(319))
        XCTAssertEqual(refusal("project.md", width: 2561), .badWidth(2561))
        XCTAssertEqual(try plan("project.md", width: 320).width, 320)
        XCTAssertEqual(try plan("project.md", width: 2560).width, 2560)
        XCTAssertEqual(refusal("project.md", theme: "system"), .badTheme("system"))
    }

    func testTheOutputStaysInTheDocsOrATemporaryFolder() throws {
        let page = "features/demo/design/01-screen.html"
        XCTAssertEqual(try plan(page, output: "features/demo/shots/before-screen.png").output.path,
                       docs.appendingPathComponent("features/demo/shots/before-screen.png").path)
        let scratch = temporary.appendingPathComponent("deep/er/shot.png")
        XCTAssertEqual(try plan(page, output: scratch.path).output.path, scratch.path)
        XCTAssertNoThrow(try plan(page, output: "/tmp/orc-docs-shot-test/x.png"))

        func bad(_ output: String, _ line: UInt = #line) {
            guard case .badOutput = refusal(page, output: output) else { return XCTFail("\(output) should be refused", line: line) }
        }
        bad("/usr/local/shot.png")
        bad(NSHomeDirectory() + "/Desktop/shot.png")
        bad("../shot.png")
        bad("features/demo/shots/../../../../shot.png")
        bad("features/demo/shots/shot.jpg")
        bad("features/demo/shots/shot")
        bad(".git/shot.png")
        bad("features/demo/.shots/shot.png")
        // A folder link that leads out of the docs folder.
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("features/demo/out"),
                                                   withDestinationURL: URL(fileURLWithPath: "/usr/share", isDirectory: true))
        bad("features/demo/out/shot.png")
        // And one that leads nowhere yet.
        try FileManager.default.createSymbolicLink(atPath: docs.appendingPathComponent("features/demo/later").path,
                                                   withDestinationPath: NSHomeDirectory() + "/orc-no-such-folder")
        bad("features/demo/later/shot.png")
    }

    // MARK: - Renders

    private struct Picture {
        let width: Int
        let height: Int
        /// Mean brightness, 0…1.
        let brightness: Double
        /// How many different colours a coarse sample of the pixels has.
        let colours: Int
    }

    private func picture(_ file: URL) throws -> Picture {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil), "no PNG at \(file.path)")
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var sum = 0.0
        var seen: Set<UInt32> = []
        var samples = 0
        for y in stride(from: 0, to: height, by: 3) {
            for x in stride(from: 0, to: width, by: 3) {
                let i = (y * width + x) * 4
                sum += (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255
                seen.insert(UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]))
                samples += 1
            }
        }
        return Picture(width: width, height: height, brightness: sum / Double(max(samples, 1)), colours: seen.count)
    }

    private func keep(_ file: URL) {
        guard let folder = ProcessInfo.processInfo.environment["ORC_DOCS_SHOT_KEEP"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let copy = URL(fileURLWithPath: folder).appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: copy)
        try? FileManager.default.copyItem(at: file, to: copy)
    }

    private func skipWithoutWebKit() throws {
        if ProcessInfo.processInfo.environment["ORC_SKIP_WEBKIT_TESTS"] != nil { throw XCTSkip("ORC_SKIP_WEBKIT_TESTS is set") }
    }

    func testADesignScreenIsShotStyledLightAndDark() async throws {
        try skipWithoutWebKit()
        let shooter = DocsPageShooter()
        let wide = try await shooter.shoot(try plan("features/demo/design/01-screen.html"))
        let phone = try await shooter.shoot(try plan("features/demo/design/01-screen.html", width: 390, theme: "dark"))
        keep(wide.file)
        keep(phone.file)

        XCTAssertEqual(wide.file.path, docs.appendingPathComponent("features/demo/shots/01-screen-1440-light.png").path)
        XCTAssertEqual(wide.width, 1440)
        XCTAssertEqual(wide.theme, "light")
        XCTAssertFalse(wide.cut)
        XCTAssertTrue(wide.settled)
        let light = try picture(wide.file)
        XCTAssertEqual(light.width, 1440)
        XCTAssertEqual(light.height, wide.height)
        XCTAssertGreaterThanOrEqual(light.height, 900)
        XCTAssertGreaterThan(light.colours, 8, "the picture is not blank")

        XCTAssertEqual(phone.width, 390)
        XCTAssertEqual(phone.theme, "dark")
        let dark = try picture(phone.file)
        XCTAssertEqual(dark.width, 390)
        XCTAssertGreaterThanOrEqual(dark.height, 844)
        XCTAssertGreaterThan(dark.colours, 8, "the picture is not blank")
        // The bundled tokens reached the page: light is a light surface, dark a dark one.
        XCTAssertGreaterThan(light.brightness, 0.7, "light: \(light.brightness)")
        XCTAssertLessThan(dark.brightness, 0.35, "dark: \(dark.brightness)")
    }

    func testAMarkdownPageIsShotWholeAndAFirstScreenOnly() async throws {
        try skipWithoutWebKit()
        let shooter = DocsPageShooter()
        let whole = try await shooter.shoot(try plan("knowledge/glossary.md", width: 390, theme: "dark"))
        keep(whole.file)
        let tall = try picture(whole.file)
        XCTAssertEqual(tall.width, 390)
        XCTAssertGreaterThan(tall.height, 3000, "eighty headings are taller than one screen")
        XCTAssertEqual(tall.height, whole.height)
        XCTAssertFalse(whole.cut)
        XCTAssertLessThan(tall.brightness, 0.35)

        let first = try await shooter.shoot(try plan("knowledge/glossary.md", width: 390, fullPage: false,
                                                     output: temporary.appendingPathComponent("first.png").path))
        XCTAssertEqual(first.height, 844)
        XCTAssertEqual(try picture(first.file).height, 844)
        XCTAssertGreaterThan(first.pageHeight, 3000)
    }

    func testAVeryLongPageIsCut() async throws {
        try skipWithoutWebKit()
        try write("features/demo/long.html", "<!doctype html><html><body style=\"margin:0\"><div style=\"height:20000px;background:linear-gradient(#fff,#000)\"></div></body></html>")
        let shot = try await DocsPageShooter().shoot(try plan("features/demo/long.html", width: 320))
        XCTAssertTrue(shot.cut)
        XCTAssertEqual(shot.height, DocsPageShotPlan.maxHeight)
        XCTAssertEqual(shot.pageHeight, 20000)
        XCTAssertEqual(try picture(shot.file).height, DocsPageShotPlan.maxHeight)
    }

    func testAPageThatNeverFinishesTimesOut() async throws {
        try skipWithoutWebKit()
        try write("features/demo/stuck.html", "<!doctype html><html><body><p>Before</p><script>while (true) {}</script></body></html>")
        let started = Date()
        do {
            _ = try await DocsPageShooter().shoot(try plan("features/demo/stuck.html"), timeout: 2)
            XCTFail("a page that never finishes should time out")
        } catch let error as DocsPageShotError {
            guard case .timedOut = error else { return XCTFail("\(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: docs.appendingPathComponent("features/demo/shots/stuck-1440-light.png").path))
    }

    func testRendersOfOneProjectRunOneAtATime() async throws {
        try skipWithoutWebKit()
        let shooter = DocsPageShooter()
        let plans = try [1440, 1280, 390].map { try plan("features/demo/how-it-works.html", width: $0) }
        async let a = shooter.shoot(plans[0])
        async let b = shooter.shoot(plans[1])
        async let c = shooter.shoot(plans[2])
        let widths = try await [a, b, c].map(\.width)
        XCTAssertEqual(widths, [1440, 1280, 390])
        for plan in plans { XCTAssertEqual(try picture(plan.output).width, plan.width) }
    }

    private static let screen = """
    <!doctype html>
    <html lang="en" data-theme="system" data-surface="admin">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Demo: screen</title>
    <link rel="stylesheet" href="../../../app/tokens.css">
    <link rel="stylesheet" href="../../../app/page.css">
    </head>
    <body>
    <main class="wrap">
      <div class="card"><div class="card-h"><h3>Visitors</h3><span class="new">NEW</span></div>
        <p class="muted">Last 30 days, compared with the 30 days before.</p>
        <table><thead><tr><th>Page</th><th>Views</th></tr></thead>
        <tbody><tr><td>/pricing</td><td>12,480</td></tr><tr><td>/a-very-long-path/that-keeps-going/and-going</td><td>9</td></tr></tbody></table>
      </div>
    </main>
    </body>
    </html>
    """
}
