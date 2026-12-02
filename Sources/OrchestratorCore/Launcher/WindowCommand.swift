import CoreGraphics
import Foundation

/// The window layouts the launcher offers, named as Raycast names them.
public enum WindowCommand: String, CaseIterable, Sendable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter
    case firstThird, centerThird, lastThird, firstTwoThirds, centerTwoThirds, lastTwoThirds
    case firstFourth, secondFourth, thirdFourth, lastFourth, firstThreeFourths, lastThreeFourths
    case topLeftSixth, topCenterSixth, topRightSixth, bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case maximize, almostMaximize, maximizeHeight, maximizeWidth
    case center, reasonableSize, makeLarger, makeSmaller
    case moveLeft, moveRight, moveUp, moveDown
    case nextDisplay, previousDisplay
    case restore, toggleFullscreen

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .centerHalf: return "Center Half"
        case .topLeftQuarter: return "Top Left Quarter"
        case .topRightQuarter: return "Top Right Quarter"
        case .bottomLeftQuarter: return "Bottom Left Quarter"
        case .bottomRightQuarter: return "Bottom Right Quarter"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .firstTwoThirds: return "First Two Thirds"
        case .centerTwoThirds: return "Center Two Thirds"
        case .lastTwoThirds: return "Last Two Thirds"
        case .firstFourth: return "First Fourth"
        case .secondFourth: return "Second Fourth"
        case .thirdFourth: return "Third Fourth"
        case .lastFourth: return "Last Fourth"
        case .firstThreeFourths: return "First Three Fourths"
        case .lastThreeFourths: return "Last Three Fourths"
        case .topLeftSixth: return "Top Left Sixth"
        case .topCenterSixth: return "Top Center Sixth"
        case .topRightSixth: return "Top Right Sixth"
        case .bottomLeftSixth: return "Bottom Left Sixth"
        case .bottomCenterSixth: return "Bottom Center Sixth"
        case .bottomRightSixth: return "Bottom Right Sixth"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .maximizeHeight: return "Maximize Height"
        case .maximizeWidth: return "Maximize Width"
        case .center: return "Center"
        case .reasonableSize: return "Reasonable Size"
        case .makeLarger: return "Make Larger"
        case .makeSmaller: return "Make Smaller"
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        case .restore: return "Restore"
        case .toggleFullscreen: return "Toggle Fullscreen"
        }
    }

    /// An SF Symbol that draws the layout.
    public var icon: String {
        switch self {
        case .leftHalf, .firstThird, .firstFourth, .firstTwoThirds, .firstThreeFourths: return "rectangle.lefthalf.filled"
        case .rightHalf, .lastThird, .lastFourth, .lastTwoThirds, .lastThreeFourths: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .centerHalf, .centerThird, .centerTwoThirds, .secondFourth, .thirdFourth: return "rectangle.center.inset.filled"
        case .topLeftQuarter, .topLeftSixth: return "rectangle.inset.topleft.filled"
        case .topRightQuarter, .topRightSixth: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter, .bottomLeftSixth: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter, .bottomRightSixth: return "rectangle.inset.bottomright.filled"
        case .topCenterSixth: return "rectangle.tophalf.inset.filled"
        case .bottomCenterSixth: return "rectangle.bottomhalf.inset.filled"
        case .maximize, .maximizeHeight, .maximizeWidth: return "rectangle.inset.filled"
        case .almostMaximize, .reasonableSize, .center: return "rectangle.center.inset.filled"
        case .makeLarger: return "plus.rectangle"
        case .makeSmaller: return "minus.rectangle"
        case .moveLeft: return "arrow.left.to.line"
        case .moveRight: return "arrow.right.to.line"
        case .moveUp: return "arrow.up.to.line"
        case .moveDown: return "arrow.down.to.line"
        case .nextDisplay: return "rectangle.on.rectangle"
        case .previousDisplay: return "rectangle.on.rectangle"
        case .restore: return "arrow.uturn.backward"
        case .toggleFullscreen: return "arrow.up.left.and.arrow.down.right"
        }
    }

    /// Words that also find it ("snap", "tile", "monitor").
    public var keywords: String {
        switch self {
        case .maximize: return "window fill full zoom"
        case .nextDisplay, .previousDisplay: return "window monitor screen move"
        case .toggleFullscreen: return "window full screen"
        case .restore: return "window undo previous size"
        default: return "window snap tile resize"
        }
    }

    /// The part of the screen the layout takes, in unit coordinates from
    /// the top left. Nil for the commands that depend on the window.
    var unit: CGRect? {
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        let t: CGFloat = 1.0 / 3.0
        switch self {
        case .leftHalf: return r(0, 0, 0.5, 1)
        case .rightHalf: return r(0.5, 0, 0.5, 1)
        case .topHalf: return r(0, 0, 1, 0.5)
        case .bottomHalf: return r(0, 0.5, 1, 0.5)
        case .centerHalf: return r(0.25, 0, 0.5, 1)
        case .topLeftQuarter: return r(0, 0, 0.5, 0.5)
        case .topRightQuarter: return r(0.5, 0, 0.5, 0.5)
        case .bottomLeftQuarter: return r(0, 0.5, 0.5, 0.5)
        case .bottomRightQuarter: return r(0.5, 0.5, 0.5, 0.5)
        case .firstThird: return r(0, 0, t, 1)
        case .centerThird: return r(t, 0, t, 1)
        case .lastThird: return r(2 * t, 0, t, 1)
        case .firstTwoThirds: return r(0, 0, 2 * t, 1)
        case .centerTwoThirds: return r(t / 2, 0, 2 * t, 1)
        case .lastTwoThirds: return r(t, 0, 2 * t, 1)
        case .firstFourth: return r(0, 0, 0.25, 1)
        case .secondFourth: return r(0.25, 0, 0.25, 1)
        case .thirdFourth: return r(0.5, 0, 0.25, 1)
        case .lastFourth: return r(0.75, 0, 0.25, 1)
        case .firstThreeFourths: return r(0, 0, 0.75, 1)
        case .lastThreeFourths: return r(0.25, 0, 0.75, 1)
        case .topLeftSixth: return r(0, 0, t, 0.5)
        case .topCenterSixth: return r(t, 0, t, 0.5)
        case .topRightSixth: return r(2 * t, 0, t, 0.5)
        case .bottomLeftSixth: return r(0, 0.5, t, 0.5)
        case .bottomCenterSixth: return r(t, 0.5, t, 0.5)
        case .bottomRightSixth: return r(2 * t, 0.5, t, 0.5)
        case .maximize: return r(0, 0, 1, 1)
        case .almostMaximize: return r(0.05, 0.05, 0.9, 0.9)
        case .reasonableSize: return r(0.2, 0.15, 0.6, 0.7)
        default: return nil
        }
    }
}

/// Where a window goes for a command. Pure: rectangles in, a rectangle
/// out, all in one coordinate space (the Accessibility one: origin at the
/// top left of the main display, y down).
public enum WindowLayout {
    public static func near(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 12) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    static func place(_ unit: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: (screen.minX + unit.minX * screen.width).rounded(),
               y: (screen.minY + unit.minY * screen.height).rounded(),
               width: (unit.width * screen.width).rounded(),
               height: (unit.height * screen.height).rounded())
    }

    /// A window that refused the size (its minimum is wider than half the
    /// screen) ends up hanging over the edge it was pushed against. Nil
    /// when `actual` is inside; else the same size moved back in.
    public static func pulledInside(_ actual: CGRect, target: CGRect, screens: [CGRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let screen = screens[screenIndex(of: target, screens: screens)]
        var r = actual
        if r.maxX > screen.maxX + 1 { r.origin.x = screen.maxX - r.width }
        if r.maxY > screen.maxY + 1 { r.origin.y = screen.maxY - r.height }
        if r.minX < screen.minX { r.origin.x = screen.minX }
        if r.minY < screen.minY { r.origin.y = screen.minY }
        return near(r, actual, tolerance: 1) ? nil : r
    }

    /// The screen (its visible part) that holds most of `window`.
    public static func screenIndex(of window: CGRect, screens: [CGRect]) -> Int {
        var best = 0
        var bestArea: CGFloat = -1
        for (i, s) in screens.enumerated() {
            let overlap = s.intersection(window)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > bestArea { best = i; bestArea = area }
        }
        return best
    }

    /// `screens` are the visible frames, left to right. Nil for the
    /// commands that are not a frame (restore, full screen).
    public static func target(_ command: WindowCommand, window: CGRect, screens: [CGRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let index = screenIndex(of: window, screens: screens)
        let screen = screens[index]
        if let unit = command.unit {
            let first = place(unit, in: screen)
            // Left Half and Right Half again: two thirds, then one third.
            if command == .leftHalf || command == .rightHalf {
                let widths: [CGFloat] = [0.5, 2.0 / 3.0, 1.0 / 3.0]
                let frames = widths.map { w in
                    place(CGRect(x: command == .leftHalf ? 0 : 1 - w, y: 0, width: w, height: 1), in: screen)
                }
                if let at = frames.firstIndex(where: { near($0, window) }) { return frames[(at + 1) % frames.count] }
            }
            return first
        }
        func clamp(_ r: CGRect) -> CGRect {
            var r = r
            r.size.width = min(r.width, screen.width)
            r.size.height = min(r.height, screen.height)
            r.origin.x = max(screen.minX, min(r.minX, screen.maxX - r.width))
            r.origin.y = max(screen.minY, min(r.minY, screen.maxY - r.height))
            return r
        }
        switch command {
        case .maximizeHeight:
            return CGRect(x: window.minX, y: screen.minY, width: window.width, height: screen.height)
        case .maximizeWidth:
            return CGRect(x: screen.minX, y: window.minY, width: screen.width, height: window.height)
        case .center:
            return clamp(CGRect(x: screen.midX - window.width / 2, y: screen.midY - window.height / 2,
                                width: window.width, height: window.height))
        case .makeLarger, .makeSmaller:
            let step: CGFloat = command == .makeLarger ? 1 : -1
            let dw = (screen.width * 0.08).rounded() * step
            let dh = (screen.height * 0.08).rounded() * step
            let w = max(320, window.width + dw), h = max(240, window.height + dh)
            return clamp(CGRect(x: window.midX - w / 2, y: window.midY - h / 2, width: w, height: h))
        case .moveLeft:
            return CGRect(x: screen.minX, y: window.minY, width: window.width, height: window.height)
        case .moveRight:
            return CGRect(x: screen.maxX - window.width, y: window.minY, width: window.width, height: window.height)
        case .moveUp:
            return CGRect(x: window.minX, y: screen.minY, width: window.width, height: window.height)
        case .moveDown:
            return CGRect(x: window.minX, y: screen.maxY - window.height, width: window.width, height: window.height)
        case .nextDisplay, .previousDisplay:
            guard screens.count > 1 else { return nil }
            let next = screens[(index + (command == .nextDisplay ? 1 : screens.count - 1)) % screens.count]
            // The same part of the new screen as of the old one.
            let unit = CGRect(x: (window.minX - screen.minX) / screen.width, y: (window.minY - screen.minY) / screen.height,
                              width: min(1, window.width / screen.width), height: min(1, window.height / screen.height))
            return place(unit, in: next)
        default:
            return nil
        }
    }
}
