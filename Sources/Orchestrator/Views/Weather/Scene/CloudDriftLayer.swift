import OrchestratorWeather
import QuartzCore
import SwiftUI

/// The cloud deck `PaintedWeather` asks for: the shared `CloudBank` drawn
/// once into an image, shown twice side by side and slid left one width
/// per `width / speed` seconds, so the bank wraps (the iPhone's
/// `DriftingClouds`, with the slide in Core Animation). A resize stretches
/// the image at once and draws it again once the size settles; the drift
/// keeps its phase. The opacity is `PaintedWeather`'s, on the hosting view.
final class CloudDriftLayer: WeatherMotionLayer {
    struct Deck: Equatable {
        var density: CloudBank.Density
        var light: Color
        var shade: Color
        /// False: drawn where it stands (a still scene).
        var drifts: Bool
    }

    private let strip = CALayer()
    private let tiles = [CALayer(), CALayer()]
    private var deck: Deck?
    private var drawnSize: CGSize = .zero
    private var drawing = 0
    private var pendingRedraw: DispatchWorkItem?
    static let driftKey = "orc.weather.drift"

    override init() {
        super.init()
        addSublayer(strip)
        for tile in tiles {
            tile.contentsGravity = .resize
            strip.addSublayer(tile)
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Drift speed in points per second.
    private var driftSpeed: CGFloat { deck?.density == .scattered ? 3 : 5 }

    func configure(_ new: Deck) {
        guard new != deck else { return }
        let redraw = new.density != deck?.density || new.light != deck?.light || new.shade != deck?.shade
        deck = new
        if redraw { drawnSize = .zero }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutMotion()
        CATransaction.commit()
    }

    override func layoutMotion() {
        let size = bounds.size
        guard let deck, size.width > 0, size.height > 0 else { return }
        let oldWidth = strip.bounds.width / 2
        let phase = oldWidth > 0 ? currentPhase() : 0
        strip.frame = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height)
        tiles[0].frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        tiles[1].frame = CGRect(x: size.width, y: 0, width: size.width, height: size.height)
        if deck.drifts { startDrift(width: size.width, phase: phase) } else { strip.removeAnimation(forKey: Self.driftKey) }
        if drawnSize == .zero { scheduleRedraw(size, after: 0) } else if drawnSize != size { scheduleRedraw(size, after: 0.3) }
    }

    /// Where the drift is, as a fraction of one width.
    private func currentPhase() -> Double {
        guard let drift = strip.animation(forKey: Self.driftKey) else { return 0 }
        let local = strip.convertTime(CACurrentMediaTime(), from: nil)
        let elapsed = local - drift.beginTime + drift.timeOffset
        let fraction = (elapsed / drift.duration).truncatingRemainder(dividingBy: 1)
        return fraction < 0 ? fraction + 1 : fraction
    }

    private func startDrift(width: CGFloat, phase: Double) {
        let drift = CABasicAnimation(keyPath: "position.x")
        drift.isAdditive = true
        drift.fromValue = 0
        drift.toValue = -width
        drift.duration = Double(width / driftSpeed)
        drift.repeatCount = .infinity
        drift.timingFunction = CAMediaTimingFunction(name: .linear)
        drift.timeOffset = phase * drift.duration
        drift.isRemovedOnCompletion = false
        strip.add(drift, forKey: Self.driftKey)
    }

    /// One drawing once the size has stopped changing (a live resize sends
    /// many), never inside the layout pass that asked for it.
    private func scheduleRedraw(_ size: CGSize, after delay: Double) {
        drawnSize = size
        pendingRedraw?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.drawNow() }
        }
        pendingRedraw = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Draws the deck at the current size now (the render check calls it too).
    @MainActor
    func drawNow() {
        pendingRedraw?.cancel()
        pendingRedraw = nil
        guard let deck, bounds.width > 0, bounds.height > 0 else { return }
        drawnSize = bounds.size
        let image = Self.render(deck, size: bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tiles.forEach { $0.contents = image }
        CATransaction.commit()
    }

    /// The shared `CloudBank` at this size. The banks are blurred 18 – 22 pt,
    /// so a large deck is drawn at a lower scale (at most about 2 million
    /// pixels) and stretched: it looks the same and draws in a few ms.
    @MainActor
    static func render(_ deck: Deck, size: CGSize) -> CGImage? {
        let renderer = ImageRenderer(content: CloudBank(density: deck.density, light: deck.light, shade: deck.shade)
            .frame(width: size.width, height: size.height))
        renderer.scale = min(1, (2_000_000 / (size.width * size.height)).squareRoot())
        return renderer.cgImage
    }
}
