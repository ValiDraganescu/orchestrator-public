import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Settings → Narration tab. Lifted from Reads /
/// writes the same `TerminalStore` properties + `Narrator` static knobs
/// — Persisted UserDefaults stay
/// in sync.
struct NarrationSettings: View {
    @EnvironmentObject private var store: TerminalStore

    private var narrationBinding: Binding<NarrationMode> {
        Binding(
            get: { store.defaultNarrationMode },
            set: { store.defaultNarrationMode = $0 }
        )
    }

    private var summariseEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.summariseEnabled },
            set: { store.summariseEnabled = $0 }
        )
    }

    private var summaryThresholdBinding: Binding<Double> {
        Binding(
            get: { Double(store.summaryThreshold) },
            set: { store.summaryThreshold = Int($0) }
        )
    }

    // Narrator.volume / pauseOtherAudio are static; bindings nudge a tick
    // so SwiftUI re-evaluates the rows after a write.
    @State private var volumeTick: Int = 0
    private var volumeBinding: Binding<Double> {
        Binding(
            get: { Double(Narrator.volume) },
            set: { newValue in
                Narrator.volume = Float(newValue)
                volumeTick &+= 1
            }
        )
    }

    @State private var pauseOtherTick: Int = 0
    private var pauseOtherBinding: Binding<Bool> {
        Binding(
            get: { Narrator.pauseOtherAudio },
            set: { newValue in
                Narrator.pauseOtherAudio = newValue
                pauseOtherTick &+= 1
            }
        )
    }

    var body: some View {
        Form {
            Section("Narration default") {
                Picker("Mode for new Claude terminals", selection: narrationBinding) {
                    ForEach(NarrationMode.allCases, id: \.self) { mode in
                        Text(label(for: mode)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("Summariser") {
                Toggle("Summarise long assistant turns via Sonnet", isOn: summariseEnabledBinding)
                HStack {
                    Text("Raw-read threshold")
                    Slider(value: summaryThresholdBinding, in: 50...1000, step: 10)
                        .disabled(!store.summariseEnabled)
                    Text("\(store.summaryThreshold) chars")
                        .monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
                Text(summariserExplanation)
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Playback") {
                HStack {
                    Text("Volume")
                    Slider(value: volumeBinding, in: 0.0...1.0)
                    Text("\(Int(Narrator.volume * 100))%")
                        .monospacedDigit()
                        .frame(width: 60, alignment: .trailing)
                }
                .id(volumeTick)
                Text("Audio is peak-normalised before playback so narration lands at roughly the same loudness as Music, Spotify, or YouTube. Use this slider to attenuate if that's too loud.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Silence other audio during narration", isOn: pauseOtherBinding)
                    .id(pauseOtherTick)
                Text("Media players that are playing (YouTube, Spotify, Music, podcast apps) are paused with the Play/Pause key and resumed afterwards; everything else — games, calls, other apps — is muted while the narrator speaks.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
    }

    private var summariserExplanation: String {
        if store.summariseEnabled {
            return "Assistant turns shorter than \(store.summaryThreshold) characters (after markdown stripping) are narrated as-is. Longer turns are compressed to one sentence by Sonnet — with any user-facing questions preserved verbatim."
        } else {
            return "All assistant turns are narrated raw, regardless of length. Long turns may produce long spoken output."
        }
    }

    private func label(for mode: NarrationMode) -> String {
        switch mode {
        case .off: return "Off"
        case .endOfTurn: return "End of turn"
        case .everyStop: return "Every stop"
        }
    }
}
