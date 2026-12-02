import XCTest
@testable import OrchestratorCore

final class ProjectIconLocatorTests: XCTestCase {
    private var root: String!

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("icon-locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func write(_ relative: String, _ contents: String = "x") {
        let path = (root as NSString).appendingPathComponent(relative)
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data(contents.utf8))
    }

    private func located() -> String? {
        ProjectIconLocator.locate(in: root).map { String($0.dropFirst(root.count + 1)) }
    }

    func testNoIcon() {
        write("README.md")
        XCTAssertNil(located())
    }

    func testOverrideWins() {
        write("public/favicon.svg")
        write("App/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
        write(".orchestrator/icon.png")
        XCTAssertEqual(located(), ".orchestrator/icon.png")
    }

    func testAppIconSetPicksLargestFromContentsJSON() {
        write("App/Assets.xcassets/AppIcon.appiconset/Contents.json", """
        {"images":[{"filename":"small.png","size":"16x16","scale":"1x"},
                   {"filename":"big.png","size":"512x512","scale":"2x"},
                   {"size":"1024x1024","scale":"1x"}]}
        """)
        write("App/Assets.xcassets/AppIcon.appiconset/small.png")
        write("App/Assets.xcassets/AppIcon.appiconset/big.png")
        write("web/public/favicon.svg")
        XCTAssertEqual(located(), "App/Assets.xcassets/AppIcon.appiconset/big.png")
    }

    func testIcnsBeatsWebFavicon() {
        write("Resources/App.icns")
        write("extension/manifest.json", #"{"icons":{"16":"icons/i16.png","128":"icons/i128.png"}}"#)
        write("extension/icons/i128.png")
        XCTAssertEqual(located(), "Resources/App.icns")
    }

    func testAndroidPlaystoreIcon() {
        write("app/src/main/ic_launcher-playstore.png")
        write("app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")
        XCTAssertEqual(located(), "app/src/main/ic_launcher-playstore.png")
    }

    func testAndroidDensestMipmap() {
        write("app/src/main/res/mipmap-hdpi/ic_launcher.png")
        write("app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")
        XCTAssertEqual(located(), "app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")
    }

    func testWebManifestLargestIcon() {
        write("apps/web/public/manifest.json", #"{"icons":[{"src":"ios/180.png","sizes":"180x180"},{"src":"/ios/512.png","sizes":"512x512"}]}"#)
        write("apps/web/public/ios/180.png")
        write("apps/web/public/ios/512.png")
        XCTAssertEqual(located(), "apps/web/public/ios/512.png")
    }

    func testIndexHTMLLinkedIconInPublic() {
        write("index.html", #"<html><head><link rel="icon" type="image/svg+xml" href="/brand.svg" /></head></html>"#)
        write("public/brand.svg")
        XCTAssertEqual(located(), "public/brand.svg")
    }

    func testWebNamesRanking() {
        write("public/favicon.ico")
        write("public/favicon.svg")
        write("public/apple-touch-icon.png")
        XCTAssertEqual(located(), "public/apple-touch-icon.png")
    }

    func testRootLevelIconBeatsNestedFavicons() {
        write("icon.png")
        write("CMS/public/icon-512.png")
        XCTAssertEqual(located(), "icon.png")
    }

    func testPlaceholdersSkipped() {
        write("public/vite.svg")
        write("public/next.svg")
        write("src/assets/react.svg")
        XCTAssertNil(located())
    }

    func testIgnoredAndIncidentalDirectories() {
        write("node_modules/pkg/public/favicon.svg")
        write("dist/favicon.svg")
        write(".next/static/favicon.svg")
        write("repo-worktrees/feature/public/favicon.svg")
        XCTAssertNil(located())
        write("research/site/assets/logo.svg")
        write("app/public/favicon.png")
        XCTAssertEqual(located(), "app/public/favicon.png")
    }

    func testGenericNamesOutsideWebFoldersIgnored() {
        write("art/models/scorpion/icon.png")
        write("scripts/logo.png")
        XCTAssertNil(located())
    }

}

extension ProjectIconLocatorTests {
    func testManifestSkipsSplashAndNonSquare() {
        write("public/manifest.json", #"{"icons":[{"src":"w/Splash.png","sizes":"2480x1200"},{"src":"w/Wide.png","sizes":"1240x600"},{"src":"i/192.png","sizes":"192x192"}]}"#)
        write("public/w/Splash.png")
        write("public/w/Wide.png")
        write("public/i/192.png")
        XCTAssertEqual(located(), "public/i/192.png")
    }

    func testHTMLLinksOnlyFromEntryPages() {
        write("public/game/index.html", #"<link rel="icon" href="game.ico">"#)
        write("public/game/game.ico")
        write("reports/runs/1/html/trace/index.html", #"<link rel="icon" href="x.svg">"#)
        write("reports/runs/1/html/trace/x.svg")
        XCTAssertNil(located())
    }

    func testHTMLLinkedPlaceholderSkipped() {
        write("frontend/index.html", #"<link rel="icon" type="image/svg+xml" href="/vite.svg" />"#)
        write("frontend/public/vite.svg")
        XCTAssertNil(located())
    }
}
