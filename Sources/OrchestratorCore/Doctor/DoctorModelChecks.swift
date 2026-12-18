import Foundation

/// On-device models: the FluidAudio weights the voice features download
/// on first use, and Apple Intelligence for the optional transcript pass. Filesystem only, except
/// the FoundationModels availability query.
public enum DoctorModelChecks {
    public static var checks: [DoctorCheck] { [parakeetTDT, parakeetEOU, kokoro, appleIntelligence] }

    /// FluidAudio's cache; the library owns the layout (`ModelNames`).
    public static var fluidAudioModelsDir: String {
        "\(DoctorProbe.home)/Library/Application Support/FluidAudio/Models"
    }

    /// A model bundle smaller than this is a download that did not finish.
    static let minimumPlausibleBytes: Int64 = 20 * 1024 * 1024

    static let parakeetTDT = DoctorCheck(id: "models.parakeet-tdt", group: .models, name: "Parakeet TDT 0.6B v2", neededBy: ["dictation", "video"]) { c in
        model(c, folder: "parakeet-tdt-0.6b-v2", role: "dictation polish · the video agent's words", approx: "450 MB")
    }

    static let parakeetEOU = DoctorCheck(id: "models.parakeet-eou", group: .models, name: "Parakeet EOU 120M", neededBy: ["dictation"]) { c in
        model(c, folder: "parakeet-eou-streaming", role: "live dictation", approx: "210 MB")
    }

    /// FluidAudio keeps its text-to-speech models apart from the speech
    /// ones, in `~/.cache/fluidaudio/Models` on macOS
    /// (`KokoroAneResourceDownloader`). The check looked in the Parakeet
    /// folder until 2026-12-18 and said "not downloaded" on a Mac that had it.
    public static var fluidAudioVoiceModelsDir: String {
        "\(DoctorProbe.home)/.cache/fluidaudio/Models"
    }

    static let kokoro = DoctorCheck(id: "models.kokoro", group: .models, name: "Kokoro 82M (ANE)", neededBy: ["narration"]) { c in
        model(c, folder: "kokoro-82m-coreml/ANE", role: "voice output · af_heart", approx: "100 MB", in: fluidAudioVoiceModelsDir)
    }

    private static func model(_ c: DoctorCheckBuilder, folder: String, role: String, approx: String,
                              in base: String = fluidAudioModelsDir) -> DoctorCheckResult {
        let path = "\(base)/\(folder)"
        guard DoctorProbe.isDirectory(path) else {
            return c.attention("not downloaded yet · \(role)",
                               impact: "the first use waits for a \(approx) download (needs the network)")
        }
        let bytes = DoctorProbe.directorySize(path)
        let size = DoctorProbe.formatBytes(bytes)
        guard bytes >= minimumPlausibleBytes else {
            return c.attention("\(role) · \(size) at \(DoctorProbe.abbreviate(path)) · looks incomplete",
                               impact: "loading will fail or re-download on first use",
                               fix: "rm -rf '\(path)'")
        }
        return c.ok("\(role) · \(size) · \(DoctorProbe.abbreviate(base))/")
    }

    static let appleIntelligence = DoctorCheck(id: "models.apple-intelligence", group: .models, name: "Apple Intelligence") { c in
        let availability = TranscriptCleaner.availabilityDescription
        let available = TranscriptCleaner.isAvailable
        guard TranscriptCleaner.isEnabled else {
            return c.off("\(availability) · transcript fixing is off by design")
        }
        guard available else {
            return c.attention("\(availability) · transcript fixing is on",
                               impact: "dictation skips the model pass and delivers the raw transcript",
                               fix: "x-apple.systempreferences:com.apple.Siri-Settings.extension")
        }
        return c.ok("\(availability) · transcript fixing is on")
    }
}
