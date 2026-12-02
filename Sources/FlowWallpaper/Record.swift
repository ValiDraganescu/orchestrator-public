import AVFoundation
import Metal
import CoreVideo
import VideoToolbox

/// How a film says what its numbers mean. The live picture goes to the screen as it is, so the film has to say
/// "these are the screen's own colours", or the system would change them on the way: a P3 screen's film is marked
/// P3, any other's sRGB (FLOW_FILM_COLOR: p3, srgb or 709).
func filmColours(_ kind: String) -> [String: Any] {
    switch kind {
    case "p3": return [AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                       AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    case "709": return [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    default: return [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                     AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    }
}

/// Renders `seconds` of a wallpaper at `fps` straight into an HEVC film: each frame is drawn into a picture the
/// encoder takes as it is, nothing is copied. `settle`: seconds the fish swim before the first frame, so the film
/// does not open on them where they are put at the start.
func record(_ r: Renderer, scene: Scene, width: Int, height: Int, from t0: Double, seconds: Double, fps: Int, megabits: Double,
            colours: String = "srgb", settle: Double = 0, to url: URL) throws {
    let env = ProcessInfo.processInfo.environment
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    var compression: [String: Any] = [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                                      AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: Int(env["FLOW_GOP"] ?? "") ?? fps * 4,
                                      AVVideoAllowFrameReorderingKey: env["FLOW_REORDER"] != "0"]
    if let q = env["FLOW_QUALITY"].flatMap({ Double($0) }) { compression[AVVideoQualityKey] = q } else { compression[AVVideoAverageBitRateKey] = Int(megabits * 1e6) }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: filmColours(colours), AVVideoCompressionPropertiesKey: compression])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height, kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? NSError(domain: "flow", code: 5) }
    writer.startSession(atSourceTime: .zero)
    var cache: CVMetalTextureCache?
    CVMetalTextureCacheCreate(nil, nil, r.device, nil, &cache)
    guard let cache, let pool = adaptor.pixelBufferPool else { throw NSError(domain: "flow", code: 6) }
    func draw(_ time: Double, into pb: CVPixelBuffer) throws -> Double {
        var ct: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, width, height, 0, &ct)
        guard let ct, let tex = CVMetalTextureGetTexture(ct), let cmd = r.queue.makeCommandBuffer() else { throw NSError(domain: "flow", code: 7) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].storeAction = .store
        r.encode(cmd, pass: pass, size: CGSize(width: width, height: height), time: time, scene: scene)
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.gpuEndTime - cmd.gpuStartTime
    }
    func buffer() throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { throw NSError(domain: "flow", code: 8) }
        return pb
    }
    if settle > 0, scene == .seabed {
        // one frame so that everything there is has been made, then the fish alone up to the first frame
        _ = try draw(t0 - settle, into: try buffer())
        var t = t0 - settle
        while t < t0 - 0.02 { _ = SeabedShoal.shared.update(time: t, scene: seabedScene, version: seabedVersion, count: seabedFish); t += 1.0 / 30 }
    }
    let frames = Int((seconds * Double(fps)).rounded())
    let began = Date()
    var gpu = 0.0
    for f in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        let pb = try buffer()
        gpu += try draw(t0 + Double(f) / Double(fps), into: pb)
        if !adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))) { throw writer.error ?? NSError(domain: "flow", code: 9) }
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? NSError(domain: "flow", code: 10) }
    let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    print(String(format: "%d frames in %.1f s, gpu %.2f s, %.1f MB", frames, Date().timeIntervalSince(began), gpu, Double(size) / 1e6))
}
