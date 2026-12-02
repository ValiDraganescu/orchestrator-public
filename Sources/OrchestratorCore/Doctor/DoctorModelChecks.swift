import Foundation

/// On-device models: the FluidAudio weights the voice features download
/// on first use, the mlx-audio venv the narrator falls back to, and Apple
/// Intelligence for the optional transcript pass. Filesystem only, except
/// the FoundationModels availability query.
public enum DoctorModelChecks {
    public static var checks: [DoctorCheck] { [parakeetTDT, parakeetEOU, kokoro, mlxAudio, appleIntelligence] }

    /// FluidAudio's cache; the library owns the layout (`ModelNames`).
    public static var fluidAudioModelsDir: String {
        "\(DoctorProbe.home)/Library/Application Support/FluidAudio/Models"
    }

    /// A model bundle smaller than this is a download that did not finish.
    static let minimumPlausibleBytes: Int64 = 20 * 1024 * 1024

    static let parakeetTDT = DoctorCheck(id: "models.parakeet-tdt", group: .models, name: "Parakeet TDT 0.6B v2", neededBy: ["dictation"]) { c in
        model(c, folder: "parakeet-tdt-0.6b-v2", role: "dictation polish", approx: "450 MB")
    }

    static let parakeetEOU = DoctorCheck(id: "models.parakeet-eou", group: .models, name: "Parakeet EOU 120M", neededBy: ["dictation"]) { c in
        model(c, folder: "parakeet-eou-streaming", role: "live dictation", approx: "210 MB")
    }

    static let kokoro = DoctorCheck(id: "models.kokoro", group: .models, name: "Kokoro 82M (ANE)", neededBy: ["narration"]) { c in
        model(c, folder: "kokoro-82m-coreml/ANE", role: "voice output · af_heart", approx: "350 MB")
    }

    private static func model(_ c: DoctorCheckBuilder, folder: String, role: String, approx: String) -> DoctorCheckResult {
        let path = "\(fluidAudioModelsDir)/\(folder)"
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
        return c.ok("\(role) · \(size) · \(DoctorProbe.abbreviate(fluidAudioModelsDir))/")
    }

    static let mlxAudio = DoctorCheck(id: "models.mlx-audio", group: .models, name: "mlx-audio venv", neededBy: ["narration"]) { c in
        let python = Narrator.configuredPythonPath
        let venv = ((python as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        guard FileManager.default.isExecutableFile(atPath: python) else {
            return c.attention("\(DoctorProbe.abbreviate(venv)) missing",
                               impact: "the TTS fallback and the orc-use-audio skill cannot speak",
                               fix: "https://github.com/Blaizzy/mlx-audio")
        }
        guard let installed = installedMLXAudio(venv: venv) else {
            return c.attention("\(DoctorProbe.abbreviate(venv)) · python present, mlx_audio package missing",
                               impact: "the TTS fallback and the orc-use-audio skill cannot speak",
                               fix: "\(DoctorProbe.abbreviate(python)) -m pip install mlx-audio")
        }
        return c.ok("\(DoctorProbe.abbreviate(venv)) · \(installed) · \(Narrator.configuredModel) · TTS fallback and orc-use-audio")
    }

    /// `mlx-audio 0.4.3` when the package is in the venv's site-packages,
    /// as a regular or an editable install (both leave a `.dist-info`).
    static func installedMLXAudio(venv: String) -> String? {
        let fm = FileManager.default
        let lib = (venv as NSString).appendingPathComponent("lib")
        for python in (try? fm.contentsOfDirectory(atPath: lib)) ?? [] where python.hasPrefix("python") {
            let site = "\(lib)/\(python)/site-packages"
            for entry in (try? fm.contentsOfDirectory(atPath: site)) ?? [] {
                if entry == "mlx_audio" { return "mlx-audio" }
                if entry.hasPrefix("mlx_audio-"), entry.hasSuffix(".dist-info") {
                    let version = entry.dropFirst("mlx_audio-".count).dropLast(".dist-info".count)
                    return "mlx-audio \(version)"
                }
            }
        }
        return nil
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
