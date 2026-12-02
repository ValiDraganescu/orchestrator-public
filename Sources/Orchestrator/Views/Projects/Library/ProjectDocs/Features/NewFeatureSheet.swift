import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// New feature: a name, which gives the folder; the folder is made from the feature template.
struct NewFeatureSheet: View {
    @ObservedObject var model: FeaturesModel
    @State private var name = ""
    @State private var isWorking = false
    @FocusState private var focused: Bool

    private var id: String { FeaturesLoader.featureID(fromName: name) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("New feature").scaledFont(.system(size: 15, weight: .semibold))
            TextField("Name, for example Private mode", text: $name)
                .textFieldStyle(.roundedBorder)
                .scaledFont(.system(size: 13))
                .focused($focused)
                .onSubmit(create)
            Text(id.isEmpty ? "The name gives the folder: features/<name-in-kebab-case>/."
                            : "Makes features/\(id)/ from the template: feature.md, design/, how-it-works.html, decisions.md, security.md, resolved-issues.md.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.createError {
                Text(error)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.isCreating = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(id.isEmpty || isWorking)
            }
        }
        .padding(AppShellTokens.paddingXXL)
        .frame(width: 420)
        .onAppear { focused = true }
    }

    private func create() {
        guard !id.isEmpty, !isWorking else { return }
        isWorking = true
        Task {
            await model.createFeature(name: name)
            isWorking = false
        }
    }
}
