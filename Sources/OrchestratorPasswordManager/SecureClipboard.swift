#if os(iOS)
import UIKit
#else
import AppKit
#endif
import Foundation

/// Clipboard helper that copies text and auto-clears after a timeout
public final class SecureClipboard {
    public static let shared = SecureClipboard()

    private var clearWorkItem: DispatchWorkItem?
    private let clearDelay: TimeInterval = 30.0

    private init() {}

    /// Copy text to clipboard and schedule auto-clear after 30 seconds
    public func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #endif

        scheduleClear()
    }

    /// Copy text without auto-clear (for non-sensitive data like URLs)
    public func copyPersistent(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #endif
    }

    /// Cancel any pending clear operation
    public func cancelClear() {
        clearWorkItem?.cancel()
        clearWorkItem = nil
    }

    /// Immediately clear the clipboard
    public func clear() {
        cancelClear()
        #if os(iOS)
        UIPasteboard.general.string = ""
        #else
        NSPasteboard.general.clearContents()
        #endif
    }

    private func scheduleClear() {
        cancelClear()

        let workItem = DispatchWorkItem { [weak self] in
            self?.clear()
        }
        clearWorkItem = workItem

        DispatchQueue.main.asyncAfter(deadline: .now() + clearDelay, execute: workItem)
    }
}
