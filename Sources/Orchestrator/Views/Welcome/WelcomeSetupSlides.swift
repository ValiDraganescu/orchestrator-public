import AppKit
import FluidAudio
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// What the features that are on need from this Mac (git, the agent CLIs,
/// gh, …), read from the Doctor's checks. Each row says what is missing and
/// offers the fix: a page to open or a command to copy. Nothing is installed
/// for the user.
struct WelcomeToolsSlide: View {
    @ObservedObject private var features = FeatureSettings.shared
    @Environment(\.openSettings) private var openSettings
    @State private var results: [DoctorCheckResult] = []
    @State private var checking = false
    @State private var copied: String?

    /// The checks of the features that are on, in tour order.
    private var wanted: [String] {
        var ids: [String] = []
        for feature in WelcomeDeck.features where features.isOn(feature) {
            ids += feature.doctorCheckIDs.filter { !ids.contains($0) }
        }
        return ids
    }

    private var rows: [DoctorCheckResult] {
        wanted.compactMap { id in results.first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("What your features need").scaledFont(.system(size: 26, weight: .semibold))
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Check again") { Task { await check() } }.disabled(checking)
            }
            Text("These are the tools on this Mac that the features you kept rely on. Fix what you want now; the rest can wait, and Settings ▸ Doctor shows this list at any time.")
                .scaledFont(.system(size: 14))
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in toolRow(row) }
                }
            }
        }
        .padding(28)
        .task(id: wanted) { await check() }
    }

    private func check() async {
        checking = true
        results = await DoctorRegistry.shared.run(ids: wanted)
        checking = false
    }

    private func toolRow(_ row: DoctorCheckResult) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Self.symbol(row.status))
                .foregroundStyle(Self.color(row.status))
                .scaledFont(.system(size: 16))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).scaledFont(.system(size: 13, weight: .semibold))
                Text(row.detail)
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if row.status != .ok, let impact = row.impact {
                    Text("Without it: \(impact)")
                        .scaledFont(.caption)
                        .foregroundStyle(row.status == .missing ? AppShellTokens.dangerDot : AppShellTokens.warningDot)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if row.status != .ok, let action = DoctorFixAction.from(fix: row.fix) {
                Button {
                    action.perform { tab in
                        UserDefaults.standard.set(tab.rawValue, forKey: SettingsTab.storageKey)
                        openSettings()
                    }
                    if case .copyCommand = action { copied = row.id }
                } label: {
                    Label(copied == row.id ? "Copied" : action.label, systemImage: action.systemImage)
                }
                .help(row.fix ?? "")
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    static func symbol(_ status: DoctorStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .missing: return "xmark.octagon.fill"
        case .off: return "minus.circle"
        }
    }

    static func color(_ status: DoctorStatus) -> Color {
        switch status {
        case .ok: return AppShellTokens.successDot
        case .attention: return AppShellTokens.warningDot
        case .missing: return AppShellTokens.dangerDot
        case .off: return AppShellTokens.mutedDot
        }
    }
}

/// The on-device voice models: speech to text for Dictation, text to speech
/// for Narration. Downloading is optional (each model also downloads on its
/// first use), and both features can be switched off right here.
struct WelcomeVoiceSlide: View {
    @ObservedObject private var features = FeatureSettings.shared
    @StateObject private var downloads = VoiceModelDownloads()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Voice, on this Mac").scaledFont(.system(size: 26, weight: .semibold))
            Text(VoiceModels.machineIsCompatible
                 ? "Dictation and Narration use models that run on this Mac. Download them now, or skip: each one downloads the first time it is needed. If you won't use voice, switch the feature off and nothing is downloaded."
                 : "The voice models need a Mac with Apple silicon, and this one has an Intel processor. Dictation and Narration won't work here, so they are best left off.")
                .scaledFont(.system(size: 14))
                .foregroundStyle(.secondary)
            ForEach([AppFeature.dictation, .narration]) { feature in
                featureCard(feature)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .onAppear { downloads.refresh() }
    }

    private func featureCard(_ feature: AppFeature) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(feature.title, systemImage: feature.icon).scaledFont(.system(size: 14, weight: .semibold))
                    Text(feature.summary).scaledFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Use \(feature.title)", isOn: Binding(get: { features.isOn(feature) }, set: { features.set(feature, on: $0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            if features.isOn(feature), VoiceModels.machineIsCompatible {
                ForEach(VoiceModels.all.filter { $0.feature == feature }) { model in
                    modelRow(model)
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func modelRow(_ model: VoiceModels.Model) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name).scaledFont(.system(size: 12, weight: .medium))
                Text("\(model.role) · about \(model.approxSize)").scaledFont(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch downloads.state[model.id] ?? .absent {
            case .present:
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.successDot)
            case .downloading(let detail):
                ProgressView().controlSize(.small)
                Text(detail).scaledFont(.caption).monospacedDigit().foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).scaledFont(.caption).foregroundStyle(AppShellTokens.dangerDot).lineLimit(1)
                Button("Try again") { downloads.download(model) }
            case .absent:
                Button("Download") { downloads.download(model) }
            }
        }
        .padding(.leading, 4)
    }
}

/// Downloads a voice model through the same FluidAudio calls its feature
/// makes on first use, so the files land where the feature looks for them.
@MainActor
final class VoiceModelDownloads: ObservableObject {
    enum State: Equatable {
        case absent
        case downloading(String)
        case present
        case failed(String)
    }

    @Published private(set) var state: [String: State] = [:]

    /// Reads the disk off main (a directory size walk).
    func refresh() {
        let models = VoiceModels.all
        Task.detached(priority: .userInitiated) {
            let present = models.filter { VoiceModels.isDownloaded($0) }.map(\.id)
            await MainActor.run {
                for model in models {
                    if case .downloading = self.state[model.id] { continue }
                    self.state[model.id] = present.contains(model.id) ? .present : .absent
                }
            }
        }
    }

    private func finish(_ id: String, _ result: State) {
        state[id] = result
    }

    func download(_ model: VoiceModels.Model) {
        if case .downloading = state[model.id] { return }
        state[model.id] = .downloading("Starting…")
        let id = model.id
        let progress: ProgressHandler = { [weak self] p in
            let percent = Int(p.fractionCompleted * 100)
            Task { @MainActor [weak self] in
                guard let self, case .downloading = self.state[id] else { return }
                self.state[id] = .downloading("\(percent)%")
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                switch id {
                case "parakeet-eou":
                    try await StreamingEouAsrManager(chunkSize: .ms320).loadModels(progressHandler: progress)
                case "parakeet-tdt":
                    _ = try await AsrModels.downloadAndLoad(version: .v2, progressHandler: progress)
                default:
                    try await Narrator.prepareEmbeddedVoice()
                }
                await self?.finish(id, .present)
            } catch {
                await self?.finish(id, .failed(error.localizedDescription))
            }
        }
    }
}
