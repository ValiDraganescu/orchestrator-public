import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Which display "screenshot 1", "screenshot 2", … captures, plus the
/// session's audio setting. Opened from the Notes sidebar footer.
struct NotesSettingsPopover: View {
    @ObservedObject private var monitors = MonitorAssignments.shared
    @ObservedObject private var notes = NoteTakingController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Monitors")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Text("Say \u{201C}screenshot 1\u{201D} or \u{201C}screenshot 2\u{201D} while taking a note to capture that display. A plain \u{201C}screenshot\u{201D} captures the display under the pointer.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: AppShellTokens.paddingM, verticalSpacing: AppShellTokens.paddingS) {
                ForEach(1...monitors.slotCount, id: \.self) { n in
                    GridRow {
                        Text("Monitor \(n)")
                            .scaledFont(.system(size: 12, weight: .medium))
                        Picker("", selection: binding(for: n)) {
                            if monitors.display(forMonitor: n) == nil {
                                Text(missingLabel(for: n)).tag("")
                            }
                            ForEach(monitors.displays) { display in
                                Text("\(display.name) · \(display.resolution)").tag(display.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 260)
                    }
                }
            }

            Button {
                monitors.identify()
            } label: {
                Label("Identify Displays", systemImage: "number.square")
            }
            .help("Show each display's monitor number on it for a few seconds")

            Divider()

            Toggle("Silence other audio while taking notes", isOn: $notes.silenceOtherAudio)
                .scaledFont(.system(size: 12))
                .help("Pause music and videos and mute other apps for the whole session, so the speakers don't end up in the note")
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 400)
        .onAppear { monitors.refresh() }
    }

    private func binding(for n: Int) -> Binding<String> {
        Binding(
            get: { monitors.display(forMonitor: n)?.id ?? "" },
            set: { uuid in if !uuid.isEmpty { monitors.assign(monitor: n, to: uuid) } }
        )
    }

    private func missingLabel(for n: Int) -> String {
        if n <= monitors.slots.count, let slot = monitors.slots[n - 1] {
            return "\(slot.name) (not connected)"
        }
        return "Not set"
    }
}
