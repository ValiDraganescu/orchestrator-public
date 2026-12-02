import AppKit
import OrchestratorCore

/// Where a finished dictation goes (`AssistantVoiceController.DeliveryTarget`).
@MainActor
enum VoiceDelivery {
    /// Clipboard-first delivery (superwhisper-style): the transcript ALWAYS
    /// lands on the pasteboard so it can't be lost, then is pushed into
    /// whatever the target is. Returns the outcome for the HUD.
    static func deliver(_ final: String, to target: AssistantVoiceController.DeliveryTarget?) async -> String {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(final, forType: .string)

        switch target {
        case .assistantSession(let session):
            // Two-step so the transcript is VISIBLE as typed input in the
            // assistant terminal before it submits: type, give the TUI a
            // beat to render, then Return.
            guard let view = session.view else {
                return "Copied to clipboard — the assistant session isn't running."
            }
            view.send(txt: final)
            try? await Task.sleep(nanoseconds: 500_000_000)
            view.send(txt: "\r")
            return "Sent: \u{201C}\(final)\u{201D}"
        case .focusedInput:
            // Route through the responder chain — terminals (SwiftTerm
            // implements `paste:`), text fields, editors all answer it.
            if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) {
                return "Pasted: \u{201C}\(final)\u{201D}"
            }
            return "Copied to clipboard — no input is focused to paste into."
        case .otherApp:
            if postCommandV() {
                return "Pasted into \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "the frontmost app"): \u{201C}\(final)\u{201D}"
            }
            return "Copied to clipboard — grant Orchestrator Accessibility access (System Settings → Privacy & Security) to paste into other apps automatically."
        case nil:
            return "Copied to clipboard: \u{201C}\(final)\u{201D}"
        }
    }

    /// Simulate ⌘V in the frontmost app. Requires Accessibility trust;
    /// prompts the system dialog on first refusal and returns false (the
    /// text is already on the clipboard, so nothing is lost).
    /// The system Accessibility dialog is shown at most once per launch —
    /// after that a refusal just leaves the text on the clipboard quietly.
    private static var promptedForAccessibility = false

    private static func postCommandV() -> Bool {
        let prompt = !promptedForAccessibility
        promptedForAccessibility = true
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            Log.info("AssistantVoice: not Accessibility-trusted — transcript left on clipboard (grant in System Settings → Privacy & Security → Accessibility)")
            return false
        }
        let src = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 9 /* kVK_ANSI_V */, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
