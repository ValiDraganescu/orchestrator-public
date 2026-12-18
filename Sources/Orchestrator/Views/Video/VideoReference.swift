import AppKit
import Foundation
import OrchestratorVideo

/// How the user points the agent at something in the video: a short
/// bracketed note typed into the agent's prompt, unsent, at the cursor, so
/// several can go in one message. Each names the thing the way `edit.json`
/// does (layer and clip numbers count from 1) and carries its times, so the
/// agent finds it in the edit or the transcript. The skill
/// (`orc-video-creator`, "When the user points at something") reads them.
enum VideoReference {
    case layer(Int)
    case clip(VideoReel.Piece)
    case words(VideoReel.Piece, start: Double, end: Double, text: String)
    case blur(Int)
    case transition(VideoReel.Piece)
    /// A point of the canvas (top-left origin) at a moment of the video.
    case spot(CGPoint, time: Double)
    /// A whole scene, by name.
    case scene(String)

    private static func capitalized(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// The menu item's words: "Tell the Agent About …".
    func title(edit: VideoEdit) -> String {
        switch self {
        case .layer(let n):
            let layer = edit.allLayers.indices.contains(n) ? edit.allLayers[n] : nil
            return "\(Self.capitalized(edit.layerName(n))) “\(Self.short(layer?.label ?? "?"))”"
        case .clip(let piece):
            return piece.clip.map { Self.capitalized(edit.clipName($0)) } ?? "This Cut Part"
        case .words(_, _, _, let text):
            return "the Words “\(Self.short(text))”"
        case .blur(let n):
            let note = edit.blurs.indices.contains(n) ? edit.blurs[n].note : nil
            return Self.capitalized(edit.blurName(n)) + (note.map { " “\(Self.short($0))”" } ?? "")
        case .transition(let piece):
            return "the Transition into \(Self.capitalized(edit.clipName(piece.clip ?? 0)))"
        case .spot:
            return "This Spot in the Picture"
        case .scene(let name):
            return "Scene “\(Self.short(name))”"
        }
    }

    /// What goes into the prompt. `version`: the earlier version on screen.
    func text(edit: VideoEdit, scene: VideoScene?, version: String?) -> String {
        let body: String
        switch self {
        case .layer(let n):
            guard edit.allLayers.indices.contains(n) else { return "" }
            let layer = edit.allLayers[n]
            let items = scene?.layers.filter { $0.index == n } ?? []
            let when = items.isEmpty ? "" : ", on screen \(VideoClock.text(items.map(\.origin).min()!))–\(VideoClock.text(items.map(\.finish).max()!))"
            body = "\(edit.layerName(n)) “\(layer.label)”: \(Self.what(layer))\(when)"
        case .clip(let piece):
            let span = "\(piece.src) \(Self.seconds(piece.start))–\(Self.seconds(piece.end)) s"
            if let clip = piece.clip {
                body = "\(edit.clipName(clip)): \(span), on screen \(VideoClock.text(piece.at))–\(VideoClock.text(piece.at + piece.length))"
            } else {
                body = "a part that was cut: \(span)"
            }
        case .words(let piece, let start, let end, let text):
            let at = piece.kept ? ", on screen \(VideoClock.text(piece.reelTime(start)))" : ", in a part that was cut"
            body = "the words “\(text)”: \(piece.src) \(Self.seconds(start))–\(Self.seconds(end)) s\(at)"
        case .blur(let n):
            guard edit.blurs.indices.contains(n) else { return "" }
            let blur = edit.blurs[n]
            body = edit.blurName(n) + (blur.note.map { " “\($0)”" } ?? "") + ": \(blur.src) \(Self.seconds(blur.start))–\(Self.seconds(blur.end)) s"
        case .transition(let piece):
            body = "the \(piece.transition ?? "") transition into \(edit.clipName(piece.clip ?? 0)): \(Self.seconds(piece.overlap)) s from \(VideoClock.text(piece.at))"
        case .spot(let point, let time):
            let size = edit.size.count == 2 ? "\(Int(edit.size[0]))×\(Int(edit.size[1]))" : "the"
            body = "the spot x \(Int(point.x.rounded())), y \(Int(point.y.rounded())) of the \(size) canvas, at \(VideoClock.text(time))"
        case .scene(let name):
            guard let span = edit.span(named: name) else { return "" }
            body = "scene \(span.number) “\(name)”: on screen \(VideoClock.text(span.start))–\(VideoClock.text(span.end))"
                + ", \(span.clips.count) clip\(span.clips.count == 1 ? "" : "s")" + (span.note.map { $0.isEmpty ? "" : " (\($0))" } ?? "")
        }
        return "[\(body)\(version.map { ", in the earlier version \($0)" } ?? "")] "
    }

    /// A layer in a few words: its kind and what it shows.
    private static func what(_ layer: VideoLayer) -> String {
        switch layer.kindValue {
        case .video:
            if layer.follow == true { return "the main footage again (follow)" }
            let span = layer.start.map { " \(seconds($0))–\(layer.end.map(seconds) ?? "…") s" } ?? ""
            return "video of \(layer.src ?? "?")\(span)"
        case .image: return "picture \(((layer.path ?? "") as NSString).lastPathComponent)"
        case .text: return "text" + (layer.look.map { " (\($0))" } ?? "")
        case .color: return "colour \(layer.color ?? "")"
        case .audio: return "sound \(layer.path.map { ($0 as NSString).lastPathComponent } ?? layer.src ?? "")"
        case nil: return layer.kind
        }
    }

    private static func seconds(_ t: Double) -> String { String(format: "%.2f", t) }

    private static func short(_ text: String) -> String { text.count > 32 ? String(text.prefix(30)) + "…" : text }

    /// The symbol of a layer's kind, on the timeline and in menus.
    static func symbol(kind: String, follow: Bool) -> String {
        switch kind {
        case "text": return "textformat"
        case "image": return "photo"
        case "video": return follow ? "person.crop.rectangle" : "film"
        case "audio": return "music.note"
        case "color": return "square.fill"
        default: return "square.dashed"
        }
    }
}

/// A menu item that runs a closure.
final class VideoMenuAction: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }

    static func item(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = VideoMenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }
}
