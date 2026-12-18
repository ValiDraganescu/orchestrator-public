import AppKit
import Metal
import QuartzCore

// MARK: - Desktop windows (one per screen, at the desktop level)

final class MetalLayerView: NSView {
    let metalLayer = CAMetalLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        // (a plain layer holding the Metal one, so that a film can lie over it: see Film.swift)
        let root = CALayer()
        root.isOpaque = true
        root.backgroundColor = .black
        root.actions = ["sublayers": NSNull()]
        layer = root
        wantsLayer = true
        metalLayer.frame = bounds
        metalLayer.actions = ["hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        root.addSublayer(metalLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); metalLayer.frame = bounds }
}

final class WallpaperWindow: NSWindow {
    let view: MetalLayerView
    // read from the render queue
    var drawableSize = CGSize.zero
    /// Fixed-refresh displays (most external monitors) need frames locked to their vsync and
    /// held for a whole number of refreshes, or a low frame rate judders. ProMotion panels
    /// adapt their refresh to each frame, so they don't need it and skip its cost.
    let paced: Bool
    let fine: Bool                     // a screen of fine pixels (two to the point)

    init(screen: NSScreen, device: MTLDevice) {
        fine = screen.backingScaleFactor > 1.5
        view = MetalLayerView(frame: CGRect(origin: .zero, size: screen.frame.size))
        paced = screen.minimumRefreshInterval == screen.maximumRefreshInterval
        refresh = screen.minimumRefreshInterval > 0 ? screen.minimumRefreshInterval : 1.0 / 60
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false

        let l = view.metalLayer
        l.device = device
        l.pixelFormat = .bgra8Unorm
        l.framebufferOnly = true
        l.isOpaque = true
        let env = ProcessInfo.processInfo.environment
        l.maximumDrawableCount = Int(env["FLOW_DC"] ?? "") ?? 3
        l.displaySyncEnabled = env["FLOW_VSYNC"] != "0"
        l.allowsNextDrawableTimeout = true
        l.contentsScale = screen.backingScaleFactor
        drawableSize = CGSize(width: screen.frame.width * screen.backingScaleFactor,
                              height: screen.frame.height * screen.backingScaleFactor)
        l.drawableSize = drawableSize
        view.autoresizingMask = [.width, .height]
        contentView = view
        setFrame(screen.frame, display: true)
    }

    /// Called on the main thread once per frame to draw, with the time the frame will be shown.
    var onFrame: ((WallpaperWindow, CFTimeInterval) -> Void)?
    var link: CADisplayLink?
    let refresh: Double                // the screen's shortest refresh period

    /// Frames are driven by the screen's own vsync, so each one is shown for the same time.
    func setRunning(_ on: Bool, fps: Int) {
        if link == nil {
            let l = view.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
        // A fixed-refresh screen's link runs at every refresh and `tick` picks every n-th one;
        // asking the link itself for the lower rate as well made the two disagree, and when
        // the link's refreshes were all ones `tick` skipped, that screen stood still.
        every = paced ? max(1, Int((1.0 / Double(fps) / refresh).rounded())) : 1
        let f = paced ? Float((1 / refresh).rounded()) : Float(fps)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
        // A desktop of which next to nothing shows stands still (`slow` 0): every frame put on a screen costs about
        // the same, whatever is in it, and a strip of it moving a few times a second only looks broken.
        running = on
        // (a film on this screen: nothing is drawn, and the film stands still while next to nothing of it shows)
        film?.setPlaying(on && slow == nil)
        filmComing?.setPlaying(on)
        // (nor is anything drawn while the first film is on its way: the scene need not even be built)
        let live = on && film == nil && !(filmComing != nil && drawn == 0)
        view.metalLayer.isHidden = film != nil
        let slowly = live ? slow.map { min($0, Double(fps)) } : nil
        link?.isPaused = !live || slowly != nil
        if slowly != pace {
            pace = slowly
            timer?.invalidate()
            timer = slowly.flatMap { rate in
                guard rate > 0 else { return nil }      // (0: not drawn at all)
                let t = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.onFrame?(self, CACurrentMediaTime() + self.refresh)
                }
                t.tolerance = 0.1 / rate
                RunLoop.main.add(t, forMode: .common)
                return t
            }
        }
    }
    var running = false
    /// The film this screen shows in place of the live picture, the one about to take its place, and what was
    /// chosen for the scene when the one showing was made.
    var film: FilmShow?, filmComing: FilmShow?, filmSettings: String?
    var slow: Double?                  // frames a second while next to nothing of the desktop shows: 0, it stands still (nil: the usual)
    private var pace: Double?, timer: Timer?
    /// The windows lying over this screen's desktop at the last look (in its pixels), how many looks they have stayed
    /// as they are, and from that the parts of the desktop that show (nil: all of it is drawn).
    var covers: [MTLScissorRect] = []
    var steady = 0
    var open: (show: [MTLScissorRect], hide: [MTLScissorRect])?
    var drawn = 0                      // frames drawn
    var every = 1                      // fixed-refresh screens: draw every n-th vsync
    var lastDrawn = 0.0                // the time the last frame drawn was shown

    @objc func tick(_ l: CADisplayLink) {
        // draw when n refreshes have passed since the last frame drawn, whichever refreshes the link reports
        if every > 1, l.targetTimestamp - lastDrawn < (Double(every) - 0.5) * refresh, l.targetTimestamp >= lastDrawn { return }
        lastDrawn = l.targetTimestamp
        onFrame?(self, l.targetTimestamp)
    }

    override func close() { link?.invalidate(); link = nil; timer?.invalidate(); timer = nil; film?.close(); filmComing?.close(); film = nil; filmComing = nil; super.close() }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@_silgen_name("CGWindowListCreate") func windowsOnScreen(_ option: UInt32, _ relativeTo: UInt32) -> Unmanaged<CFArray>?
