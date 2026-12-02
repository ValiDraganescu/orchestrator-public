import Carbon.HIToolbox
import Combine
import Foundation
import OrchestratorCore

/// ⇧⌥1…⇧⌥9 screenshot that monitor while a dictation or note session is
/// listening; ⇧⌥0 the display under the pointer. Either Shift and either
/// Option work (Carbon hotkey modifiers don't tell sides apart). The keys
/// are registered only while the mic is open, so they stay free for other
/// apps the rest of the time.
@MainActor
final class ScreenshotHotkeys {
    /// Hotkey ids 10…19 (1 = ⌥Space, 2 = ⇧⌥Space).
    private static let firstID: UInt32 = 10
    private static let digitKeys: [Int] = [
        kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
        kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
    ]

    private var hotkeys: [GlobalHotkey] = []
    private var observer: AnyCancellable?

    init(voice: AssistantVoiceController) {
        observer = voice.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak voice] status in
                guard let self, let voice else { return }
                if status == .listening {
                    self.register(voice)
                } else if !self.hotkeys.isEmpty {
                    self.hotkeys = [] // deinit unregisters
                }
            }
    }

    private func register(_ voice: AssistantVoiceController) {
        guard hotkeys.isEmpty else { return }
        for (digit, keyCode) in Self.digitKeys.enumerated() {
            let monitor = digit == 0 ? nil : digit
            if let hotkey = GlobalHotkey(keyCode: UInt32(keyCode), modifiers: UInt32(optionKey | shiftKey),
                                         id: Self.firstID + UInt32(digit),
                                         onPress: { [weak voice] in voice?.screenshotKey(monitor: monitor) }) {
                hotkeys.append(hotkey)
            } else {
                Log.info("AssistantVoice: ⇧⌥\(digit) screenshot hotkey registration failed (taken by another app?)")
            }
        }
    }
}
