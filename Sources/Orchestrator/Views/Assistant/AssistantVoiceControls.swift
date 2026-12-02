import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Compact mic toggle + input-device / test menu, hosted in the Assistant
/// header. All live feedback (orb, waveform, partial transcript, verdict,
/// speaking orb) is the floating `VoiceHUD` bubble.
struct AssistantVoiceControls: View {
    @ObservedObject var session: TerminalSession
    /// Owned by `AssistantScreen` (shared with the Option+Space toggle).
    @ObservedObject var voice: AssistantVoiceController

    /// Orb / mic slot size — the bar is sized around it.
    static let slotSize: CGFloat = 22

    /// Input devices snapshot for the menu; refreshed on menu open via
    /// `.onAppear` of the menu content (cheap HAL enumeration). The
    /// default-device name is snapshotted alongside so the menu label
    /// isn't doing HAL property reads on every render pass.
    @State private var inputDevices: [AudioInputDevices.InputDevice] = []
    @State private var systemDefaultName: String?

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            micButton
            audioMenu
        }
    }

    private var micButton: some View {
        Button {
            voice.toggle(session: session)
        } label: {
            Image(systemName: micSymbol)
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(micColor)
                .frame(width: Self.slotSize, height: Self.slotSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // The system's interactive glass, tinted red while listening.
        .glassEffect(voice.isListening ? .regular.tint(.red.opacity(0.35)).interactive() : .regular.interactive(), in: Circle())
        .disabled(toggleDisabled)
        .help(helpText)
        .keyboardShortcut("m", modifiers: [.command, .shift])
    }

    /// Input-device picker + audio tests. Chevron next to the mic so
    /// routing problems ("AirPods mic hears nothing") are fixable and
    /// verifiable right where they surface.
    private var audioMenu: some View {
        Menu {
            Section("Microphone") {
                Button {
                    voice.inputDeviceUID = nil
                } label: {
                    let name = systemDefaultName.map { "System Default (\($0))" } ?? "System Default"
                    if voice.inputDeviceUID == nil {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
                ForEach(inputDevices) { device in
                    Button {
                        voice.inputDeviceUID = device.uid
                    } label: {
                        if voice.inputDeviceUID == device.uid {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            }
            Section("Tests") {
                Button("Test Microphone (2s record + playback)") { voice.testMic() }
                Button("Test Voice Output") { voice.testVoice() }
            }
            Section("Dictation") {
                Toggle("Silence Other Audio While Dictating", isOn: $voice.pauseOtherAudioWhileDictating)
                Toggle("Fix Transcripts with Apple Intelligence", isOn: $voice.modelCleanupEnabled)
                Button("Edit Dictation Vocabulary…") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: DictationVocabulary.ensureFile()))
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose the input device / run audio tests")
        .onAppear { refreshDevices() }
        .onTapGesture { refreshDevices() }
    }

    private func refreshDevices() {
        inputDevices = AudioInputDevices.list()
        systemDefaultName = AudioInputDevices.systemDefaultName()
    }

    private var micSymbol: String {
        switch voice.status {
        case .finalizing, .preparing: return "waveform"
        case .error: return "mic.slash"
        default: return "mic"
        }
    }

    private var micColor: Color {
        switch voice.status {
        case .error: return .orange
        case .listening: return .red
        default: return .secondary
        }
    }

    private var toggleDisabled: Bool {
        switch voice.status {
        case .preparing, .finalizing: return true
        default: return voice.isTakingNotes
        }
    }

    private var helpText: String {
        if voice.isTakingNotes { return "A note-taking session is using the mic — ⇧⌥Space ends it" }
        return voice.isListening
            ? "Stop listening and send (⌥Space / ⇧⌘M)"
            : "Speak to your assistant (⌥Space / ⇧⌘M) — first use downloads the local speech model"
    }
}
