import SwiftUI
import OrchestratorShared
import OrchestratorUI

/// One control of the helper, drawn by its kind (`WallpaperWire.Kind`).
struct WallpaperControlRow: View {
    let control: WallpaperWire.Control
    let send: (String, String) -> Void
    let delete: (WallpaperDeletion) -> Void

    var body: some View {
        switch control.kind {
        case .library:
            library
        case .note:
            Text(control.detail ?? control.title)
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack(spacing: AppShellTokens.paddingXL) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(control.title)
                        .scaledFont(.system(size: 13))
                    if let detail = control.detail, control.kind != .text || detail.count > 20 {
                        Text(detail)
                            .scaledFont(.caption)
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: AppShellTokens.paddingL)
                value
            }
        }
    }

    @ViewBuilder
    private var value: some View {
        switch control.kind {
        case .choice:
            WallpaperChoicePicker(control: control) { send(control.id, $0) }
        case .toggle:
            Toggle(control.title, isOn: Binding(get: { control.value == "1" }, set: { send(control.id, $0 ? "1" : "0") }))
                .toggleStyle(.switch)
                .labelsHidden()
        case .action:
            Button(control.title) { send(control.id, "") }
        case .text:
            WallpaperTextField(control: control) { send(control.id, $0) }
        case .note, .library:
            EmptyView()
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            Text(control.title)
                .scaledFont(.system(size: 13))
            ForEach(control.choices) { choice in
                HStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: choice.value == control.value ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(choice.value == control.value ? Color.accentColor : AppShellTokens.tertiaryInk)
                    Text(choice.title)
                        .scaledFont(.system(size: 13))
                        .lineLimit(1)
                    Spacer(minLength: AppShellTokens.paddingL)
                    Button("Show") { send(control.id, choice.value) }
                        .disabled(choice.value == control.value)
                    if let deleteID = control.deleteID {
                        Button { delete(WallpaperDeletion(commandID: deleteID, name: choice.value)) } label: {
                            Image(systemName: "trash")
                        }
                        .help("Delete this saved scene")
                        .accessibilityLabel("Delete \(choice.title)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A choice: a segmented control while the choices are few and short, a
/// pop-up menu otherwise (grouped choices in submenus).
private struct WallpaperChoicePicker: View {
    let control: WallpaperWire.Control
    let pick: (String) -> Void

    private var isShort: Bool {
        control.choices.count <= 6 && control.choices.allSatisfy { $0.group == nil }
            && control.choices.reduce(0) { $0 + $1.title.count } <= 44
    }

    var body: some View {
        let selection = Binding(get: { control.value }, set: { if $0 != control.value { pick($0) } })
        if isShort {
            Picker(control.title, selection: selection) {
                ForEach(control.choices) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } else {
            Menu {
                ForEach(Self.entries(control.choices)) { entry in
                    if entry.members.count == 1, entry.group == nil {
                        item(entry.members[0])
                    } else {
                        Menu(entry.group ?? "") { ForEach(entry.members) { item($0) } }
                    }
                }
            } label: {
                Text(control.choices.first { $0.value == control.value }?.title ?? control.value)
                    .scaledFont(.system(size: 13))
            }
            .fixedSize()
        }
    }

    private func item(_ choice: WallpaperWire.Choice) -> some View {
        Button { pick(choice.value) } label: {
            if choice.value == control.value { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
        }
    }

    struct Entry: Identifiable {
        var id: String
        var group: String?
        var members: [WallpaperWire.Choice]
    }

    /// The choices in their order, those of one group gathered where the group first appears.
    static func entries(_ choices: [WallpaperWire.Choice]) -> [Entry] {
        var entries: [Entry] = []
        for choice in choices {
            if let group = choice.group, let at = entries.firstIndex(where: { $0.group == group }) {
                entries[at].members.append(choice)
            } else {
                entries.append(Entry(id: choice.group.map { "group-" + $0 } ?? choice.value, group: choice.group, members: [choice]))
            }
        }
        return entries
    }
}

/// A text the user types, sent with Return or the button.
private struct WallpaperTextField: View {
    let control: WallpaperWire.Control
    let submit: (String) -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            TextField(control.detail.flatMap { $0.count <= 20 ? $0 : nil } ?? control.title, text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .onSubmit { submit(text) }
            Button(control.button ?? "Set") { submit(text) }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { text = control.value }
        .onChange(of: control.value) { _, value in text = value }
    }
}
