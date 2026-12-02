import CoreLocation
import SwiftUI

/// The Weather tab: swipe between My Location and the saved cities; the
/// list button (top right) opens the city list with search.
struct WeatherRootView: View {
    @StateObject private var store = WeatherStore.phone()
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    // `-WeatherShowList YES` (Simulator): open on the city list.
    @State private var showingList = UserDefaults.standard.bool(forKey: "WeatherShowList")
    #else
    @State private var showingList = false
    #endif

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.pages.isEmpty {
                empty
            } else {
                TabView(selection: $store.selectedID) {
                    ForEach(store.pages) { place in
                        WeatherPageView(place: place,
                                        forecast: store.forecasts[place.id],
                                        failure: store.failures[place.id],
                                        units: store.units,
                                        onShowList: { showingList = true },
                                        refresh: { await store.refresh(place, force: true) },
                                        alerts: store.alerts[place.id] ?? [],
                                        normals: store.normals[place.id])
                            .tag(Optional(place.id))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                if store.pages.count > 1 {
                    PageDots(pages: store.pages, selection: $store.selectedID)
                        .padding(.bottom, 8)
                }
            }
        }
        .background(Color.black)
        .environment(\.weatherMapPins, mapPins)
        .environment(\.weatherSceneMotion, .phone)
        .fullScreenCover(isPresented: $showingList) {
            WeatherLocationListView(store: store) { id in
                store.selectedID = id
                showingList = false
            }
            .environment(\.weatherSceneMotion, .phone)
        }
        .task {
            if let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen {
                WeatherWallpaperRenderer.rememberScreen(screen)
            }
            await store.refreshAll()
            #if DEBUG
            // `-WeatherLiveDemo wind` (Simulator): start that hazard's sample Live Activity.
            if let demo = UserDefaults.standard.string(forKey: "WeatherLiveDemo"),
               let hazard = SevereHazard(rawValue: demo) {
                await SevereWeatherLiveActivity.startDemo(hazard)
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refreshAll() } }
        }
    }

    private var mapPins: [WeatherMapPin] {
        store.pages.map { place in
            WeatherMapPin(id: place.id, name: place.name,
                          coordinate: .init(latitude: place.latitude, longitude: place.longitude),
                          temperature: store.forecasts[place.id].map { store.units.temperature($0.current.temperature) },
                          isCurrentLocation: place.isCurrentLocation)
        }
    }

    private var empty: some View {
        ZStack {
            WeatherSceneView(context: SceneContext(
                season: SceneContext.season(at: .now, latitude: 45, in: .current),
                phase: .day, kind: .partlyCloudy, snowyGround: false))
            VStack(spacing: 16) {
                Image(systemName: store.locationDenied ? "location.slash" : "location")
                    .font(.largeTitle)
                Text(store.locationDenied
                     ? "Location is off for Orchestrator. Add a city to see its weather, or allow location in Settings."
                     : "Finding your location…")
                    .multilineTextAlignment(.center)
                Button("Add a City") { showingList = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.white.opacity(0.25))
            }
            .foregroundStyle(.white)
            .padding(32)
            .weatherPanel()
            .padding(24)
        }
    }
}

/// Dots for the pages, an arrow for My Location; tap one to go there.
private struct PageDots: View {
    let pages: [WeatherPlace]
    @Binding var selection: String?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(pages) { place in
                Group {
                    if place.isCurrentLocation {
                        Image(systemName: "location.fill").font(.system(size: 8, weight: .bold))
                    } else {
                        Circle().frame(width: 7, height: 7)
                    }
                }
                .foregroundStyle(.white.opacity(selection == place.id ? 1 : 0.4))
                .onTapGesture { withAnimation { selection = place.id } }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .weatherPanel(cornerRadius: 14)
    }
}

extension WeatherStore {
    /// The store with the iPhone's part of every warnings fetch: mark them
    /// seen for the notifier, and start, update or end the red-warning
    /// Live Activity (starting only while the app isn't in the background).
    static func phone() -> WeatherStore {
        let store = WeatherStore()
        store.onAlertsFetched = { fetched, all in
            WeatherNotifier.markSeen(fetched)
            await SevereWeatherLiveActivity.sync(alerts: all,
                                                 mayStart: UIApplication.shared.applicationState != .background)
        }
        return store
    }
}
