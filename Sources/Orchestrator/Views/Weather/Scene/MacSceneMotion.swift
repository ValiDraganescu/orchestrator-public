import AppKit
import OrchestratorUI
import OrchestratorWeather
import QuartzCore
import SwiftUI

extension WeatherSceneMotion {
    /// The Mac's moving weather (decision D10, D14): the shared
    /// `WeatherSceneView` / `PaintedWeather` decide what to draw; these
    /// draw it in Core Animation, committed once and then run by the render
    /// server. Nothing runs on the main thread per frame: no `TimelineView`,
    /// no SwiftUI animation, no timer. Each layer pauses and hides while its
    /// screen is not shown (`screenIsShown`) or it has no window, and holds
    /// still under Reduce Motion. The Weather tab's root sets it with
    /// `.environment(\.weatherSceneMotion, .mac)`.
    static var mac: WeatherSceneMotion {
        WeatherSceneMotion(clouds: { density, light, shade, animated in
                               AnyView(WeatherMotionView { CloudDriftLayer() } update: {
                                   $0.configure(CloudDriftLayer.Deck(density: density, light: light, shade: shade, drifts: animated))
                               })
                           },
                           lightning: {
                               AnyView(WeatherMotionView { LightningFlashLayer() } update: { _ in })
                           },
                           precipitation: { particle in
                               AnyView(WeatherMotionView { PrecipitationEmitterLayer() } update: { $0.configure(particle) })
                           })
    }
}

/// Hosts one `WeatherMotionLayer` in SwiftUI. `updateNSView` passes the
/// input and `screenIsShown`; it runs when the scene changes, never per frame.
struct WeatherMotionView<Layer: WeatherMotionLayer>: NSViewRepresentable {
    let make: () -> Layer
    let update: (Layer) -> Void

    init(make: @escaping () -> Layer, update: @escaping (Layer) -> Void) {
        self.make = make
        self.update = update
    }

    func makeNSView(context: Context) -> WeatherMotionNSView { WeatherMotionNSView(make()) }

    func updateNSView(_ view: WeatherMotionNSView, context: Context) {
        view.updates += 1
        if let layer = view.motionLayer as? Layer { update(layer) }
        view.setShown(context.environment.screenIsShown)
    }
}

final class WeatherMotionNSView: NSView {
    let motionLayer: WeatherMotionLayer
    /// How often SwiftUI updated it (the render check asserts none per frame).
    var updates = 0
    private var shown = true
    private var reduceMotionObserver: NSObjectProtocol?

    init(_ layer: WeatherMotionLayer) {
        motionLayer = layer
        super.init(frame: .zero)
        wantsLayer = true
        self.layer?.masksToBounds = true
        self.layer?.addSublayer(motionLayer)
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRunning() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let reduceMotionObserver { NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver) }
    }

    func setShown(_ shown: Bool) {
        self.shown = shown
        updateRunning()
    }

    override func layout() {
        super.layout()
        motionLayer.resize(to: bounds)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateRunning()
    }

    /// Clicks go to the page under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func updateRunning() {
        let visible = shown && window != nil
        motionLayer.isHidden = !visible
        motionLayer.setRunning(visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

/// A layer whose animations run on the render server and can be paused
/// where they are: its clock stops (`speed = 0`, `timeOffset`) and runs on
/// from the same moment, so particles and drifts carry on.
class WeatherMotionLayer: CALayer {
    private(set) var isRunning = true

    override init() {
        super.init()
        masksToBounds = true
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setRunning(_ run: Bool) {
        guard run != isRunning else { return }
        isRunning = run
        if run {
            let pausedAt = timeOffset
            speed = 1
            timeOffset = 0
            beginTime = 0
            beginTime = convertTime(CACurrentMediaTime(), from: nil) - pausedAt
        } else {
            let now = convertTime(CACurrentMediaTime(), from: nil)
            speed = 0
            timeOffset = now
        }
    }

    func resize(to rect: CGRect) {
        guard rect != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        layoutMotion()
        CATransaction.commit()
    }

    /// Lays the content out for the new `bounds` without restarting anything.
    func layoutMotion() {}
}

/// The thunderstorm's flash: the iPhone's `LightningFlash` as one keyframe
/// animation of a white layer's opacity.
final class LightningFlashLayer: WeatherMotionLayer {
    let flash = CALayer()
    static let flashKey = "orc.weather.flash"

    override init() {
        super.init()
        flash.backgroundColor = CGColor(gray: 1, alpha: 1)
        flash.opacity = 0
        addSublayer(flash)
        flash.add(Self.flashAnimation(), forKey: Self.flashKey)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutMotion() { flash.frame = bounds }

    /// Where the first flash starts in the animation (the render check stops the clock there).
    static var firstFlash: Double { Noise.unit(3.7) * (cycle - 1) }
    private static let cycle = 9.0

    /// The iPhone's flash, once per 9 s cycle at an uneven start: 0.5 for
    /// 80 ms, 0.1, 0.35, then fading out by 450 ms. Three cycles make one
    /// repeat, so the gaps don't look regular.
    static func flashAnimation() -> CAKeyframeAnimation {
        let cycles = 3
        let period = cycle * Double(cycles)
        var points: [(Double, Double)] = [(0, 0)]
        let tiny = 0.001
        for index in 0..<cycles {
            let start = Double(index) * cycle + Noise.unit(Double(index + 1) * 3.7) * (cycle - 1)
            points += [(start, 0), (start + tiny, 0.5), (start + 0.08, 0.5), (start + 0.08 + tiny, 0.1),
                       (start + 0.14, 0.1), (start + 0.14 + tiny, 0.35), (start + 0.2, 0.35), (start + 0.45, 0)]
        }
        points.append((period, 0))
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = points.map { $0.1 }
        animation.keyTimes = points.map { NSNumber(value: $0.0 / period) }
        animation.duration = period
        animation.repeatCount = .infinity
        animation.calculationMode = .linear
        animation.isRemovedOnCompletion = false
        return animation
    }
}
