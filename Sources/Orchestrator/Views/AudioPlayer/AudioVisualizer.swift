import Accelerate
import AppKit
import QuartzCore
import SwiftUI

/// What the visualizer draws: a spectrum of bars with falling peak caps,
/// or an oscilloscope line.
enum VisualizerStyle: String, CaseIterable {
    case spectrum
    case scope

    var next: VisualizerStyle { self == .spectrum ? .scope : .spectrum }
    var label: String { self == .spectrum ? "Spectrum" : "Oscilloscope" }
}

/// The Audio tab's optional visualizer over the app's player
/// (`AudioSampleRing`). Drawn in Core Animation by a display link, never by
/// re-rendering SwiftUI, and only while it can be seen: the app is
/// frontmost, the window is visible and sound is coming in (after a pause
/// the bars fall to rest and the link stops). Click to switch style.
struct AudioVisualizer: NSViewRepresentable {
    let style: VisualizerStyle
    let isPlaying: Bool
    let switchStyle: () -> Void

    func makeNSView(context: Context) -> VisualizerView {
        let view = VisualizerView()
        view.onClick = switchStyle
        return view
    }

    func updateNSView(_ view: VisualizerView, context: Context) {
        view.onClick = switchStyle
        view.style = style
        view.isPlaying = isPlaying
    }

    static func dismantleNSView(_ view: VisualizerView, coordinator: ()) {
        view.stop()
    }
}

@MainActor
final class VisualizerView: NSView {
    static let bandCount = 48
    private static let fftSize = 2048
    private static let log2n = vDSP_Length(11)

    var onClick: (() -> Void)?
    var style: VisualizerStyle = .spectrum {
        didSet { if style != oldValue { styleChanged() } }
    }
    var isPlaying = false {
        didSet { if isPlaying != oldValue { updateRunning() } }
    }

    private let gradient = CAGradientLayer()
    private let barsMask = CALayer()
    private var bars: [CALayer] = []
    private var caps: [CALayer] = []
    private let scope = CAShapeLayer()

    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    private var samples = [Float](repeating: 0, count: VisualizerView.fftSize)
    private var lastWritten: UInt64 = 0
    private var levels = [Float](repeating: 0, count: VisualizerView.bandCount)
    private var peaks = [Float](repeating: 0, count: VisualizerView.bandCount)
    private var peakHold = [Int](repeating: 0, count: VisualizerView.bandCount)
    private let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: VisualizerView.fftSize, isHalfWindow: false)
    private let fft = vDSP_create_fftsetup(VisualizerView.log2n, FFTRadix(kFFTRadix2))

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // On the page, not in a box: a faint plate the bars stand on.
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        // One colour, the accent, deepening up the bars (Music's look).
        let accent = NSColor.controlAccentColor
        gradient.colors = [accent.withAlphaComponent(0.45).cgColor, accent.cgColor]
        gradient.locations = [0, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.mask = barsMask
        layer?.addSublayer(gradient)
        for _ in 0..<Self.bandCount {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            barsMask.addSublayer(bar)
            bars.append(bar)
            let cap = CALayer()
            cap.backgroundColor = NSColor.labelColor.withAlphaComponent(0.55).cgColor
            layer?.addSublayer(cap)
            caps.append(cap)
        }
        scope.strokeColor = NSColor.controlAccentColor.cgColor
        scope.fillColor = nil
        scope.lineWidth = 1.5
        scope.lineJoin = .round
        layer?.addSublayer(scope)
        styleChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let fft { vDSP_destroy_fftsetup(fft) }
    }

    override var isFlipped: Bool { false }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return stop() }
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunning() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRunning() }
        })
        updateRunning()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        barsMask.frame = bounds
        scope.frame = bounds
        CATransaction.commit()
        draw()
    }

    func stop() {
        link?.invalidate()
        link = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: Running

    private var canBeSeen: Bool {
        guard let window else { return false }
        return NSApp.isActive && window.occlusionState.contains(.visible)
    }

    private var atRest: Bool { levels.allSatisfy { $0 < 0.001 } && peaks.allSatisfy { $0 < 0.001 } }

    private func updateRunning() {
        let run = canBeSeen && (isPlaying || !atRest)
        if run, link == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !run, let link {
            link.invalidate()
            self.link = nil
        }
    }

    @objc private func tick() {
        let written = AudioSampleRing.shared.read(into: &samples)
        let fresh = written != lastWritten
        lastWritten = written
        if !fresh { samples.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        if style == .spectrum { analyse() }
        draw()
        if !isPlaying, atRest { updateRunning() }
    }

    // MARK: Analysis

    /// Hann window, FFT, then the bins summed into log-spaced bands from
    /// 40 Hz to 16 kHz, in dB over a 70 dB range. Bars jump up and fall
    /// back slowly; a peak cap holds for half a second, then drops.
    private func analyse() {
        guard let fft else { return }
        let n = Self.fftSize
        var windowed = [Float](repeating: 0, count: n)
        vDSP.multiply(samples, hann, result: &windowed)
        var real = [Float](repeating: 0, count: n / 2)
        var imaginary = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }
        let binWidth = AudioSampleRing.shared.sampleRate / Double(n)
        let low = 40.0, high = 16_000.0
        for band in 0..<Self.bandCount {
            let from = low * pow(high / low, Double(band) / Double(Self.bandCount))
            let to = low * pow(high / low, Double(band + 1) / Double(Self.bandCount))
            let first = max(1, Int(from / binWidth))
            let last = min(n / 2 - 1, max(first, Int(to / binWidth)))
            var peak: Float = 0
            for bin in first...last { peak = max(peak, magnitudes[bin]) }
            let db = 20 * log10(max(peak / Float(n / 4), 1e-7))
            let target = min(max((db + 70) / 70, 0), 1)
            levels[band] = target > levels[band] ? target : max(target, levels[band] - 0.035)
            if levels[band] >= peaks[band] {
                peaks[band] = levels[band]
                peakHold[band] = 30
            } else if peakHold[band] > 0 {
                peakHold[band] -= 1
            } else {
                peaks[band] = max(0, peaks[band] - 0.012)
            }
        }
    }

    // MARK: Drawing

    private func styleChanged() {
        let spectrum = style == .spectrum
        gradient.isHidden = !spectrum
        caps.forEach { $0.isHidden = !spectrum }
        scope.isHidden = spectrum
        if !spectrum {
            for i in levels.indices { levels[i] = 0; peaks[i] = 0 }
        }
        draw()
    }

    private func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let inset: CGFloat = 6
        let area = bounds.insetBy(dx: inset, dy: inset)
        guard area.width > 0, area.height > 0 else { return }
        switch style {
        case .spectrum:
            let slot = area.width / CGFloat(Self.bandCount)
            let width = max(1, slot - 2)
            for band in 0..<Self.bandCount {
                let x = area.minX + CGFloat(band) * slot
                let height = max(1, CGFloat(levels[band]) * area.height)
                bars[band].frame = CGRect(x: x, y: area.minY, width: width, height: height)
                let capY = area.minY + CGFloat(peaks[band]) * area.height
                caps[band].frame = CGRect(x: x, y: min(capY + 1, area.maxY - 2), width: width, height: 2)
            }
        case .scope:
            let path = CGMutablePath()
            let count = 1024
            let start = samples.count - count
            for i in 0..<count {
                let x = area.minX + area.width * CGFloat(i) / CGFloat(count - 1)
                let y = area.midY + CGFloat(max(-1, min(1, samples[start + i]))) * area.height / 2
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            scope.path = path
        }
    }
}
