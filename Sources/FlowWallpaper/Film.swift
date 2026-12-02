import AppKit
import AVFoundation

// MARK: - The sea floor as a film
//
// Drawing the sea floor costs the graphics chip the same work for every frame, however little has changed since
// the last one; showing a film of it costs next to nothing (the chip's video decoder does it, and the system lays
// the frames on the screen itself). So the wallpaper is a film of itself: a helper (this program, started with
// --film) draws a minute of it into a file, and the app plays that minute round and round. When the light, the
// weather or the scene changes, a new minute is recorded and the picture dissolves into it. Until a film is ready,
// and while a scene is being changed, the sea floor is drawn live as before.
//
// A minute that ends is not where it began: the fish are elsewhere, the waves another way up. So two players of the
// same film take turns, each fading in from the film's start over the other's last two seconds.

/// One screen's film, playing.
final class FilmShow {
    let url: URL
    let key: String
    let layer = CALayer()              // what the window shows: the two players' pictures
    private let length: Double, fade: Double
    private var players: [AVPlayer] = [], pictures: [AVPlayerLayer] = [], watchers: [Any] = []
    private var front = 0              // the player whose turn it is
    private var turning = false        // both are playing: one fading in over the other
    private var playing = false
    private var turn = 0               // counts the turns, so a fade's end knows whether it is still the latest

    /// `length`: the seconds a turn lasts; the film is `fade` seconds longer.
    init(url: URL, key: String, length: Double, fade: Double, frame: CGRect) {
        self.url = url; self.key = key; self.length = length; self.fade = fade
        layer.frame = frame
        layer.isOpaque = true
        layer.backgroundColor = .black
        layer.actions = ["sublayers": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
        for i in 0..<2 {
            let p = AVPlayer(playerItem: AVPlayerItem(url: url))
            p.isMuted = true
            p.preventsDisplaySleepDuringVideoPlayback = false
            p.allowsExternalPlayback = false
            p.automaticallyWaitsToMinimizeStalling = false
            p.actionAtItemEnd = .pause
            let l = AVPlayerLayer(player: p)
            l.frame = layer.bounds
            l.videoGravity = .resize
            l.isOpaque = true
            l.actions = ["opacity": NSNull(), "hidden": NSNull(), "zPosition": NSNull()]
            l.isHidden = i == 1
            layer.addSublayer(l)
            players.append(p); pictures.append(l)
            let at = NSValue(time: CMTime(seconds: length, preferredTimescale: 600))
            watchers.append(p.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in self?.handOver(from: i) })
        }
    }

    /// Whether the first frame can be shown.
    var ready: Bool { pictures[0].isReadyForDisplay }
    var failed: Bool { players[0].currentItem?.status == .failed }

    private var seen = -1.0, seenAt = 0.0
    /// Looked at every few seconds: false when the film no longer plays (its file gone, the player given up, or
    /// a quarter of a minute without it moving on). A turn that was missed is taken now.
    func well() -> Bool {
        let p = players[front], now = CACurrentMediaTime()
        if p.error != nil || p.currentItem?.status == .failed { return false }
        guard playing, !turning else { seen = -1; return true }
        let t = p.currentTime().seconds
        if t > length + 0.5 { handOver(from: front); seen = -1; return true }
        if t != seen || seen < 0 { seen = t; seenAt = now }
        return now - seenAt < 15
    }

    func setPlaying(_ on: Bool) {
        guard on != playing else { return }
        playing = on
        if on { players[front].play(); if turning { players[1 - front].play() } } else { players.forEach { $0.pause() } }
    }

    /// The film has run its length: the other player starts it again from the beginning, fading in over this one.
    private func handOver(from i: Int) {
        guard i == front, !turning else { return }
        let j = 1 - i
        turn += 1
        let mine = turn
        turning = true
        front = j
        pictures[j].zPosition = 1; pictures[i].zPosition = 0
        pictures[j].opacity = 0
        pictures[j].isHidden = false
        if playing { players[j].play() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0; a.toValue = 1; a.duration = fade
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pictures[j].add(a, forKey: "fade")
        pictures[j].opacity = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.05) { [weak self] in
            guard let self, self.turn == mine else { return }
            self.turning = false
            self.pictures[i].isHidden = true
            self.players[i].pause()
            self.players[i].seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func close() {
        for (p, w) in zip(players, watchers) { p.removeTimeObserver(w); p.pause(); p.replaceCurrentItem(with: nil) }
        watchers = []
        layer.removeFromSuperlayer()
    }
}

/// What a film is a film of: everything that changes the picture. Two screens of one size share a film.
struct FilmWanted: Equatable {
    var settings: String               // the scene and all that is chosen for it, the size, the frame rate
    var hour: Float, weather: Weather  // the light and the weather it is recorded under
    var width: Int, height: Int, megabits: Double, colours: String
    /// (by the light of the hour, not the hour itself: hours of the same light share a film)
    var key: String {
        let l = seabedScene.light(hour: hour)
        return FilmWanted.hash("\(settings)|\(l.from)|\(l.light)|\(l.night)|\(weather.cloud),\(weather.rain),\(weather.wind),\(weather.thunder)")
    }
    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}

/// Records the films and puts them on the screens.
final class FilmDirector {
    static let seconds = Double(ProcessInfo.processInfo.environment["FLOW_FILM_SECONDS"] ?? "") ?? 60
    static let fade = 2.0
    /// Films are large: the light of the day in steps of this many to the hour, a new film for each.
    static let stepsAnHour: Float = 2
    let folder: URL
    private var recording: (key: String, process: Process)?
    private var settings = "", settingsSince = 0.0
    private var unwanted: [String: Double] = [:]     // films no screen wants, and since when
    private var failed: [String: Double] = [:]       // films that could not be made, and when: not tried again at once
    private var log = ProcessInfo.processInfo.environment["FLOW_FILMLOG"] != nil

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        folder = caches.appendingPathComponent(flowSuite).appendingPathComponent("films")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Whether the wallpaper is to be a film at all.
    static var wanted: Bool {
        scene == .seabed && seabedHour != -2 && ProcessInfo.processInfo.environment["FLOW_FILM"] != "0"
            && (flowDefaults.object(forKey: "seabedFilm") as? Bool ?? true)
    }

    /// Everything chosen for the scene, as the helper will read it: what is stored for the app, and what was given
    /// to it when it was started.
    private func settingsNow() -> String {
        let d = flowDefaults.dictionaryRepresentation()
        let stored = d.keys.filter { $0.hasPrefix("seabed") && !["seabedSceneName", "seabedFilm"].contains($0) }.sorted()
            .map { "\($0)=\(d[$0] ?? "")" }.joined(separator: ";")
        let given = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("FLOW_") && !$0.key.hasPrefix("FLOW_FILM") && $0.key != "FLOW_COVERED" && $0.key != "FLOW_COVERLOG" }
            .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
        let built = (try? FileManager.default.attributesOfItem(atPath: flowExecutable?.path ?? ""))?[.modificationDate] as? Date
        return "3|\(stored)|\(given)|\(framesPerSecond)|\(built?.timeIntervalSince1970 ?? 0)|\(FilmDirector.seconds)"
    }

    func wanted(for w: WallpaperWindow) -> FilmWanted {
        let hour = seabedHour >= 0 ? Float(seabedHour) / 10 : (seabedSunHour() * FilmDirector.stepsAnHour).rounded() / FilmDirector.stepsAnHour
        var weather = weatherWanted()
        // (in steps: the weather outside changes a little at every look, and each change would be a new film)
        func round(_ v: Float) -> Float { (v * 5).rounded() / 5 }
        weather = Weather(cloud: round(weather.cloud), rain: round(weather.rain), wind: round(weather.wind), thunder: round(weather.thunder))
        let width = Int(w.drawableSize.width), height = Int(w.drawableSize.height)
        // a screen of fine pixels shows less of what the film loses than one whose every pixel can be seen
        let megabits = Double(ProcessInfo.processInfo.environment["FLOW_FILM_MBPS"] ?? "") ?? (w.fine ? 45 : 70) * Double(width * height) / 7.4e6 * Double(framesPerSecond) / 30
        return FilmWanted(settings: settingsNow() + "|\(width)x\(height)|\(Int(megabits))", hour: hour.truncatingRemainder(dividingBy: 24), weather: weather,
                          width: width, height: height, megabits: megabits, colours: "srgb")
    }

    func file(_ key: String) -> URL { folder.appendingPathComponent("\(key).mov") }

    /// Looks at what each screen shows and what it should show: puts a film that is there on its screen, has one
    /// made that is not, and goes back to drawing live where what is chosen for the scene has changed.
    /// `live`: called to have a screen drawn live again or no longer.
    func look(at windows: [WallpaperWindow], awake: Bool, changed: @escaping () -> Void) {
        guard FilmDirector.wanted else {
            if windows.contains(where: { $0.film != nil || $0.filmComing != nil }) { windows.forEach { drop($0) }; changed() }
            stopRecording()
            return
        }
        let now = CACurrentMediaTime()
        let s = settingsNow()
        if s != settings { settings = s; settingsSince = settingsSince == 0 ? -100 : now }
        var keys = Set<String>()
        for w in windows {
            let want = wanted(for: w), key = want.key
            keys.insert(key)
            if let f = w.film { keys.insert(f.key) }
            // a film that has stopped playing: live, and the film made again
            if let f = w.film, !f.well() {
                if log { fputs("film: \(f.key) has stopped\n", stderr) }
                try? FileManager.default.removeItem(at: f.url)
                drop(w); changed()
            }
            if w.film?.key == key || w.filmComing?.key == key { continue }
            // something chosen for the scene has changed: it shows at once, drawn live, and as a film when one is made
            if let f = w.film, w.filmSettings != want.settings { if log { fputs("film: \(f.key) no longer the scene: live\n", stderr) }; drop(w); changed() }
            if FileManager.default.fileExists(atPath: file(key).path) {
                show(key, settings: want.settings, on: w, changed: changed)
            } else if recording == nil, awake, w.running, (w.slow ?? 30) > 1 || w.film == nil, now - settingsSince > 6, now - (failed[key] ?? -1000) > 300 {
                // (a screen of which next to nothing shows keeps the film it has, whatever the hour; one with no
                // film gets one all the same, so that the scene itself need not be held for it)
                record(want) { [weak self] in self?.look(at: windows, awake: awake, changed: changed) }
            }
        }
        if let r = recording, !keys.contains(r.key) { stopRecording() }
        // films no screen shows or is about to show are thrown away
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = f.deletingPathExtension().lastPathComponent
            if name.hasPrefix("part-") ? recording?.key != String(name.dropFirst(5)) : !keys.contains(name) {
                // (not at once: the weather or the hour may only just have been found out, or be on its way back)
                if now - (unwanted[name] ?? now) > 120 || name.hasPrefix("part-") { try? FileManager.default.removeItem(at: f); unwanted[name] = nil }
                else if unwanted[name] == nil { unwanted[name] = now }
            } else { unwanted[name] = nil }
        }
    }

    private func show(_ key: String, settings: String, on w: WallpaperWindow, changed: @escaping () -> Void) {
        w.filmComing?.close()
        let show = FilmShow(url: file(key), key: key, length: FilmDirector.seconds, fade: FilmDirector.fade, frame: w.view.bounds)
        w.filmComing = show
        show.layer.opacity = 0
        show.layer.zPosition = 10
        w.view.layer?.addSublayer(show.layer)
        if log { fputs("film: \(key) coming to \(Int(w.drawableSize.width))x\(Int(w.drawableSize.height))\n", stderr) }
        // when its first frame is there it fades in over what the screen shows, and that is put away
        var tries = 0
        func wait() {
            guard w.filmComing === show else { return }
            tries += 1
            if show.failed || tries > 100 {
                if log { fputs("film: \(key) cannot be played\n", stderr) }
                show.close(); w.filmComing = nil
                try? FileManager.default.removeItem(at: show.url)
                failed[key] = CACurrentMediaTime()
                changed()
                return
            }
            guard show.ready else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait() }; return }
            show.setPlaying(true)
            // (nothing to fade over: a screen that has shown nothing yet)
            let over = w.film != nil || w.drawn > 0
            let fade = over ? FilmDirector.fade : 0.01
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0; a.toValue = 1; a.duration = fade
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            show.layer.add(a, forKey: "fade")
            show.layer.opacity = 1
            DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.05) { [weak self] in
                guard w.filmComing === show else { return }
                w.film?.close()
                w.film = show; w.filmComing = nil; w.filmSettings = settings
                show.layer.zPosition = 5
                if self?.log == true { fputs("film: \(key) showing\n", stderr) }
                changed()
            }
        }
        wait()
    }

    /// Back to the live picture on this screen.
    private func drop(_ w: WallpaperWindow) {
        w.filmComing?.close(); w.filmComing = nil
        guard let f = w.film else { return }
        w.film = nil; w.filmSettings = nil
        // (the film stays up for the moment the live picture needs to be drawn again)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { f.close() }
    }

    private func record(_ want: FilmWanted, done: @escaping () -> Void) {
        guard let exe = flowExecutable else { return }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--film", file(want.key).path, "--width", "\(want.width)", "--height", "\(want.height)", "--fps", "\(framesPerSecond)",
                       "--seconds", "\(FilmDirector.seconds + FilmDirector.fade)", "--megabits", "\(want.megabits)", "--colours", want.colours]
        var env = ProcessInfo.processInfo.environment
        env["FLOW_FILM_HOUR"] = "\(want.hour)"
        env["FLOW_FILM_WEATHER"] = "\(want.weather.cloud),\(want.weather.rain),\(want.weather.wind),\(want.weather.thunder)"
        p.environment = env
        p.qualityOfService = .utility
        p.standardOutput = FileHandle.nullDevice
        if !log { p.standardError = FileHandle.nullDevice }
        let key = want.key
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self, self.recording?.process === p else { return }
                self.recording = nil
                if p.terminationStatus != 0 || !FileManager.default.fileExists(atPath: self.file(key).path) { self.failed[key] = CACurrentMediaTime() }
                if self.log { fputs("film: \(key) recorded, status \(p.terminationStatus)\n", stderr) }
                done()
            }
        }
        do { try p.run(); recording = (key, p); if log { fputs("film: recording \(key) \(want.width)x\(want.height) hour \(want.hour) \(want.weather) \(Int(want.megabits)) Mbit/s\n", stderr) } }
        catch { failed[key] = CACurrentMediaTime() }
    }

    func stopRecording() {
        guard let r = recording else { return }
        recording = nil
        r.process.terminate()
    }
}
