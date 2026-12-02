import AppKit
import SwiftUI
import XCTest
@testable import OrchestratorSyntax

/// Navigation through a real `CodeEditor`: ⌘B on an import opens the file;
/// on a name with one declaration jumps there, on the declaration shows its
/// usages; ⌥⌘← / ⌥⌘→ (and ⌘[ / ⌘]) walk the history; ⌘-hover underlines the name.
@MainActor
final class EditorNavigatorTests: XCTestCase {
    private var root: String!
    private var opened: [EditorJump] = []

    override func setUpWithError() throws {
        root = ((NSTemporaryDirectory() as NSString).appendingPathComponent("editornav-\(UUID().uuidString)") as NSString).resolvingSymlinksInPath
        try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        try "export function pick(a: number) { return a; }\n".write(toFile: root + "/src/area.ts", atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func editor(_ text: String, path: String) -> (NSWindow, CodeTextView) {
        let root = self.root!
        let context = CodeNavigationContext(root: root, listFiles: { ["src/area.ts", "src/service.ts"] }, open: { [unowned self] in self.opened.append($0) })
        let view = NSHostingView(rootView: CodeEditor(text: .constant(text), language: .typescript, documentVersion: 1, fontSize: 13, navigation: context, filePath: path))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)
        func find(_ v: NSView) -> CodeTextView? { (v as? CodeTextView) ?? v.subviews.lazy.compactMap(find).first }
        let textView = find(view)!
        window.makeFirstResponder(textView)
        return (window, textView)
    }

    private func settle(until condition: () -> Bool, timeout: Double = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
    }

    func testCommandBOnAnImportOpensTheFile() {
        let text = "import { pick } from './area';\nconst x = pick(1);\n"
        let (window, textView) = editor(text, path: root + "/src/service.ts")
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: (text as NSString).range(of: "area").location + 1, length: 0))
        textView.navigateAtCaret(nil)
        settle { !opened.isEmpty }
        XCTAssertEqual(opened.first?.path, root + "/src/area.ts")
    }

    func testASingleDeclarationIsOpenedDirectlyAndBackReturns() {
        let text = "import { pick } from './area';\nconst x = pick(1);\n"
        let (window, textView) = editor(text, path: root + "/src/service.ts")
        defer { window.close() }
        let caret = (text as NSString).range(of: "pick(1)").location + 1
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        textView.navigateAtCaret(nil)
        settle { !opened.isEmpty }
        XCTAssertNil(textView.navigator.currentModel, "no popover for one declaration")
        XCTAssertEqual(opened.last?.path, root + "/src/area.ts")
        XCTAssertEqual(opened.last?.line, 1)
        XCTAssertEqual(opened.last?.utf16Column, 16)
        XCTAssertEqual(opened.last?.utf16Length, 4)

        // The host opened area.ts: the editor now shows it.
        textView.navigator.filePath = root + "/src/area.ts"
        textView.setSelectedRange(NSRange(location: 0, length: 0))

        // ⌥⌘← comes back to the caret the jump left from; ⌥⌘→ goes again.
        XCTAssertTrue(textView.performKeyEquivalent(with: arrow(123, in: window)))
        XCTAssertEqual(opened.last?.path, root + "/src/service.ts")
        XCTAssertEqual(opened.last?.line, 2)
        XCTAssertEqual(opened.last?.utf16Column, 11)
        textView.navigator.filePath = root + "/src/service.ts"
        XCTAssertTrue(textView.performKeyEquivalent(with: arrow(124, in: window)))
        XCTAssertEqual(opened.last?.path, root + "/src/area.ts", "forward returns to where Back left")
        XCTAssertEqual(opened.last?.line, 1)
        XCTAssertEqual(opened.count, 3)
    }

    func testOnTheDeclarationItselfTheUsagesShow() throws {
        let text = "export function local() { return 1; }\nconst a = local();\nconst b = local();\n"
        let (window, textView) = editor(text, path: root + "/src/service.ts")
        defer {
            textView.navigator.closePopover()
            window.close()
        }
        textView.setSelectedRange(NSRange(location: (text as NSString).range(of: "local").location + 1, length: 0))
        textView.navigateAtCaret(nil)
        settle {
            if case .result = textView.navigator.currentModel?.state { return true }
            return false
        }
        let shown = try XCTUnwrap(textView.navigator.currentModel)
        guard case .result(let result) = shown.state else { return XCTFail("\(shown.state)") }
        XCTAssertEqual(result.declarations.count, 1)
        XCTAssertEqual(result.usages.map(\.line), [2, 3])
        XCTAssertTrue(opened.isEmpty)
        // ↩ on the preselected row opens it and records Back.
        shown.openSelected()
        XCTAssertEqual(opened.last?.line, 1)
    }

    /// ⌥⌘ + ← (123) or → (124), as AppKit delivers it (arrows carry fn + numpad).
    private func arrow(_ keyCode: UInt16, in window: NSWindow) -> NSEvent {
        let char = String(UnicodeScalar(keyCode == 123 ? 0xF702 : 0xF703)!)
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option, .function, .numericPad],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: keyCode
        )!
    }

    func testThePopoverFitsItsLongestLineAndScrollsPastTheCap() {
        let long = "export const MozrestUpdateBookingStatusEnum = z.enum(MOZREST_BOOKING_STATUS).describe('the status a partner pushes');"
        let hit = NavigationHit(
            path: root + "/src/very/deep/folder/schemas.ts", relativePath: "src/very/deep/folder/schemas.ts", line: 21,
            utf16Column: 13, utf16Length: 30, preview: long, previewMatch: NSRange(location: 13, length: 30), kind: "variable", utf16Offset: 0
        )
        let result = NavigationResult(name: "MozrestUpdateBookingStatusEnum", declarations: [hit], usages: [], isLocal: false, truncated: false, filesSearched: 40, milliseconds: 12)
        let roomy = NavigationPopoverModel(state: .searching("x"), maxSize: CGSize(width: 3000, height: 2000))
        roomy.show(result)
        let previewWidth = (long as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width
        XCTAssertGreaterThanOrEqual(roomy.layout.previewWidth, previewWidth, "the whole line fits, no truncation")
        XCTAssertEqual(roomy.layout.size.width, roomy.layout.contentWidth, "the popover is as wide as its content")
        XCTAssertGreaterThan(roomy.layout.size.width, 660)

        let tight = NavigationPopoverModel(state: .searching("x"), maxSize: CGSize(width: 500, height: 60))
        tight.show(result)
        XCTAssertEqual(tight.layout.size, CGSize(width: 500, height: 60), "capped: the list scrolls both ways")
        XCTAssertEqual(tight.layout.contentWidth, roomy.layout.contentWidth)

        let scaled = NavigationPopoverModel(state: .searching("x"), scale: 1.5, maxSize: CGSize(width: 3000, height: 2000))
        scaled.show(result)
        XCTAssertGreaterThan(scaled.layout.size.width, roomy.layout.size.width * 1.3, "follows the text scale")
    }

    func testBackWithNoHistoryDoesNothing() {
        let (window, textView) = editor("const a = 1;\n", path: root + "/src/service.ts")
        defer { window.close() }
        textView.navigator.goBack()
        textView.navigator.goForward()
        XCTAssertTrue(opened.isEmpty)
    }

    func testHoverRangeIsTheNameOrThePath() {
        XCTAssertEqual(CodeNavigator.hoverRange(at: 8, in: "const value = BOOKING_STATUS.SEATED"), NSRange(location: 6, length: 5))
        let line = "import x from './a/b.ts';"
        XCTAssertEqual(CodeNavigator.hoverRange(at: 17, in: line), (line as NSString).range(of: "./a/b.ts"))
    }
}
