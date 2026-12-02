import AppIntents
import UniformTypeIdentifiers

/// "Weather Wallpaper" in Shortcuts: returns the Lock Screen wallpaper
/// image, to pass to the built-in Set Wallpaper action from a personal
/// automation. A `LiveActivityIntent`, so running it may also start the
/// red-warning Live Activity while the app is in the background.
struct WeatherWallpaperIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Weather Wallpaper"
    static let description = IntentDescription(
        "The weather now as a Lock Screen wallpaper: the painted scene for the season, light and sky, with the temperature. Pass it to Set Wallpaper. Also keeps the red-warning Live Activity up to date.")

    @Parameter(title: "Place", description: "Defaults to your first page (My Location when it's on).")
    var place: WeatherPlaceEntity?

    @Parameter(title: "Screen", default: .lockScreen)
    var screen: WeatherWallpaperScreen

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$screen) weather wallpaper for \(\.$place)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let image = try await WeatherWallpaperRenderer.make(placeID: place?.id, pictureOnly: screen == .homeScreen)
        guard let data = image.jpegData(compressionQuality: 0.92) else {
            throw WeatherWallpaperRenderer.WallpaperError.render
        }
        return .result(value: IntentFile(data: data, filename: "weather-wallpaper.jpg", type: .jpeg))
    }
}

/// Lock Screen: the scene with the weather written on it and the stage for
/// notifications. Home Screen: the scene only, behind the icons.
enum WeatherWallpaperScreen: String, AppEnum {
    case lockScreen, homeScreen

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Screen"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .lockScreen: "Lock Screen",
        .homeScreen: "Home Screen",
    ]
}

struct WeatherShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WeatherWallpaperIntent(),
                    phrases: ["Make a \(.applicationName) weather wallpaper"],
                    shortTitle: "Weather Wallpaper",
                    systemImageName: "photo.on.rectangle")
    }
}
