import SwiftUI

/// Every place as a card over its own scene; search adds a city (a
/// preview first, then Add), swipe deletes, Edit reorders, the menu
/// switches °C / °F.
struct WeatherLocationListView: View {
    @ObservedObject var store: WeatherStore
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var preview: WeatherPlace?
    @State private var editMode: EditMode = .inactive
    #if DEBUG
    // `-WeatherShowLockSetup YES` (with `-WeatherShowList YES`): open on ⋯ → Lock Screen….
    @State private var showingLockScreen = UserDefaults.standard.bool(forKey: "WeatherShowLockSetup")
    #else
    @State private var showingLockScreen = false
    #endif
    @AppStorage(WeatherNotifier.Keys.rain) private var notifyRain = false
    @AppStorage(WeatherNotifier.Keys.alerts) private var notifyAlerts = false

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let current = store.currentPlace {
                        row(current)
                    }
                    ForEach(store.places) { place in row(place) }
                        .onDelete { store.remove(atOffsets: $0) }
                        .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                } else {
                    searchResults
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Weather")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search for a city")
            .task(id: query) { await search() }
            #if DEBUG
            // `-WeatherPreview name,lat,lon` (Simulator): open on a search preview.
            .onAppear {
                guard let parts = UserDefaults.standard.string(forKey: "WeatherPreview")?.split(separator: ","),
                      parts.count == 3, let lat = Double(parts[1]), let lon = Double(parts[2]) else { return }
                preview = WeatherPlace(id: "debug-preview", name: String(parts[0]), detail: nil,
                                       latitude: lat, longitude: lon)
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(editMode.isEditing ? "Done" : "Edit List", systemImage: "pencil") {
                            withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        }
                        Picker("Units", selection: $store.fahrenheit) {
                            Text("Celsius").tag(false)
                            Text("Fahrenheit").tag(true)
                        }
                        Button("Lock Screen…", systemImage: "lock.iphone") { showingLockScreen = true }
                        Section("Notifications") {
                            Toggle("Rain Starting Soon", systemImage: "cloud.rain", isOn: notifying($notifyRain))
                            Toggle("Severe Weather", systemImage: "exclamationmark.triangle", isOn: notifying($notifyAlerts))
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
                if editMode.isEditing {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { withAnimation { editMode = .inactive } }
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .sheet(isPresented: $showingLockScreen) { LockScreenSetupView() }
            .sheet(item: $preview) { place in
                WeatherSearchPreview(place: place, store: store) {
                    preview = nil
                    query = ""
                    onSelect(place.id)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// Switching a notification on asks for permission first; a refusal
    /// leaves it off.
    private func notifying(_ setting: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { setting.wrappedValue }, set: { on in
            guard on else { setting.wrappedValue = false; return }
            Task {
                setting.wrappedValue = await WeatherNotifier.requestPermission()
                WeatherNotifier.schedule()
            }
        })
    }

    private func row(_ place: WeatherPlace) -> some View {
        Button { onSelect(place.id) } label: {
            LocationCard(place: place, forecast: store.forecasts[place.id], units: store.units)
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .deleteDisabled(place.isCurrentLocation)
        .moveDisabled(place.isCurrentLocation)
    }

    @ViewBuilder
    private var searchResults: some View {
        if searching && results.isEmpty {
            HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
        } else if let searchError {
            Text(searchError).foregroundStyle(.secondary).listRowBackground(Color.clear)
        } else if results.isEmpty {
            Text("No results").foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
        ForEach(results) { place in
            Button { preview = place } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).font(.body)
                    if let detail = place.detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { results = []; searchError = nil; return }
        try? await Task.sleep(for: .milliseconds(250))   // debounce typing
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await WeatherClient.search(text)
            guard !Task.isCancelled else { return }
            results = found
            searchError = nil
        } catch {
            guard !Task.isCancelled else { return }
            searchError = error.localizedDescription
        }
    }
}

/// A list row: the place's scene as the card, name and time (or "My
/// Location" and the city), condition, temperature and today's range.
private struct LocationCard: View {
    let place: WeatherPlace
    let forecast: WeatherForecast?
    let units: WeatherUnits

    var body: some View {
        let now = Date()
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(place.isCurrentLocation ? "My Location" : place.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                Text(subtitle(now))
                    .font(.footnote.weight(.medium))
                Spacer(minLength: 8)
                Text(forecast?.condition.name ?? "")
                    .font(.footnote.weight(.medium))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(forecast.map { units.temperature($0.current.temperature) } ?? "--")
                    .font(.system(size: 48, weight: .light))
                Spacer(minLength: 0)
                if let today = forecast?.today(at: now) {
                    Text("Min \(units.temperature(today.low))  Max \(units.temperature(today.high))")
                        .font(.footnote.weight(.medium))
                }
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(height: 120)
        .background {
            sceneThumbnail(now)
                .overlay(Color.black.opacity(0.12))
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func subtitle(_ now: Date) -> String {
        if place.isCurrentLocation { return place.name }
        guard let forecast else { return place.detail ?? "" }
        return WeatherFormat.time(now, in: forecast.timeZone)
    }

    private func sceneThumbnail(_ now: Date) -> some View {
        let context = forecast.map { SceneContext(forecast: $0, latitude: place.latitude, now: now) }
            ?? SceneContext(season: SceneContext.season(at: now, latitude: place.latitude, in: .current),
                            phase: .day, kind: .partlyCloudy, snowyGround: false)
        // The village sits at mid-height in the painting; show that band.
        return GeometryReader { geo in
            WeatherSceneView(context: context, animated: false, fullScreen: false)
                .frame(width: geo.size.width, height: geo.size.width * 2.1)
                .offset(y: -geo.size.width * 0.86)
        }
    }
}

/// A searched city's page in a sheet, with Cancel and Add, before it's saved.
private struct WeatherSearchPreview: View {
    let place: WeatherPlace
    @ObservedObject var store: WeatherStore
    let onAdded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var forecast: WeatherForecast?
    @State private var failure: String?

    var body: some View {
        WeatherPageView(place: place, forecast: forecast, failure: failure, units: store.units,
                        refresh: { await load() }, header: AnyView(buttons))
            .background(Color.black)
            .task { await load() }
    }

    private var buttons: some View {
        HStack {
            Button("Cancel") { dismiss() }
            Spacer()
            if !store.contains(place) {
                Button("Add") {
                    store.add(place, forecast: forecast)
                    onAdded()
                }
                .fontWeight(.semibold)
            }
        }
        .font(.body)
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 1)
    }

    private func load() async {
        do {
            forecast = try await WeatherClient.forecast(latitude: place.latitude, longitude: place.longitude)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
