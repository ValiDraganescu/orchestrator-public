import SwiftUI

public extension View {
    /// The app's popover: `.popover` on an opaque ground
    /// (`AppShellTokens.popoverBackground`) instead of the system's glass.
    /// A glass popover let the terminal or file tree behind it show
    /// through, and its rows' secondary text stopped reading. The shape,
    /// arrow and dismissal stay the system's. `scripts/lint.sh` refuses a
    /// bare `.popover(`.
    func solidPopover<Content: View>(
        isPresented: Binding<Bool>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
            content().presentationBackground(AppShellTokens.popoverBackground)
        }
    }
}
