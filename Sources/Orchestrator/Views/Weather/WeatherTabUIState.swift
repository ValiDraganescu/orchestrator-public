import Foundation
import OrchestratorWeather

/// The Weather tab's navigation inside one window: the search, the place
/// being previewed, whether the map replaces the page, the day details
/// sheet. On `AppState`, so leaving the tab and coming back lands where
/// it was. Which place is picked lives on the store (`selectedID`).
@MainActor
final class WeatherTabUIState: ObservableObject {
    @Published var query = ""
    @Published var results: [WeatherPlace] = []
    @Published var searching = false
    @Published var searchError: String?
    /// A search result shown as a page with Cancel / Add, before it's saved.
    @Published var preview: WeatherPreview?
    /// The map in the pane instead of the page (it follows the picked place).
    @Published var showingMap = false
    /// The day details sheet, hoisted to the tab's root.
    @Published var detail: WeatherDetailRequest?
    @Published var refreshing = false

    /// Picking a saved place ends a search and its preview.
    func pick(_ id: String, in store: WeatherStore) {
        store.selectedID = id
        preview = nil
        query = ""
    }

    /// A forced refresh of every place (⌘R, the toolbar's button).
    func refresh(_ store: WeatherStore) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await store.refreshAll(force: true)
    }
}

/// A searched place and its forecast once loaded.
struct WeatherPreview {
    var place: WeatherPlace
    var forecast: WeatherForecast?
    var failure: String?
}
