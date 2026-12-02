import CoreLocation
import OrchestratorUI
import OrchestratorWeather
import SwiftUI

/// The Weather tab's detail pane, the tab's root: the picked place's page,
/// the map in its place, or a searched city's preview with Cancel / Add.
/// Refreshes stale forecasts each time it shows (it sits in `WhileShown`),
/// and holds the day details sheet (hoisted here, CLAUDE.md "Sheet hoisting").
struct WeatherDetail: View {
    @ObservedObject var store: WeatherStore
    @ObservedObject var ui: WeatherTabUIState

    var body: some View {
        content
            .environment(\.openWeatherDetail) { ui.detail = $0 }
            .environment(\.openWeatherMap) { ui.showingMap = true }
            .environment(\.weatherMapPins, pins)
            // Rain, snow, clouds and the flash in Core Animation (D14, Scene/CLAUDE.md).
            .environment(\.weatherSceneMotion, .mac)
            .sheet(item: $ui.detail) { request in
                if let shown, let forecast = forecast(of: shown) {
                    WeatherDayDetailView(forecast: forecast, normals: store.normals[shown.id], units: store.units,
                                         day: request.day, metric: request.metric)
                        .frame(minWidth: 620, idealWidth: 680, minHeight: 640, idealHeight: 720)
                }
            }
            // D9: no background refresh; a forecast older than 10 minutes
            // is fetched when the tab shows. The first show asks for location.
            .task { await store.refreshAll() }
    }

    /// The place whose page (or map) is on screen.
    private var shown: WeatherPlace? {
        if let preview = ui.preview { return preview.place }
        return store.pages.first { $0.id == store.selectedID }
    }

    private func forecast(of place: WeatherPlace) -> WeatherForecast? {
        if let preview = ui.preview, preview.place.id == place.id { return preview.forecast }
        return store.forecasts[place.id]
    }

    @ViewBuilder
    private var content: some View {
        if let preview = ui.preview {
            previewPage(preview)
        } else if let place = shown {
            if ui.showingMap {
                WeatherMapScreen(place: place, timeZone: store.forecasts[place.id]?.timeZone ?? .current,
                                 units: store.units, pins: pins, onBack: { ui.showingMap = false })
                    // A new place re-centres the map on it.
                    .id(place.id)
            } else {
                WeatherMacPage(place: place, forecast: store.forecasts[place.id], failure: store.failures[place.id],
                               units: store.units, alerts: store.alerts[place.id] ?? [], normals: store.normals[place.id],
                               retry: { await store.refresh(place, force: true) })
                    .id(place.id)
            }
        } else {
            ContentUnavailableView {
                Label("No Places", systemImage: "cloud.sun")
            } description: {
                Text(store.locationDenied
                     ? "Search for a city in the sidebar to add it. My Location is off."
                     : "Search for a city in the sidebar to add it.")
            }
            .scaledFont(.body)
        }
    }

    private func previewPage(_ preview: WeatherPreview) -> some View {
        WeatherMacPage(place: preview.place, forecast: preview.forecast, failure: preview.failure,
                       units: store.units, alerts: [], normals: nil, topInset: 64,
                       retry: { await loadPreview(preview.place) })
            .overlay(alignment: .top) { previewBar(preview) }
            .id("preview-\(preview.place.id)")
            .task(id: preview.place.id) {
                if preview.forecast == nil { await loadPreview(preview.place) }
            }
    }

    private func previewBar(_ preview: WeatherPreview) -> some View {
        HStack(spacing: 12) {
            (Text(preview.place.name).bold()
                + Text(preview.place.detail.map { " · \($0)" } ?? "").foregroundStyle(.white.opacity(0.75))
                + Text(" · preview").foregroundStyle(.white.opacity(0.75)))
                .lineLimit(1)
            Button("Cancel") { ui.preview = nil }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            if !store.contains(preview.place) {
                Button("Add") {
                    store.add(preview.place, forecast: preview.forecast)
                    ui.preview = nil
                    ui.query = ""
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .scaledFont(.system(size: 13))
        .foregroundStyle(.white)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .weatherPanel(cornerRadius: 22)
        .padding(.horizontal, 22)
        .padding(.top, 14)
    }

    private func loadPreview(_ place: WeatherPlace) async {
        guard store.fetches else { return }
        do {
            let forecast = try await WeatherClient.forecast(latitude: place.latitude, longitude: place.longitude)
            if ui.preview?.place.id == place.id { ui.preview?.forecast = forecast; ui.preview?.failure = nil }
        } catch {
            if ui.preview?.place.id == place.id { ui.preview?.failure = error.localizedDescription }
        }
    }

    /// Every page as a temperature bubble on the map.
    private var pins: [WeatherMapPin] {
        store.pages.map { place in
            WeatherMapPin(id: place.id, name: place.name,
                          coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                          temperature: store.forecasts[place.id].map { store.units.temperature($0.current.temperature) },
                          isCurrentLocation: place.isCurrentLocation)
        }
    }
}
