import CoreGraphics

/// Fitting fixed-width panes and columns into the width a view is given, so
/// a narrow window shrinks or drops them instead of laying the content out
/// wider than the window (where the whole window's content, every tab in
/// `ContentView`'s ZStack, gets clipped on the right).
public enum PaneFit {
    /// `widths` (the kept, dragged widths) as they fit `room`: unchanged when
    /// they fit, else each gives up the same share of what it has above its
    /// minimum, down to the minimums. `room` 0 or less is "not measured yet":
    /// unchanged.
    public static func squeeze(_ widths: [CGFloat], minimums: [CGFloat], into room: CGFloat) -> [CGFloat] {
        precondition(widths.count == minimums.count)
        let floors = zip(widths, minimums).map { min($0, $1) }
        let total = widths.reduce(0, +)
        guard room > 0, total > room else { return widths }
        let slack = zip(widths, floors).map { $0 - $1 }
        let totalSlack = slack.reduce(0, +)
        let over = total - room
        guard totalSlack > over else { return floors }
        let share = over / totalSlack
        return zip(widths, slack).map { ($0 - $1 * share).rounded(.down) }
    }

    /// The indices of `widths` to show in `room`: every one when they fit,
    /// else dropped in `dropOrder` until the rest fit (an index outside
    /// `dropOrder` always stays). `room` 0 or less is "not measured yet":
    /// every one.
    public static func shown(_ widths: [CGFloat], dropOrder: [Int], into room: CGFloat) -> [Int] {
        var shown = Array(widths.indices)
        guard room > 0 else { return shown }
        for index in dropOrder where shown.reduce(0, { $0 + widths[$1] }) > room {
            shown.removeAll { $0 == index }
        }
        return shown
    }
}
