import AppKit

/// The small floating "Cloning …" panel the New Project flow shows while
/// `git clone` runs. The spinner is a native `NSProgressIndicator`, which
/// animates in Core Animation, not per-frame on main.
@MainActor
final class CloneProgressPanel {
    private let panel: NSPanel

    init(repo: String, path: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 84),
                        styleMask: [.titled, .utilityWindow],
                        backing: .buffered, defer: false)
        panel.title = "Cloning"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)

        let title = NSTextField(labelWithString: repo)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingMiddle
        let detail = NSTextField(labelWithString: "into \(path)")
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle

        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [spinner, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        row.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
        panel.contentView = content
    }

    func show() {
        panel.center()
        panel.orderFront(nil)
    }

    func close() { panel.close() }
}
