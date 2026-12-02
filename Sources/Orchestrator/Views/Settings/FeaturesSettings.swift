import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Settings ▸ Features: which parts of the app are on (`FeatureSettings`),
/// and the way back into the welcome tour.
struct FeaturesSettings: View {
    @ObservedObject private var features = FeatureSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(WelcomeDeck.features) { feature in
                    Toggle(isOn: Binding(get: { features.isOn(feature) }, set: { features.set(feature, on: $0) })) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(feature.title)
                                Text(feature.summary).scaledFont(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: feature.icon)
                        }
                    }
                    .disabled(feature.isRequired)
                }
            } footer: {
                Text("A feature that is off leaves the dock and stops its shortcuts and background work. What it stored stays on disk.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Show the Welcome Tour…") { WelcomeTour.shared.show() }
            }
        }
        .formStyle(.grouped)
    }
}
