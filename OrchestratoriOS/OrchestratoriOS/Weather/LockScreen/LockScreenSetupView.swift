import ActivityKit
import SwiftUI

/// The city list's ⋯ → Lock Screen: a preview of today's weather
/// wallpaper, how to have Shortcuts set it by itself, and a preview of
/// the red-warning Live Activity for each kind of hazard.
struct LockScreenSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var demo: SevereHazard = .wind

    var body: some View {
        NavigationStack {
            List {
                Section {
                    preview
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    if let image {
                        ShareLink(item: Image(uiImage: image),
                                  preview: SharePreview("Weather Wallpaper", image: Image(uiImage: image))) {
                            Label("Save or Share This Wallpaper", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section {
                    if let shortcut = Bundle.main.url(forResource: "Weather Wallpaper", withExtension: "shortcut") {
                        ShareLink(item: shortcut) {
                            Label("1. Add the Shortcut", systemImage: "plus.square.on.square")
                        }
                    }
                    step(nil, "Pick **Shortcuts** in the share sheet, then **Add Shortcut**. It makes the wallpaper and sets it on the Lock Screen only, without asking.")
                    Button("2. Try It Now", systemImage: "play.fill") {
                        openURL(URL(string: "shortcuts://run-shortcut?name=Weather%20Wallpaper")!)
                    }
                    Button("3. Add Automations", systemImage: "clock.arrow.2.circlepath") {
                        openURL(URL(string: "shortcuts://")!)
                    }
                    step(nil, "iOS lets no app create automations, so these are yours to add (Automation → + → **Run Immediately** → Weather Wallpaper):\n• **App → Is Closed**: pick Orchestrator and the apps you use most, so it refreshes all day\n• **Time of Day → Sunrise**, and **Sunset**: the light changes\nKeep a photo wallpaper on the Lock Screen: the shortcut swaps its photo.")
                } header: {
                    Text("Change it by itself")
                } footer: {
                    Text("The bottom of the wallpaper fades into a deep colour where notifications sit. During a red warning it turns red and the warning's Live Activity sits in it in the same colour.")
                }

                Section {
                    Picker("Hazard", selection: $demo) {
                        ForEach(SevereHazard.allCases.filter { $0 != .other }, id: \.self) { hazard in
                            Label(hazard.rawValue.capitalized, systemImage: hazard.symbol).tag(hazard)
                        }
                    }
                    Button("Preview on the Lock Screen", systemImage: "exclamationmark.triangle.fill") {
                        Task { await SevereWeatherLiveActivity.startDemo(demo) }
                    }
                    .disabled(!ActivityAuthorizationInfo().areActivitiesEnabled)
                } header: {
                    Text("Red warnings")
                } footer: {
                    Text("A red (extreme) warning for any of your places opens a Live Activity on the Lock Screen: the hazard, its peak (gusts, rain, temperature, visibility), the hours ahead, what to do and when it ends. It starts when you open the app or tap the warning's notification (\"Show on Lock Screen\"), or when the wallpaper shortcut runs. The preview ends after two minutes; lock the phone to see it.")
                }
            }
            .navigationTitle("Lock Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                do { image = try await WeatherWallpaperRenderer.make(placeID: nil) }
                catch { failure = String(localized: (error as? WeatherWallpaperRenderer.WallpaperError)?.localizedStringResource ?? "Couldn't draw the wallpaper.") }
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: 420)
                .overlay(alignment: .top) { LockClock().scaleEffect(420 / 956, anchor: .top) }
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.2)) }
        } else if let failure {
            Text(failure).foregroundStyle(.secondary).frame(height: 120)
        } else {
            ProgressView().frame(height: 420)
        }
    }

    private func step(_ number: Int?, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let number { Text("\(number)").font(.subheadline.weight(.bold)).foregroundStyle(.secondary) }
            Text(text).font(.subheadline).foregroundStyle(number == nil ? .secondary : .primary)
        }
    }
}

/// Stand-in for the system clock, to judge the wallpaper's layout.
struct LockClock: View {
    var body: some View {
        VStack(spacing: -6) {
            Text(Date.now, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .font(.system(size: 22, weight: .semibold))
            Text(Date.now, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                .font(.system(size: 104, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.top, 108)
        .frame(width: 440)
    }
}

#if DEBUG
/// `-WeatherLockPreview wind` (Simulator): the wallpaper full screen with a
/// stand-in clock and that hazard's Live Activity where iOS puts it
/// (`none` for no warning), to check how they blend.
struct LockScreenPreview: View {
    let hazard: SevereHazard?
    @State private var image: UIImage?
    @State private var state: SevereWeatherAttributes.ContentState?
    @State private var attributes: SevereWeatherAttributes?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                LockClock().frame(width: geo.size.width)
                if let state, let attributes {
                    SevereWeatherActivityView(attributes: attributes, state: state)
                        .background(state.stageColor.opacity(0.8),
                                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .padding(.horizontal, 14)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 128)
                }
            }
        }
        .ignoresSafeArea()
        .task {
            guard let snapshot = WeatherSnapshot.load(), let place = snapshot.places.first,
                  let forecast = snapshot.forecasts[place.id] else { return }
            let units = WeatherUnits(fahrenheit: snapshot.fahrenheit)
            image = WeatherWallpaperRenderer.render(place: place, forecast: forecast, units: units, severe: hazard != nil)
            guard let hazard else { return }
            let now = Date()
            let alert = WeatherAlert(id: "preview", event: hazard.rawValue.capitalized, level: .red,
                                     headline: "Sample red warning.", onset: now.addingTimeInterval(-3600),
                                     expires: now.addingTimeInterval(5 * 3600), sender: nil)
            var s = SevereWeatherAttributes.ContentState.make(alert: alert, place: place, forecast: forecast, units: units)
            if s.series.allSatisfy({ $0 == 0 }) { s.series = [2, 4, 7, 11, 14, 12, 9, 6, 4, 2] }
            state = s
            attributes = SevereWeatherAttributes(placeName: place.name, placeID: place.id, alertID: alert.id)
        }
    }
}
#endif
