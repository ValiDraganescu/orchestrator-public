import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// Typed fields for a query's parameters (`:name` / `$n`): the server's
/// type beside each name, an enum as a picker of its labels, a boolean as
/// true / false, and a NULL toggle. A row for the console, a column for
/// the saved query panel.
struct ParameterFields: View {
    let names: [String]
    /// Server types by name (`describeParameters`); missing = not asked yet.
    let types: [String: String]
    @Binding var values: [String: String?]
    let schema: SchemaSnapshot?
    var vertical = false

    var body: some View {
        if vertical {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                ForEach(names, id: \.self) { field($0) }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppShellTokens.paddingL) {
                    ForEach(names, id: \.self) { field($0) }
                }
            }
        }
    }

    static func label(_ name: String) -> String { Int(name) != nil ? "$\(name)" : ":\(name)" }

    private func field(_ name: String) -> some View {
        let type = types[name]
        let isNull = values[name].map { $0 == nil } ?? false
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(Self.label(name)).scaledFont(.system(size: 11, weight: .semibold, design: .monospaced))
                Text(type ?? "type unknown").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            HStack(spacing: 4) {
                input(name, type: type)
                    .disabled(isNull)
                    .opacity(isNull ? 0.4 : 1)
                Toggle("NULL", isOn: Binding(
                    get: { isNull },
                    set: { on in values[name] = on ? .some(nil) : .some("") }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Send NULL")
            }
        }
        .frame(minWidth: vertical ? nil : 170, alignment: .leading)
    }

    @ViewBuilder
    private func input(_ name: String, type: String?) -> some View {
        let text = Binding<String>(
            get: { (values[name] ?? nil) ?? "" },
            set: { values[name] = .some($0) }
        )
        if let type, let e = schema?.enumType(named: type), !e.enumLabels.isEmpty {
            Picker("", selection: text) {
                Text("—").tag("")
                ForEach(e.enumLabels, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(minWidth: 120)
        } else if type == "boolean" || type == "bool" {
            Picker("", selection: text) {
                Text("—").tag("")
                Text("true").tag("true")
                Text("false").tag("false")
            }
            .labelsHidden()
            .frame(width: 90)
        } else {
            TextField(placeholder(type), text: text)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12, design: .monospaced))
                .databaseField()
                .frame(minWidth: 120)
        }
    }

    private func placeholder(_ type: String?) -> String {
        switch type {
        case "uuid": return "00000000-0000-…"
        case "date": return "2026-10-23"
        case "timestamp with time zone", "timestamptz", "timestamp without time zone", "timestamp": return "2026-10-23 00:00"
        case let t?: return t
        case nil: return "value"
        }
    }
}
