import AppKit
import Carbon.HIToolbox
import OrchestratorShared

/// System-wide hotkey via Carbon `RegisterEventHotKey` — fires whether or
/// not Orchestrator is frontmost, and (unlike `NSEvent` global monitors)
/// SWALLOWS the keystroke so the frontmost app never sees it. Needs no
/// Accessibility / Input Monitoring permission. Used for Option+Space
/// dictation and Shift+Option+Space note-taking; the handler runs on the
/// main thread.
///
/// Every instance installs its own handler on the application target, and
/// Carbon calls them newest-first until one returns `noErr` — so each
/// handler answers only for its own hotkey id and passes the rest on
/// (`eventNotHandledErr`). Ids must be unique per process.
final class GlobalHotkey {
    private static let signature = OSType(0x4F52_4348) // 'ORCH'

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let id: UInt32
    private let onPress: () -> Void

    /// - Parameters:
    ///   - keyCode: virtual key code (e.g. `kVK_Space`).
    ///   - modifiers: Carbon modifier mask (e.g. `optionKey`).
    ///   - id: unique per hotkey in this process.
    ///   - allowInLab: only for a hotkey the Lab has its own keys for
    ///     (the launcher's, stored per app).
    init?(keyCode: UInt32, modifiers: UInt32, id: UInt32, allowInLab: Bool = false, onPress: @escaping () -> Void) {
        // The Lab runs beside the daily driver; a second registration of
        // the same keys would steal them from it.
        guard allowInLab || !AppFlavor.isLab else { return nil }
        self.id = id
        self.onPress = onPress
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            guard status == noErr, pressed.signature == GlobalHotkey.signature, pressed.id == hotkey.id else {
                return OSStatus(eventNotHandledErr)
            }
            hotkey.onPress()
            return noErr
        }, 1, &spec, selfPtr, &handlerRef)
        guard installStatus == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let regStatus = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard regStatus == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
