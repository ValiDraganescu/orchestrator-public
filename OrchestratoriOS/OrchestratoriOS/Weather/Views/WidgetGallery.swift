#if DEBUG
import SwiftUI
import WidgetKit

/// `-WeatherWidgetGallery YES` (Simulator): every widget size drawn in the
/// app, to check layouts without adding them to a Home Screen.
struct WidgetGallery: View {
    var body: some View {
        let snapshot = WeatherSnapshot.load()
        let place = snapshot?.places.first
        let entry = WeatherEntry(date: .now, place: place, forecast: place.flatMap { snapshot?.forecasts[$0.id] },
                                 units: WeatherUnits(fahrenheit: snapshot?.fahrenheit ?? false))
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    tile(entry, .systemSmall, CGSize(width: 170, height: 170))
                    VStack(spacing: 10) {
                        tile(entry, .accessoryCircular, CGSize(width: 76, height: 76))
                        tile(entry, .accessoryInline, CGSize(width: 170, height: 26))
                    }
                }
                tile(entry, .accessoryRectangular, CGSize(width: 172, height: 76))
                tile(entry, .systemMedium, CGSize(width: 364, height: 170))
                tile(entry, .systemLarge, CGSize(width: 364, height: 382))
            }
            .padding(.top, 60)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [.indigo, .teal], startPoint: .top, endPoint: .bottom))
    }

    private func tile(_ entry: WeatherEntry, _ family: WidgetFamily, _ size: CGSize) -> some View {
        let view = WeatherWidgetView(entry: entry, galleryFamily: family)
        let accessory = family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline
        return view
            .padding(accessory ? 4 : 16)
            .frame(width: size.width, height: size.height)
            .background { view.galleryBackground }
            .clipShape(RoundedRectangle(cornerRadius: accessory ? 14 : 22, style: .continuous))
            .foregroundStyle(.white)
    }
}
#endif
