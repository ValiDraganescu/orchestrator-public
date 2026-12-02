import SwiftUI
import UIKit

/// Right-aligned label + value text field used inside Form rows. Bundled
/// with `EntryDetailView`; lives in its own file because that view was
/// brushing the 250-line soft cap from the PRD's acceptance criteria.
struct LabeledTextField: View {
    let label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            TextField(label, text: $text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(keyboard)
        }
    }
}

/// 1-second pulse used by `TOTPDisplay`. Each `TOTPDisplay` owns its own
/// `TOTPTick` via `@StateObject`, so list rows and other static views
/// never re-render on tick — only the active TOTP display does. (Earlier
/// revision used a process-wide `TickPulse.shared`; review caught that
/// every list row was rebuilding its identity every second on long
/// vaults.)
@MainActor
final class TOTPTick: ObservableObject {
    @Published private(set) var tick: Int = 0
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick &+= 1
            }
        }
    }

    deinit { timer?.invalidate() }
}

/// 20-char password generator matching the Mac's `PasswordEntryEditView`:
/// ≥1 lower/upper/digit/symbol, remainder uniform across the full set,
/// then shuffled.
enum PasswordGenerator {
    static func generate() -> String {
        let lower = "abcdefghijklmnopqrstuvwxyz"
        let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let digits = "0123456789"
        let symbols = "!@#$%^&*()_+-=[]{}|;:,.<>?"
        let all = lower + upper + digits + symbols

        var chars: [Character] = []
        chars.append(lower.randomElement()!)
        chars.append(upper.randomElement()!)
        chars.append(digits.randomElement()!)
        chars.append(symbols.randomElement()!)
        for _ in 0..<16 {
            chars.append(all.randomElement()!)
        }
        return String(chars.shuffled())
    }
}

/// Live TOTP code with a per-second progress ring. Owns its own ticker so
/// only this view re-renders on each second.
struct TOTPDisplay: View {
    @StateObject private var tick = TOTPTick()
    /// The current code; for a saved entry this decrypts the secret for
    /// that one computation (`PasswordManagerViewModel.totpCode`).
    let generate: () -> String?
    let period: Int
    let onCopy: (String) -> Void

    var body: some View {
        let code = generate() ?? "------"
        let progress = 1.0 - TOTPGenerator.progress(period: period)

        HStack(spacing: 12) {
            Text(code)
                .font(.system(.title2, design: .monospaced).weight(.semibold))
            Spacer()
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(TOTPGenerator.secondsRemaining(period: period))")
                    .font(.caption2)
            }
            .frame(width: 28, height: 28)
            Button {
                onCopy(code)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.plain)
        }
        // Reading `tick.tick` causes SwiftUI to re-evaluate the body each
        // second so the code + progress ring stay live. The component is
        // re-keyed on the integer to force a fresh layout on rollover.
        .id(tick.tick)
    }
}

/// SecureField with an eye toggle that swaps in a plain TextField so the
/// user can verify a complex password as they type. Toggling rebuilds the
/// field (SecureField and TextField are distinct views), which drops
/// keyboard focus — a known cost of the standard reveal pattern.
struct RevealableSecureField: View {
    let label: String
    @Binding var text: String
    var onSubmit: (() -> Void)? = nil
    // Not `private` — that would make the memberwise init private to this file.
    @State var isRevealed = false

    var body: some View {
        HStack {
            Group {
                if isRevealed {
                    TextField(label, text: $text)
                } else {
                    SecureField(label, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .onSubmit { onSubmit?() }
            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isRevealed ? "Hide password" : "Show password")
        }
    }
}
