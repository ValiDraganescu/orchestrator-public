import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at Library ▸ Features: the real page in a window kept off screen, driven
/// through its navigation, its pages' scripts and its buttons, with screenshots in light and dark.
///
/// Opt-in. It needs a throwaway repository whose `main` tracks a copy of real docs (never a
/// real project: it migrates, comments and creates a feature):
///
///     ORC_DOCS_SHOTS_FEATURES=<repo whose main tracks docs/> ORC_DOCS_SHOTS_OUT=<folder for the PNGs> \
///     ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest swift test --filter FeaturesRenderCheck
///
/// Optional: `ORC_DOCS_SHOTS_COMMENTED` (a feature with a `comments.json`; default `external-users`).
@MainActor
final class FeaturesRenderCheck: XCTestCase {
    func testRendersTheFeaturesPage() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["ORC_DOCS_SHOTS_OUT"], let path = environment["ORC_DOCS_SHOTS_FEATURES"] else {
            throw XCTSkip("set ORC_DOCS_SHOTS_OUT and ORC_DOCS_SHOTS_FEATURES")
        }
        let featureID = environment["ORC_DOCS_SHOTS_COMMENTED"] ?? "external-users"
        let stage = try RenderStage(output: URL(fileURLWithPath: out, isDirectory: true), reportName: "features-report.txt")
        defer { stage.finish() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-features-render-\(UUID().uuidString.prefix(8))")
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), refreshesOnActivate: false)
        let project = RootProject(cwd: path, customTitle: "features", defaultBranch: "main")
        project.refreshIsGitRepo()
        if await store.refreshNow(DocsProject(project)) == .legacyFolderOnMain { await store.migrate(DocsProject(project)) }
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: project.id), "the docs are ready")
        store.dismissMigration(project.id)
        try "---\ntokens: shared/design/tokens.css\nserve: [shared/design]\n---\n# Project\n"
            .write(to: docs.appendingPathComponent(DocsProfile.fileName), atomically: true, encoding: .utf8)

        // The copy's real comments: two of them open again, so the panel and the pages have open ones.
        let comments = CommentStore(docs: docs)
        let real = try comments.list(feature: featureID)
        let threaded = try XCTUnwrap(real.max { $0.replies.count < $1.replies.count }, "\(featureID) has comments")
        try comments.reopen(feature: featureID, id: threaded.id)
        stage.note("\(featureID): \(real.count) comments in the copy's comments.json; reopened \(threaded.id) (\(threaded.replies.count) replies, \(threaded.anchor.tab ?? "-"))")

        // An agent that claimed the feature, and a delivery that records what it would send.
        let agent = UUID()
        let owners = FeatureOwners(directory: scratch.appendingPathComponent("owners"))
        owners.set(feature: featureID, session: agent, project: project.id)
        let sent = Sent()
        let services = FeaturesServices(
            delivery: CommentDelivery(owners: owners) { _, _, text in sent.texts.append(text); return true },
            agentName: { $0 == agent ? "Supervisor · external users" : nil })
        let navigation = store.navigation(for: project.id)
        func show() {
            stage.show(
                ProjectDocsGate(project: project, page: .features, onShow: { _ in }) { FeaturesPage(project: project, docs: $0) }
                    .environment(\.featuresServices, services)
                    .background(Color(nsColor: .windowBackgroundColor), in: Rectangle())
                    .environmentObject(store))
        }
        show()
        await stage.settle()

        // MARK: The list, filtered

        navigation.featureQuery = "analytics"
        await stage.settle()
        await stage.shots("f01-list-filtered")
        navigation.featureQuery = ""
        navigation.showsDoneFeatures = false
        await stage.settle()
        await stage.shots("f02-list-done-hidden")
        navigation.showsDoneFeatures = true

        // MARK: Each kind of tab

        navigation.featureID = featureID
        let tabs = try FeatureCatalog(docs: docs).tabs(of: featureID)
        navigation.pick(tab: "info", of: featureID)
        await stage.settle()
        await stage.shots("f03-tab-feature-information")

        navigation.pick(tab: "design", of: featureID)
        await stage.settle()
        await stage.shots("f04-tab-design-fit")
        navigation.designWidth = .phone
        navigation.pageTheme = .dark
        await stage.settle()
        let phone = await stage.js("window.innerWidth + ':' + document.documentElement.getAttribute('data-theme')") as? String
        XCTAssertEqual(phone, "390:dark", "the width and theme controls reach the design screen")
        await stage.shot("f05-tab-design-390-dark-page-light-window", appearance: .aqua)
        navigation.designWidth = .fill
        navigation.pageTheme = .system

        navigation.pick(tab: "how", of: featureID)
        await stage.settle()
        await stage.shots("f06-tab-how-it-works")

        navigation.pick(tab: "tasks", of: featureID)
        await stage.settle()
        await stage.shots("f07-tab-tasks")

        if let extra = tabs.first(where: { $0.kind == .extra }) {
            navigation.pick(tab: extra.id, of: featureID)
            await stage.settle()
            await stage.shots("f08-tab-extra-\(extra.id)")
        }

        // A tab whose file is missing names the file.
        try FeatureCatalog(docs: docs).create(feature: "render-check", title: "Render check")
        try FileManager.default.removeItem(at: docs.appendingPathComponent("features/render-check/security.md"))
        navigation.featureID = "render-check"
        navigation.pick(tab: "security", of: "render-check")
        await stage.settle()
        await stage.shots("f09-tab-missing-file")
        navigation.featureID = featureID

        // MARK: Resolved issues: the threads, and a link that lands on one

        navigation.pick(tab: "issues", of: featureID)
        await stage.settle()
        await stage.shots("f10-resolved-issues-thread")
        let threads = try FeatureCatalog(docs: docs).threads(of: featureID)
        let target = try XCTUnwrap(threads.last, "\(featureID) has threads")
        let url = try XCTUnwrap(store.pageURL(projectID: project.id, docsPath: "features/\(featureID)/resolved-issues.md", anchor: target.id))
        XCTAssertEqual(ProjectDocsLinks.route(try XCTUnwrap(DocsPageURL.parse(url)), store: store), .features)
        await stage.settle()
        let landed = await stage.js("(function(){var h=document.querySelector('.md h2'); return h ? h.id : '';})()") as? String
        XCTAssertEqual(landed, target.id, "resolved-issues.md#\(target.id) shows that thread")
        stage.note("resolved issues: \(threads.count) threads; a link to #\(target.id) landed on the thread whose heading id is \(landed ?? "-")")
        await stage.shot("f11-resolved-issues-deep-link-light", appearance: .aqua)

        // MARK: Comment mode: an element outlined, the composer open

        navigation.pick(tab: threaded.anchor.tab ?? "decisions", of: featureID)
        await stage.settle()
        let resolvable = real.filter { $0.anchor.tab == threaded.anchor.tab }
        var found = 0
        for comment in resolvable {
            let anchor: [String: Any] = ["tab": comment.anchor.tab ?? "", "heading": comment.anchor.heading ?? "", "text": comment.anchor.text ?? ""]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: anchor), as: UTF8.self)
            if (await stage.js("!!__orcComments.findExact(\(json))") as? Bool) == true { found += 1 }
        }
        stage.note("anchors written by the Node app on \(threaded.anchor.tab ?? "-"): \(found) of \(resolvable.count) still match their text in the native page (the rest were rewritten since; they fall back to their heading)")
        XCTAssertGreaterThan(found, 0, "the Node app's anchors resolve in the native page")
        let marked = await stage.js("__orcComments.marks().join(' ')") as? String
        XCTAssertEqual(marked, threaded.id, "the open comment's element carries a marker")

        navigation.commentMode = true
        await stage.settle()
        let opened = await stage.js("""
        (function () {
          var el = document.querySelectorAll('.md h2')[1].nextElementSibling.querySelector('li');
          el.scrollIntoView({ block: 'center' });
          var r = el.getBoundingClientRect(), o = { bubbles: true, cancelable: true, clientX: r.left + 80, clientY: r.top + 8 };
          el.dispatchEvent(new MouseEvent('mousemove', o));
          el.dispatchEvent(new MouseEvent('click', o));
          __orcComments.shadow.querySelector('textarea').value = 'Is this still the plan after the spike?';
          return __orcComments.boxOpen() && el.classList.contains('fm-hover');
        })()
        """) as? Bool
        XCTAssertEqual(opened, true, "a click in comment mode outlines the element and opens the composer")
        await stage.shots("f12-comment-mode-composer-markdown")

        // Saving goes to comments.json and to the owner agent; the panel opens.
        _ = await stage.js("__orcComments.shadow.querySelector('button.primary').click()")
        await stage.wait("the comment is saved") { ((try? comments.list(feature: featureID).count) ?? 0) == real.count + 1 }
        await stage.wait("the comment is delivered") { sent.texts.count == 1 }
        await stage.wait("saving opens the panel") { navigation.showsComments }
        let added = try XCTUnwrap(try comments.list(feature: featureID).last)
        stage.note("saved \(added.id): \(added.anchor.label ?? "-") | heading \(added.anchor.heading ?? "-") | delivered: \(sent.texts.first?.components(separatedBy: "\n").first ?? "-")")
        await stage.settle()
        let closed = await stage.js("!__orcComments.boxOpen()") as? Bool
        XCTAssertEqual(closed, true, "the composer closes once saved")
        await stage.shot("f13-comment-saved-sent-to-agent-light", appearance: .aqua)

        // The same on a design screen: any element. First, a comment the Node app left on a
        // screen, found again by its selector (some point at a state the screen no longer opens on).
        navigation.showsComments = false
        navigation.pick(tab: "design", of: featureID)
        var onScreen: DocComment?
        var screenFound = 0
        let screenComments = real.filter { $0.anchor.tab == "design" && $0.anchor.selector != nil }
        for comment in screenComments {
            navigation.designScreens[featureID] = comment.anchor.screen
            await stage.settle()
            let anchor: [String: Any] = ["tab": "design", "screen": comment.anchor.screen ?? "", "selector": comment.anchor.selector ?? "", "text": comment.anchor.text ?? ""]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: anchor), as: UTF8.self)
            if (await stage.js("!!__orcComments.findExact(\(json))") as? Bool) == true {
                screenFound += 1
                onScreen = comment
            }
        }
        stage.note("anchors written by the Node app on design screens: \(screenFound) of \(screenComments.count) resolve in the native page")
        let screenComment = try XCTUnwrap(onScreen, "a design-screen comment of the Node app resolves")
        try comments.reopen(feature: featureID, id: screenComment.id)
        navigation.designScreens[featureID] = screenComment.anchor.screen
        await stage.settle()
        await stage.waitJS("the reopened comment's element carries a marker", "__orcComments.marks().join(' ') === '\(screenComment.id)'")
        let screenOpened = await stage.js("""
        (function () {
          var el = document.querySelector('button, h1, h2, label');
          var r = el.getBoundingClientRect(), o = { bubbles: true, cancelable: true, clientX: r.left + 6, clientY: r.top + 6 };
          el.dispatchEvent(new MouseEvent('mousemove', o));
          el.dispatchEvent(new MouseEvent('click', o));
          __orcComments.shadow.querySelector('textarea').value = 'Make this the primary action.';
          return __orcComments.boxOpen() ? __orcComments.shadow.querySelector('.where').textContent : '';
        })()
        """) as? String ?? ""
        XCTAssertTrue(screenOpened.hasPrefix("Design › "), "the composer names the screen and the element (\(screenOpened))")
        stage.note("design screen \(screenComment.anchor.screen ?? "-"): composer on \(screenOpened); marker for \(screenComment.id)")
        await stage.shots("f14-comment-mode-composer-design")
        _ = await stage.js("__orcComments.closeBox()")
        navigation.commentMode = false

        // MARK: The Comments panel, and a comment clicked

        navigation.showsComments = true
        navigation.showsResolvedComments = true
        navigation.pick(tab: "info", of: featureID)
        await stage.settle()
        await stage.shots("f15-comments-panel-thread-of-replies")

        for (name, appearance) in [("f16-comment-clicked-anchor-flashed-light", NSAppearance.Name.aqua),
                                   ("f16-comment-clicked-anchor-flashed-dark", .darkAqua)] {
            navigation.pick(tab: "info", of: featureID)
            await stage.settle()
            // What a click on the comment's line in the panel does (`FeaturesModel.show`).
            navigation.commentToShow = threaded.id
            await stage.wait("clicking a comment switches to its tab") { navigation.tab(of: featureID) == threaded.anchor.tab }
            await stage.waitJS("the comment's anchor is flashed", "!!document.querySelector('.fm-flash')")
            let visible = await stage.js("(function(){var r=document.querySelector('.fm-flash').getBoundingClientRect(); return r.top >= 0 && r.top < window.innerHeight;})()") as? Bool
            XCTAssertEqual(visible, true, "the flashed element is scrolled into view")
            await stage.quickShot(name, appearance: appearance)
        }

        // An agent's answer on disk reaches the panel and the page.
        try comments.reply(feature: featureID, id: threaded.id, text: "Settled in D18; closing this.", resolve: true)
        await stage.waitJS("an agent's resolve removes the marker", "__orcComments.marks().indexOf('\(threaded.id)') < 0")
        stage.note("live update: docs_comment_reply with resolve on \(threaded.id) removed its marker from the open page")
        try comments.reopen(feature: featureID, id: threaded.id)

        // MARK: Narrow panes

        for width in [900, 640, 480] {
            stage.size = NSSize(width: CGFloat(width), height: 760)
            navigation.showsComments = false
            navigation.pick(tab: "issues", of: featureID)
            show()
            await stage.settle()
            await stage.shots("f17-\(width)pt-resolved-issues")
            navigation.showsComments = true
            await stage.settle()
            await stage.shots("f18-\(width)pt-comments-panel-open")
            navigation.showsComments = false
            navigation.pick(tab: "design", of: featureID)
            await stage.settle()
            await stage.shot("f19-\(width)pt-design-light", appearance: .aqua)
        }
        navigation.showsFeatureList = true
        await stage.settle()
        await stage.shot("f20-480pt-feature-list-open-light", appearance: .aqua)
    }
}

@MainActor
private final class Sent {
    var texts: [String] = []
}
