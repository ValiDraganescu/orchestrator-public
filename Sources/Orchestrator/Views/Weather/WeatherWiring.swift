import OrchestratorWeather

/// The app's one `WeatherStore`, made the first time the Weather tab shows
/// (its sidebar and pane sit in `WhileShown`). Not an environment object
/// at the App: the tab's views observe it, so a refresh never re-lays out
/// the rest of the window.
@MainActor
enum WeatherWiring {
    static let store = WeatherStore()
}
