import AVFoundation
import Metal
import CoreVideo
import VideoToolbox

// MARK: - The sea floor, live, for a camera background
//
// --stream: the sea floor drawn as it happens at a call's size, each frame encoded (H.264) and written to stdout as
// a browser native message. The browser extension's native host (orc) starts this with its own stdout, so the
// frames reach the extension with nobody in between, and stops it when the extension lets go (Sources/orc/
// NativeHostWallpaper.swift; extension/src/vanish/CLAUDE.md, Sea Floor background).
//
// It is the user's own sea floor (the same settings, scene, hour and weather as the wallpaper's, unless the host sets
// FLOW_HOUR / FLOW_WEATHER: Vanish Cam asks for midday and clear), but a swim of its own: the fish here are not where the desktop's are. Nothing of the desktop's is touched, and it runs whether the
// wallpaper is on, paused, covered or playing its film.
//
// Messages (JSON, each after its length as 4 bytes, little end first; base64 for the bytes):
//   {"sea":"config","codec":"avc1.PPCCLL","w":W,"h":H,"fps":F,"description":avcC}   before the first key frame
//   {"sea":"frame","key":true|false,"ts":microseconds,"data":one frame, its NAL units each after its length}
// In, on stdin, a line each: "lure U V" (a finger is held up at that point of the picture: the tetras rush to it)
// and "lure off". Bait not heard of for a second is gone.

final class SeaStream {
    private let r: Renderer
    private let width: Int, height: Int, fps: Int
    private var session: VTCompressionSession?
    private var pool: CVPixelBufferPool?
    private var cache: CVMetalTextureCache?
    private let out: Int32                     // the browser's end; nothing else may write there
    private let writing = NSLock()
    private var described = Data()             // the avcC last sent
    private var frame = 0
    private var began = 0.0
    private let t0 = 600.0, settle = 40.0      // as a film: the fish have swum a while before the first frame
    private var timer: Timer?
    private var weatherRead = 0.0
    private var baited = 0.0                   // when the bait was last set (0: there is none)
    private let log = ProcessInfo.processInfo.environment["FLOW_STREAMLOG"] != nil
    private var sentBytes = 0, sentFrames = 0, drawn = 0.0, logged = 0.0

    init(_ r: Renderer, width: Int, height: Int, fps: Int, megabits: Double, out: Int32) throws {
        self.r = r; self.width = width; self.height = height; self.fps = fps; self.out = out
        var s: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &s) == noErr, let s else { throw NSError(domain: "flow", code: 20) }
        session = s
        let set: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, Int(megabits * 1e6)), (kVTCompressionPropertyKey_ExpectedFrameRate, fps),
            // (a key frame every two seconds: the page that joins late, or drops frames, has a picture again by then)
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, fps * 2),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)]
        for (k, v) in set { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
        VTCompressionSessionPrepareToEncodeFrames(s)
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                                    kCVPixelBufferHeightKey as String: height, kCVPixelBufferMetalCompatibilityKey as String: true,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        CVMetalTextureCacheCreate(nil, nil, r.device, nil, &cache)
        guard pool != nil, cache != nil else { throw NSError(domain: "flow", code: 21) }
    }

    private func buffer() -> CVPixelBuffer? {
        guard let pool else { return nil }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        return pb
    }

    private func draw(_ time: Double, into pb: CVPixelBuffer) -> Bool {
        var ct: CVMetalTexture?
        guard let cache else { return false }
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, width, height, 0, &ct)
        guard let ct, let tex = CVMetalTextureGetTexture(ct), let cmd = r.queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].storeAction = .store
        r.encode(cmd, pass: pass, size: CGSize(width: width, height: height), time: time, scene: .seabed)
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed
    }

    /// The weather the wallpaper last fetched (it keeps it in the settings): read now and then, never fetched here.
    private func readWeather() {
        guard let v = flowDefaults.array(forKey: "weatherLast") as? [Double], v.count == 7,
              abs(Date().timeIntervalSinceReferenceDate - v[6]) < 6 * 3600 else { return }
        liveWeather = Weather(cloud: Float(v[0]), rain: Float(v[1]), wind: Float(v[2]), thunder: Float(v[3]))
        if v[5] > v[4], v[4] >= 0 { liveSunTimes = (v[4], v[5]) }
    }

    func run() {
        readWeather()
        // one frame so that everything there is has been made, then the fish alone up to the first frame
        if let pb = buffer() { _ = draw(t0 - settle, into: pb) }
        var t = t0 - settle
        while t < t0 - 0.02 { _ = SeabedShoal.shared.update(time: t, scene: seabedScene, version: seabedVersion, count: seabedFish); t += 1.0 / 30 }
        began = CACurrentMediaTime()
        weatherRead = began
        let timer = Timer(timeInterval: 1.0 / Double(fps), repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        RunLoop.main.run()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if baited > 0, now - baited > 1.0 { baited = 0; SeabedShoal.shared.noBait() }       // (no word of the finger for a second: it is down)
        if now - weatherRead > 60 { weatherRead = now; flowDefaults.synchronize(); readWeather() }
        guard let session, let pb = buffer(), draw(t0 + now - began, into: pb) else { return }
        drawn += CACurrentMediaTime() - now
        let at = CMTime(value: CMTimeValue((now - began) * 1_000_000), timescale: 1_000_000)
        VTCompressionSessionEncodeFrame(session, imageBuffer: pb, presentationTimeStamp: at, duration: .invalid, frameProperties: nil,
                                        infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample else { return }
            self?.send(sample)
        }
        frame += 1
        if log, now - logged >= 5 {
            if logged > 0 {
                fputs(String(format: "stream: %.1f frames/s, %.2f Mbit/s, %.1f ms a frame drawn\n", Double(sentFrames) / (now - logged),
                             Double(sentBytes) * 8 / 1e6 / (now - logged), drawn * 1000 / Double(max(sentFrames, 1))), stderr)
            }
            logged = now; sentBytes = 0; sentFrames = 0; drawn = 0
        }
    }

    /// The bait: where a finger is held up in the picture (0 ... 1 across and down), or nil when it is down.
    func bait(_ at: (u: Float, v: Float)?) {
        guard let at else { baited = 0; SeabedShoal.shared.noBait(); return }
        baited = CACurrentMediaTime()
        SeabedShoal.shared.bait(u: min(max(at.u, 0), 1), v: min(max(at.v, 0), 1), aspect: Float(width) / Float(height))
    }

    /// Reads the asker's words on stdin, a line each: "lure U V" (a finger is up there) or "lure off".
    func listen() {
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                let w = line.split(separator: " ")
                guard w.first == "lure" else { continue }
                let at: (u: Float, v: Float)? = w.count == 3 ? Float(w[1]).flatMap { u in Float(w[2]).map { (u, $0) } } : nil
                DispatchQueue.main.async { self?.bait(at) }
            }
        }
    }

    /// One encoded frame to the browser (on the encoder's thread: one at a time).
    private func send(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample), let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !((notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        var bytes = Data(count: CMBlockBufferGetDataLength(block))
        let copied = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        guard copied == noErr else { return }
        writing.lock(); defer { writing.unlock() }
        if key, let fmt = CMSampleBufferGetFormatDescription(sample),
           let atoms = CMFormatDescriptionGetExtension(fmt, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
           let avcC = atoms["avcC"] as? Data, avcC.count > 3, avcC != described {
            described = avcC
            let codec = String(format: "avc1.%02x%02x%02x", avcC[1], avcC[2], avcC[3])
            write("{\"sea\":\"config\",\"codec\":\"\(codec)\",\"w\":\(width),\"h\":\(height),\"fps\":\(fps),\"description\":\"\(avcC.base64EncodedString())\"}")
        }
        guard !described.isEmpty else { return }
        let ts = Int64(CMSampleBufferGetPresentationTimeStamp(sample).seconds * 1_000_000)
        write("{\"sea\":\"frame\",\"key\":\(key),\"ts\":\(ts),\"data\":\"\(bytes.base64EncodedString())\"}")
        sentBytes += bytes.count; sentFrames += 1
    }

    /// A native message: its length, then the JSON. The browser takes none over a megabyte (no frame comes near it;
    /// one that did is left out, and the picture is whole again at the next key frame).
    private func write(_ json: String) {
        let body = Array(json.utf8)
        guard body.count <= 1_000_000 else { return }
        var all = [UInt8](repeating: 0, count: 4)
        let n = UInt32(body.count)
        all[0] = UInt8(n & 0xff); all[1] = UInt8((n >> 8) & 0xff); all[2] = UInt8((n >> 16) & 0xff); all[3] = UInt8((n >> 24) & 0xff)
        all += body
        var done = 0
        while done < all.count {
            let w = all.withUnsafeBytes { Darwin.write(out, $0.baseAddress! + done, all.count - done) }
            if w <= 0 { if w < 0, errno == EINTR { continue }; exit(0) }          // the browser has gone
            done += w
        }
    }
}

/// Runs --stream; never returns.
func streamSeaFloor(width: Int, height: Int, fps: Int, megabits: Double) -> Never {
    // (whoever asked is gone: so is this)
    let asker = getppid()
    let gone = DispatchSource.makeProcessSource(identifier: asker, eventMask: .exit, queue: .global())
    gone.setEventHandler { exit(0) }
    gone.resume()
    if getppid() != asker { exit(0) }
    signal(SIGPIPE, SIG_IGN)
    // stdout is the browser's: keep it for the frames alone, and send anything else that is printed to stderr
    let out = dup(1)
    dup2(2, 1)
    do {
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, pixelFormat: .bgra8Unorm)
        let s = try SeaStream(r, width: width, height: height, fps: fps, megabits: megabits, out: out)
        s.listen()
        s.run()
    } catch {
        fputs("stream: \(error)\n", stderr)
        exit(1)
    }
    exit(0)
}
