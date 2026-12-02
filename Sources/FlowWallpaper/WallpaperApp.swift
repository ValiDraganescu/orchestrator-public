import AppKit
import Metal
import QuartzCore

// MARK: - The app: the desktop windows, what is drawn on them and when

final class AppDelegate: NSObject, NSApplicationDelegate {
    var renderer: Renderer!
    var windows: [WallpaperWindow] = []
    /// Something the last command could not do, for the tab to show (see WallpaperCommands.swift).
    var notice: String?
    var userPaused = false
    var screensAsleep = false
    let films = FilmDirector()
    var filmsDue = false
    /// Has the films looked at: whether each screen shows the one it should (see Film.swift).
    @objc func lookAtFilms() {
        films.look(at: windows, awake: !(userPaused || screensAsleep)) { [weak self] in
            guard let self else { return }
            self.updatePaused()
            // every screen shows a film: the scene itself need not be held any longer
            if !self.windows.isEmpty, self.windows.allSatisfy({ $0.film != nil }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.windows.allSatisfy({ $0.film != nil }) { self.renderer.forgetSeabed() } }
            }
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        LiveWeather.changed = { [weak self] in self?.publish() }
        LiveWeather.start()
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("No Metal device") }
        do { renderer = try Renderer(device: device, pixelFormat: .bgra8Unorm) } catch { fatalError("\(error)") }
        buildWindows()
        if SeabedScene.relaid, flowDefaults.string(forKey: "seabedScene") != nil { flowDefaults.set(seabedScene.json, forKey: "seabedScene") }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(buildWindows), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(updatePaused), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(self, selector: #selector(sleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wnc.addObserver(self, selector: #selector(wake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wnc.addObserver(self, selector: #selector(sleep), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wnc.addObserver(self, selector: #selector(wake), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        // What is under other windows need not be drawn at every frame: see lookAtCovers.
        if ProcessInfo.processInfo.environment["FLOW_COVERED"] != "0" {
            wnc.addObserver(self, selector: #selector(uncover), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            wnc.addObserver(self, selector: #selector(uncover), name: NSWorkspace.didActivateApplicationNotification, object: nil)
            // (a press may be the start of a window being dragged: all is drawn while a button is down, and for a
            // moment after it is let go, when a window may close or open)
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp]) { [weak self] e in
                guard let self else { return }
                self.pressed = CACurrentMediaTime()
                for w in self.windows { w.open = nil; w.steady = 0 }
                if e.type == .leftMouseUp || e.type == .rightMouseUp || e.type == .otherMouseUp {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.lookAtCovers() }
                } else {
                    self.lookWhilePressed()
                }
            }
            let t = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.lookAtCovers() }
            t.tolerance = 0.1
        }

        let ft = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.lookAtFilms() }
        ft.tolerance = 1
        // (and at once when something is chosen: the change shows live straight away)
        nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.filmsDue else { return }
            self.filmsDue = true
            DispatchQueue.main.async { self.filmsDue = false; self.lookAtFilms() }
        }

        Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            guard leniaShuffle, scene == .lenia, let self, !self.userPaused, !self.screensAsleep else { return }
            self.setLeniaType(Int.random(in: 0..<leniaSpecies.count))
            self.publish()
        }
        // The Wallpaper tab of the app is this process's only control: see WallpaperCommands.swift.
        listenForCommands()
        publish()
    }

    /// The menu bar is translucent and is tinted by the system desktop picture, not by our
    /// window, so set the desktop picture to a still of this wallpaper. The previous picture
    /// is remembered and put back on quit.
    func setStillDesktopPictures() {
        let fm = FileManager.default
        let dir = flowHome
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = flowDefaults
        for screen in NSScreen.screens {
            let w = Int(screen.frame.width * screen.backingScaleFactor), h = Int(screen.frame.height * screen.backingScaleFactor)
            var kind = scene == .lenia ? "lenia-\(leniaSpecies[leniaType].name)" : scene.key
            if scene == .seabed {
                // one still per scene would pile up: keep only the one for the scene on screen
                kind = "seabed-\(seabedScene.seed)-\(Int((seabedScene.relief ?? 1) * 100))"
                for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent.hasPrefix("still-seabed-") && !old.lastPathComponent.hasPrefix("still-\(kind)-") { try? fm.removeItem(at: old) }
            }
            let url = dir.appendingPathComponent("still-\(kind)-\(w)x\(h).png")
            if !fm.fileExists(atPath: url.path) { try? renderer.snapshot(width: w, height: h, time: 0, to: url) }
            let key = "previous-\(screen.localizedName)-\(w)x\(h)"
            if let cur = NSWorkspace.shared.desktopImageURL(for: screen), !flowStillFolders.contains(cur.deletingLastPathComponent().standardizedFileURL) {
                defaults.set(cur.path, forKey: key)
            }
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        films.stopRecording()
        for screen in NSScreen.screens {
            let w = Int(screen.frame.width * screen.backingScaleFactor), h = Int(screen.frame.height * screen.backingScaleFactor)
            if let path = flowDefaults.string(forKey: "previous-\(screen.localizedName)-\(w)x\(h)") {
                try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: [:])
            }
        }
    }

    @objc func buildWindows() {
        setStillDesktopPictures()
        windows.forEach { $0.close() }
                windows = NSScreen.screens.map { WallpaperWindow(screen: $0, device: renderer.device) }
        windows.forEach { w in w.onFrame = { [weak self] w, t in self?.frame(w, shownAt: t) } }
        windows.forEach { $0.orderBack(nil) }
        lookAtFilms()
        updatePaused()
    }

    @objc func sleep() { screensAsleep = true; updatePaused() }
    @objc func wake() { screensAsleep = false; updatePaused() }

    /// Draw only screens whose desktop can be seen.
    @objc func updatePaused() {
        let running = !(userPaused || screensAsleep)
        for w in windows { w.setRunning(running && w.occlusionState.contains(.visible), fps: framesPerSecond) }
    }

    /// Something on the screens is about to move (a click, another app coming forward, another desktop): all of
    /// every desktop is drawn again until the windows have stayed put for a while.
    @objc func uncover() {
        for w in windows { w.open = nil; w.steady = -1 }
        if windows.contains(where: { $0.slow != nil }) { windows.forEach { $0.slow = nil }; updatePaused() }
    }
    var pressed = 0.0                  // when a mouse button last went down or came up
    var looking = false
    /// While a mouse button is down a window may be on the move: a look ten times a second, so that a desktop
    /// drawn slowly is drawn at its usual rate as soon as more of it shows.
    func lookWhilePressed() {
        guard !looking, windows.contains(where: { $0.slow != nil }) else { return }
        looking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.looking = false
            self.lookAtCovers()
            if NSEvent.pressedMouseButtons != 0 { self.lookWhilePressed() }
        }
    }
    var ordinary: [UInt: Bool] = [:]   // of each window on the screens: whether it is an ordinary one (not a menu, the Dock, ours)
    let coverLog = ProcessInfo.processInfo.environment["FLOW_COVERLOG"] != nil

    /// Where other apps' windows lie over each desktop. While they stay put, only what shows between them is drawn at
    /// every frame, and what is under them once a second (a window may be clear in places, and no one can tell).
    /// Twice a second; nothing is asked for but the windows' frames.
    func lookAtCovers() {
        if coverLog { fputs("looking: scene \(scene) running \(windows.map { $0.running }) pressed \(NSEvent.pressedMouseButtons)\n", stderr) }
        guard windows.contains(where: { $0.running }) else { return }
        // (while a button is down, and for a moment after: only whether the windows have moved)
        let held = NSEvent.pressedMouseButtons != 0 || CACurrentMediaTime() - pressed <= 0.25
        // (which windows are on the screens costs little to ask; what each is, more: asked once for each window,
        // and after that only the ordinary ones are asked where they are)
        guard let ids = windowsOnScreen(CGWindowListOption([.optionOnScreenOnly, .excludeDesktopElements]).rawValue, 0)?.takeRetainedValue() else { uncover(); return }
        let me = Int(ProcessInfo.processInfo.processIdentifier), top = NSScreen.screens.first?.frame.height ?? 0
        var ask: [UnsafeRawPointer?] = [], seen = Set<UInt>()
        for i in 0..<CFArrayGetCount(ids) {
            let id = UInt(bitPattern: CFArrayGetValueAtIndex(ids, i))
            seen.insert(id)
            if ordinary[id] ?? true { ask.append(UnsafeRawPointer(bitPattern: id)) }
        }
        ordinary = ordinary.filter { seen.contains($0.key) }
        guard let list = CGWindowListCreateDescriptionFromArray(CFArrayCreate(nil, &ask, ask.count, nil)) as? [[String: Any]] else { uncover(); return }
        var frames: [CGRect] = []
        for info in list {
            if let id = info[kCGWindowNumber as String] as? Int {
                ordinary[UInt(id)] = info[kCGWindowLayer as String] as? Int == 0 && info[kCGWindowOwnerPID as String] as? Int != me
            }
            // ordinary windows only, and only ones not clear as a whole; a little in from their edges, for round corners
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 0) >= 0.999,
                  info[kCGWindowOwnerPID as String] as? Int != me, let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let wide = b["Width"], let high = b["Height"] else { continue }
            let r = CGRect(x: x, y: y, width: wide, height: high).insetBy(dx: 12, dy: 12)
            if r.width >= 120, r.height >= 120 { frames.append(r) }
        }
        var changed = false
        defer { if changed { updatePaused() } }
        for w in windows {
            guard let screen = w.screen else { continue }
            // (the screen in the windows' terms: from the top of the main screen down)
            let f = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
            let scale = w.drawableSize.width / max(f.width, 1)
            let covers: [MTLScissorRect] = frames.compactMap {
                let r = $0.intersection(f)
                guard !r.isNull, r.width >= 120, r.height >= 120 else { return nil }
                let x0 = Int(((r.minX - f.minX) * scale).rounded(.up)), y0 = Int(((r.minY - f.minY) * scale).rounded(.up))
                let x1 = Int(((r.maxX - f.minX) * scale).rounded(.down)), y1 = Int(((r.maxY - f.minY) * scale).rounded(.down))
                return x1 > x0 && y1 > y0 ? MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil
            }
            let same = covers.count == w.covers.count && zip(covers, w.covers).allSatisfy { $0.x == $1.x && $0.y == $1.y && $0.width == $1.width && $0.height == $1.height }
            w.covers = covers
            if coverLog { fputs("look \(w.drawableSize) same \(same) steady \(w.steady) open \(w.open != nil) slow \(w.slow ?? 0) held \(held) \(covers.count)\n", stderr) }
            guard same else { w.steady = 0; w.open = nil; if w.slow != nil { w.slow = nil; changed = true }; continue }
            if held { w.steady = 0; w.open = nil; continue }
            w.steady += 1
            guard w.steady >= 1, w.open == nil, w.slow == nil, !covers.isEmpty else { if covers.isEmpty { w.open = nil }; continue }
            let parts = Renderer.parts(width: Int(w.drawableSize.width), height: Int(w.drawableSize.height), covers: covers)
            let showing = parts.show.reduce(0) { $0 + $1.width * $1.height }
            let share = Double(showing) / Double(w.drawableSize.width * w.drawableSize.height)
            // Next to nothing shows (a strip along a window's edge, the menu bar): a few frames a second, whole.
            if share < 0.20, w.steady >= 2 { w.slow = share < 0.06 ? 1 : 5; changed = true; continue }
            if share < 0.20 { continue }
            // (not worth it for a small window, nor for a desktop cut into very many pieces)
            if coverLog { fputs("covers \(w.drawableSize) \(covers.map { "\($0.x),\($0.y) \($0.width)x\($0.height)" }) showing \(Double(showing) / Double(w.drawableSize.width * w.drawableSize.height)) \(parts.show.count) \(parts.hide.count)\n", stderr) }
            w.open = Double(showing) < 0.85 * Double(w.drawableSize.width * w.drawableSize.height) && parts.show.count <= 24 && parts.hide.count <= 24 ? parts : nil
        }
    }

    func frame(_ w: WallpaperWindow, shownAt showAt: CFTimeInterval) {
        guard let cmd = renderer.queue.makeCommandBuffer(), let d = w.view.metalLayer.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = d.texture
        pass.colorAttachments[0].storeAction = .store
        w.drawn += 1
        renderer.open = w.drawn % max(framesPerSecond, 1) == 0 || w.slow != nil ? nil : w.open        // (once a second all of it)
        renderer.encode(cmd, pass: pass, size: w.drawableSize, time: showAt - renderer.start)
        renderer.open = nil
        let drawables = [d]
        let i = windows.firstIndex { $0 === w } ?? 0
        if debugTiming {
            for d in drawables {
                d.addPresentedHandler { [weak self] d in
                    let t = d.presentedTime
                    self?.statQueue.async { self?.record(i, shown: t, meant: showAt) }
                }
            }
        }
        drawables.forEach { cmd.present($0) }
        cmd.commit()
    }

    // MARK: timing diagnostics (FLOW_DEBUG=1)
    let statQueue = DispatchQueue(label: "flow.stats")
    var stats: [Int: (last: Double, gaps: [Double], errs: [Double])] = [:]
    var lastReport = CACurrentMediaTime()
    func record(_ i: Int, shown: Double, meant: Double) {
        var s = stats[i] ?? (0, [], [])
        if shown > 0 {
            if s.last > 0 { s.gaps.append((shown - s.last) * 1000) }
            s.last = shown
            s.errs.append((shown - meant) * 1000)
        } else { s.errs.append(.nan) }
        stats[i] = s
        let now = CACurrentMediaTime()
        guard now - lastReport > 5 else { return }
        lastReport = now
        for (k, v) in stats.sorted(by: { $0.key < $1.key }) {
            let g = v.gaps, e = v.errs.filter { !$0.isNaN }
            guard g.count > 2, !e.isEmpty else { continue }
            let gm = g.reduce(0, +) / Double(g.count), em = e.reduce(0, +) / Double(e.count)
            let gsd = (g.map { ($0 - gm) * ($0 - gm) }.reduce(0, +) / Double(g.count)).squareRoot()
            let esd = (e.map { ($0 - em) * ($0 - em) }.reduce(0, +) / Double(e.count)).squareRoot()
            let hist = Dictionary(grouping: g, by: { ($0 / 4.1667).rounded() * 4.1667 }).mapValues(\.count).sorted { $0.key < $1.key }
                .map { String(format: "%.1f:%d", $0.key, $0.value) }.joined(separator: " ")
            fputs(String(format: "screen %d  n=%d dropped=%d  gap mean %.2f sd %.2f max %.2f | shown-meant mean %.2f sd %.2f | %@\n",
                k, g.count, v.errs.count - e.count, gm, gsd, g.max()!, em, esd, hist), stderr)
        }
        stats = [:]
    }
}
