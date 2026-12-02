import UIKit
import XCTest

/// Remote control for the paired iPhone, driven from the Mac (dev tool):
/// `Tools/remote.sh` drops commands into this runner's container; this UI
/// test runs them (tap / swipe / type / launch / home / tree / shot) and
/// posts back a screenshot (in points) or text. Run with
/// `xcodebuild test -scheme OrchestratorRemote -destination id=<udid>`
/// while the phone is unlocked.
final class RemoteControl: XCTestCase {
    private var current = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testRemote() throws {
        executionTimeAllowance = 3 * 3600
        let deadline = Date().addingTimeInterval(3 * 3600)
        while Date() < deadline {
            guard let command = fetch() else { Thread.sleep(forTimeInterval: 0.25); continue }
            let op = command["op"] as? String ?? ""
            if op == "quit" { reply(text: "bye"); return }
            var text: String?
            switch op {
            case "tap":
                point(command).tap()
            case "longpress":
                point(command).press(forDuration: command["duration"] as? Double ?? 1.0)
            case "swipe":
                let from = point(command)
                let to = point(["x": command["x2"] as Any, "y": command["y2"] as Any])
                from.press(forDuration: 0.05, thenDragTo: to)
            case "type":
                current.typeText(command["text"] as? String ?? "")
            case "launch":
                current = XCUIApplication(bundleIdentifier: command["bundle"] as? String ?? "com.apple.springboard")
                current.activate()
            case "app":
                current = XCUIApplication(bundleIdentifier: command["bundle"] as? String ?? "com.apple.springboard")
            case "home":
                XCUIDevice.shared.press(.home)
                current = springboard
            case "lock":
                XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            case "tree":
                text = current.debugDescription
            case "taplabel":
                let label = command["label"] as? String ?? ""
                let match = current.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
                    .allElementsBoundByIndex.first { $0.isHittable }
                if let match { match.tap() } else { text = "no hittable element labelled \(label)" }
            case "wait":
                Thread.sleep(forTimeInterval: command["seconds"] as? Double ?? 1)
            default:
                break
            }
            Thread.sleep(forTimeInterval: command["settle"] as? Double ?? 0.8)
            if let text { reply(text: text) } else { reply(image: screenshot()) }
        }
    }

    private func point(_ c: [String: Any]) -> XCUICoordinate {
        let x = (c["x"] as? Double) ?? Double(c["x"] as? Int ?? 0)
        let y = (c["y"] as? Double) ?? Double(c["y"] as? Int ?? 0)
        return springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func screenshot() -> Data {
        let image = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        return small.jpegData(compressionQuality: 0.7) ?? Data()
    }

    // MARK: - Transport
    //
    // Files in the runner's Documents folder, copied by `devicectl device
    // copy` over the developer connection (no Wi-Fi, no Local Network
    // permission, which iOS never offers a test runner): the Mac writes
    // `cmd-<n>.json`, the runner answers `res-<n>.jpg` or `res-<n>.txt`.

    private let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var sequence = ""

    private func fetch() -> [String: Any]? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = names.filter({ $0.hasPrefix("cmd-") && $0.hasSuffix(".json") }).sorted().first else { return nil }
        let url = folder.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: url) }
        sequence = String(name.dropFirst(4).dropLast(5))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func reply(text: String) { write(Data(text.utf8), ext: "txt") }
    private func reply(image: Data) { write(image, ext: "jpg") }

    private func write(_ data: Data, ext: String) {
        for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix("res-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
        try? data.write(to: folder.appendingPathComponent("res-\(sequence).\(ext)"), options: .atomic)
    }
}
