import OrchestratorUI
import OrchestratorWeather
import SwiftUI

/// The Weather tab's sidebar: My Location first, then the saved places
/// (drag to reorder, right-click to delete), the search that previews a
/// city before it's added, and °C / °F in the ⋯ menu.
struct WeatherSidebar: View {
    @ObservedObject var store: WeatherStore
    @ObservedObject var ui: WeatherTabUIState

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: AppShellTokens.titleBarInsetHeight)
            header
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.bottom, AppShellTokens.paddingM)
            HStack(spacing: AppShellTokens.paddingS) {
                SearchBar(placeholder: "Search for a city", text: $ui.query)
                unitsMenu
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.bottom, AppShellTokens.paddingM)
            if ui.query.trimmingCharacters(in: .whitespaces).isEmpty {
                if store.locationDenied {
                    LocationDeniedNote()
                        .padding(.horizontal, AppShellTokens.paddingL + 4)
                        .padding(.bottom, AppShellTokens.paddingS)
                }
                places
            } else {
                WeatherSearchResults(ui: ui)
            }
        }
        .task(id: ui.query) { await search() }
    }

    private var header: some View {
        HStack {
            Text("Places")
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Spacer()
            Image(systemName: "info.circle")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .help("Drag a place to reorder. Right-click a place to delete it. My Location always stays first.")
        }
    }

    private var unitsMenu: some View {
        Menu {
            Picker("Units", selection: $store.fahrenheit) {
                Text("Celsius").tag(false)
                Text("Fahrenheit").tag(true)
            }
            .pickerStyle(.inline)
            Divider()
            Text("Wind, rain, visibility and pressure follow each place's region.")
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Units")
    }

    private var selection: Binding<String?> {
        Binding(get: { ui.preview == nil ? store.selectedID : nil },
                set: { id in if let id { ui.pick(id, in: store) } })
    }

    private var places: some View {
        // The local times and conditions follow the clock, once a minute.
        TimelineView(.everyMinute) { timeline in
            List(selection: selection) {
                if let current = store.currentPlace {
                    row(current, now: timeline.date)
                }
                ForEach(store.places) { place in
                    row(place, now: timeline.date)
                        .contextMenu {
                            Button("Delete \u{201C}\(place.name)\u{201D}", role: .destructive) { delete(place) }
                        }
                }
                .onMove { store.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)
            .overlay {
                if store.pages.isEmpty {
                    Text("No places yet.\nSearch for a city to add it.")
                        .scaledFont(.callout)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
    }

    private func row(_ place: WeatherPlace, now: Date) -> some View {
        WeatherPlaceRow(place: place, forecast: store.forecasts[place.id], units: store.units,
                        warning: store.alerts[place.id]?.filter { $0.isActive(at: now) }.map(\.level).max(),
                        now: now)
            .tag(place.id)
    }

    private func delete(_ place: WeatherPlace) {
        guard let index = store.places.firstIndex(where: { $0.id == place.id }) else { return }
        store.remove(atOffsets: IndexSet(integer: index))
    }

    /// Debounced city search (Open-Meteo's geocoding), as on the iPhone.
    private func search() async {
        let text = ui.query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else {
            ui.results = []
            ui.searchError = nil
            return
        }
        guard store.fetches else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        ui.searching = true
        defer { ui.searching = false }
        do {
            let found = try await WeatherClient.search(text)
            guard !Task.isCancelled else { return }
            ui.results = found
            ui.searchError = nil
        } catch {
            guard !Task.isCancelled else { return }
            ui.searchError = error.localizedDescription
        }
    }
}

/// One place: name (or My Location) and its warning mark, the local time
/// (or the city for My Location), the condition; the temperature and
/// today's Min / Max on the right. Every line is one line high.
struct WeatherPlaceRow: View {
    let place: WeatherPlace
    let forecast: WeatherForecast?
    let units: WeatherUnits
    let warning: WeatherAlert.Level?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if place.isCurrentLocation {
                    Image(systemName: "location.fill").scaledFont(.system(size: 9, weight: .bold))
                }
                Text(place.isCurrentLocation ? "My Location" : place.name)
                    .scaledFont(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let warning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(warning.color)
                        .help("\(warning.name) severe-weather warning")
                }
                Text(forecast.map { units.temperature($0.current.temperature) } ?? "--")
                    .scaledFont(.system(size: 22, weight: .light))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(subtitle)
                .scaledFont(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(forecast?.condition.name ?? "")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let today = forecast?.today(at: now) {
                    Text("Min \(units.temperature(today.low)) Max \(units.temperature(today.high))")
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .scaledFont(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if place.isCurrentLocation { return place.name }
        guard let forecast else { return place.detail ?? "" }
        return WeatherFormat.time(now, in: forecast.timeZone)
    }
}

/// Shown instead of the My Location row when access is refused.
private struct LocationDeniedNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("My Location is off", systemImage: "location.slash")
                .scaledFont(.system(size: 12, weight: .semibold))
            Text("Orchestrator can't see where this Mac is, so its page is left out. Saved places still work.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Allow Orchestrator in System Settings › Privacy & Security › Location Services.")
    }
}

/// The search's results; clicking one previews its page.
private struct WeatherSearchResults: View {
    @ObservedObject var ui: WeatherTabUIState

    var body: some View {
        List {
            Section("Results") {
                if ui.searching && ui.results.isEmpty {
                    HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                } else if let error = ui.searchError {
                    Text(error).scaledFont(.callout).foregroundStyle(.secondary)
                } else if ui.results.isEmpty {
                    Text("No results").scaledFont(.callout).foregroundStyle(.secondary)
                }
                ForEach(ui.results) { place in
                    Button {
                        ui.preview = WeatherPreview(place: place)
                        ui.showingMap = false
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(place.name).scaledFont(.system(size: 13)).lineLimit(1)
                            if let detail = place.detail {
                                Text(detail).scaledFont(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(ui.preview?.place.id == place.id ? Color.accentColor.opacity(0.15) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.sidebar)
    }
}
