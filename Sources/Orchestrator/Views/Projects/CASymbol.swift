import AppKit
import OrchestratorUI
import SwiftUI

/// An SF Symbol whose looping animation runs in Core Animation instead of
/// SwiftUI.
///
/// Why: a SwiftUI `.symbolEffect(…, options: .repeating)` re-renders its
/// RenderBox layer on the main thread every display frame (120Hz on
/// ProMotion), and each frame blocks in `RBLayer display →
/// SharedSurfaceGroup::wait_for_allocations → CAContext waitForCommitId`
/// on the render server. One badge per working agent turned that into the
/// biggest main-thread cost while agents ran (≈70% of busy samples), and
/// keystrokes queued behind it. A `CAAnimation` is committed once and then
/// evaluated by the render server — no per-frame main-thread work at all.
///
/// Honors Reduce Motion (static glyph).
struct CASymbol: NSViewRepresentable {
    enum Motion: Equatable {
        /// Opacity breathes 1 → 0.35 → 1.
        case pulse
    }

    let systemName: String
    let pointSize: CGFloat
    var weight: NSFont.Weight = .regular
    let color: NSColor
    let motion: Motion

    func makeNSView(context: Context) -> CASymbolView { CASymbolView() }

    func updateNSView(_ view: CASymbolView, context: Context) {
        view.configure(systemName: systemName, pointSize: pointSize * context.environment.textScale, weight: weight, color: color, motion: motion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CASymbolView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

final class CASymbolView: NSImageView {
    private static let animationKey = "orc.casymbol.motion"
    private var motion: CASymbol.Motion?
    private var symbolKey: String?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        imageScaling = .scaleNone
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(systemName: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor, motion: CASymbol.Motion) {
        let key = "\(systemName)|\(pointSize)|\(weight.rawValue)"
        if key != symbolKey {
            symbolKey = key
            image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
            invalidateIntrinsicContentSize()
        }
        if contentTintColor != color { contentTintColor = color }
        if motion != self.motion {
            self.motion = motion
            installAnimation()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Reparenting can drop a backing layer's animations; re-add.
        if window != nil { installAnimation() }
    }

    private func installAnimation() {
        guard let layer, let motion else { return }
        layer.removeAnimation(forKey: Self.animationKey)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        switch motion {
        case .pulse:
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1.0
            a.toValue = 0.35
            a.duration = 0.9
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.isRemovedOnCompletion = false
            layer.add(a, forKey: Self.animationKey)
        }
    }
}
