import AppKit
import Metal
import OrchestratorShared

// The live wallpaper: a process of its own, started and stopped by the Orchestrator app, which is also its only
// control (the Wallpaper tab). It draws on a window per screen at the desktop level and has no menu bar item.

let debugTiming = ProcessInfo.processInfo.environment["FLOW_DEBUG"] != nil

// MARK: - Entry

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    func num(_ flag: String, _ def: Double) -> Double {
        if let j = args.firstIndex(of: flag), j + 1 < args.count, let v = Double(args[j + 1]) { return v }
        return def
    }
    let device = MTLCreateSystemDefaultDevice()!
    let r = try Renderer(device: device, pixelFormat: .bgra8Unorm)
    // --play N: run the wallpaper for N seconds (at 24 frames a second, as fast as it goes) before the picture
    let play = num("--play", 0)
    if play > 0 {
        let w = Int(num("--width", 2414)), h = Int(num("--height", 1439)), t1 = num("--time", 0)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget]; td.storageMode = .private
        let tex = device.makeTexture(descriptor: td)!
        for f in 0..<Int(play * 24) {
            let cmd = r.queue.makeCommandBuffer()!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = tex
            pass.colorAttachments[0].storeAction = .dontCare
            r.encode(cmd, pass: pass, size: CGSize(width: w, height: h), time: t1 - play + Double(f) / 24, scene: Scene(rawValue: Int(num("--scene", 1))) ?? .flow)
            cmd.commit(); cmd.waitUntilCompleted()
            RunLoop.main.run(until: Date())
        }
    }
    try r.snapshot(width: Int(num("--width", 2414)), height: Int(num("--height", 1439)),
                   time: num("--time", 0), scene: Scene(rawValue: Int(num("--scene", 1))) ?? .flow, to: URL(fileURLWithPath: args[i + 1]))
    exit(0)
}

if let i = args.firstIndex(of: "--film") ?? args.firstIndex(of: "--record"), i + 1 < args.count {
    // --film film.mov --width W --height H --seconds S --fps F --megabits M --colours p3|srgb: a film of the sea floor for
    // the app to play (see Film.swift), written under another name and given its own when it is whole.
    // --record: the same for any wallpaper (--scene N --time T), for trying things.
    func num(_ flag: String, _ def: Double) -> Double {
        if let j = args.firstIndex(of: flag), j + 1 < args.count, let v = Double(args[j + 1]) { return v }
        return def
    }
    let film = args[i] == "--film"
    // (a film is made for the app that asked: when that app is gone, so is this, and nothing is left half written)
    let asker = getppid()
    let gone = DispatchSource.makeProcessSource(identifier: asker, eventMask: .exit, queue: .global())
    if film {
        gone.setEventHandler { exit(2) }
        gone.resume()
        if getppid() != asker { exit(2) }
    }
    let colours = args.firstIndex(of: "--colours").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "srgb"
    let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, pixelFormat: .bgra8Unorm)
    let to = URL(fileURLWithPath: args[i + 1]), part = to.deletingLastPathComponent().appendingPathComponent("part-" + to.lastPathComponent)
    do {
        try record(r, scene: film ? .seabed : Scene(rawValue: Int(num("--scene", 9))) ?? .flow, width: Int(num("--width", 3456)), height: Int(num("--height", 2234)),
                   from: num("--time", film ? 600 : 50), seconds: num("--seconds", 10), fps: Int(num("--fps", 30)), megabits: num("--megabits", 40),
                   colours: colours, settle: film ? 40 : num("--settle", 0), to: part)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: part, to: to)
    } catch {
        try? FileManager.default.removeItem(at: part)
        fputs("film: \(error)\n", stderr)
        exit(1)
    }
    exit(0)
}

if args.contains("--stream") {
    // --stream --width W --height H --fps F --megabits M: the sea floor live, as native messages on stdout (Stream.swift)
    func num(_ flag: String, _ def: Double) -> Double {
        if let j = args.firstIndex(of: flag), j + 1 < args.count, let v = Double(args[j + 1]) { return v }
        return def
    }
    streamSeaFloor(width: Int(num("--width", 1280)), height: Int(num("--height", 720)), fps: Int(num("--fps", 30)), megabits: num("--megabits", 4))
}

if let i = args.firstIndex(of: "--fishcheck") {
    // swims the fish for so many seconds and prints how near they came to anything (SeabedShoal.check)
    print(SeabedShoal.shared.check(scene: seabedScene, version: seabedVersion, count: seabedFish, seconds: i + 1 < args.count ? Double(args[i + 1]) ?? 120 : 120))
    exit(0)
}
if args.contains("--bench") {
    // average GPU time per frame for every wallpaper, at one size
    func num(_ flag: String, _ def: Double) -> Double {
        if let j = args.firstIndex(of: flag), j + 1 < args.count, let v = Double(args[j + 1]) { return v }
        return def
    }
    let device = MTLCreateSystemDefaultDevice()!
    let r = try Renderer(device: device, pixelFormat: .bgra8Unorm)
    let w = Int(num("--width", 3456)), h = Int(num("--height", 2234))
    let only = Int(num("--scene", 0))
    for sc in Scene.allCases where only == 0 || sc.rawValue == only { print(sc.title, String(format: "%.2f ms", r.bench(width: w, height: h, scene: sc))) }
    exit(0)
}

// Started by the app: gone when the app is, and a request to stop (SIGTERM) ends it the ordinary way, so that
// the desktop pictures the user had are put back (applicationWillTerminate).
let follows = ProcessInfo.processInfo.environment[WallpaperWire.followParentEnv] == "1"
let parent = getppid()
let parentGone = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
parentGone.setEventHandler { NSApp.terminate(nil) }
signal(SIGTERM, SIG_IGN)
let stopAsked = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
stopAsked.setEventHandler { NSApp.terminate(nil) }
stopAsked.resume()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
if follows {
    parentGone.resume()
    if getppid() != parent { exit(0) }
}
app.run()
