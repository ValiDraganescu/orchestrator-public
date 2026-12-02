import CoreLocation
import Foundation
import MapKit

/// Severe-weather warnings for a spot. Free, no key:
/// - Europe: MeteoAlarm (the national weather services' shared feed), one
///   JSON feed per country. Warnings name their areas by NUTS3 code (e.g.
///   Romania) or by MeteoAlarm's own EMMA ids; a point's NUTS3 region
///   comes from Eurostat's GISCO service, and EMMA-coded areas are matched
///   by region name instead.
/// - United States: the National Weather Service answers for a point.
/// Everywhere else: none.
public enum WeatherAlertsClient {
    /// nil when the feed couldn't be fetched or read (offline, a 5xx): the
    /// caller keeps the warnings it had. An empty list is "no warnings"
    /// (QA 2026-11-17: offline, a red warning vanished from the page, and
    /// on the iPhone its Live Activity ended).
    public static func alerts(latitude: Double, longitude: Double) async -> [WeatherAlert]? {
        guard let region = await PlaceRegion.lookup(latitude: latitude, longitude: longitude) else { return [] }
        if region.countryCode == "US" || region.countryCode == "PR" {
            return await nwsAlerts(latitude: latitude, longitude: longitude)
        }
        guard let feed = meteoAlarmFeeds[region.countryCode] else { return [] }
        return await meteoAlarmAlerts(feed: feed, region: region)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": "OrchestratorWeather/1.0 (personal iOS app)",
                                        "Accept": "application/geo+json, application/json"]
        return URLSession(configuration: config)
    }()

    // MARK: - MeteoAlarm

    /// ISO country code → MeteoAlarm feed name.
    private static let meteoAlarmFeeds: [String: String] = [
        "AT": "austria", "BE": "belgium", "BA": "bosnia-herzegovina", "BG": "bulgaria", "HR": "croatia",
        "CY": "cyprus", "CZ": "czechia", "DK": "denmark", "EE": "estonia", "FI": "finland", "FR": "france",
        "DE": "germany", "GR": "greece", "HU": "hungary", "IS": "iceland", "IE": "ireland", "IL": "israel",
        "IT": "italy", "LV": "latvia", "LT": "lithuania", "LU": "luxembourg", "MT": "malta", "MD": "moldova",
        "ME": "montenegro", "NL": "netherlands", "MK": "republic-of-north-macedonia", "NO": "norway",
        "PL": "poland", "PT": "portugal", "RO": "romania", "RS": "serbia", "SK": "slovakia", "SI": "slovenia",
        "ES": "spain", "SE": "sweden", "CH": "switzerland", "GB": "united-kingdom", "UA": "ukraine",
    ]

    private struct MeteoAlarmFeed: Decodable {
        public let warnings: [Warning]

        public struct Warning: Decodable {
            public let uuid: String?
            public let alert: Alert
        }

        public struct Alert: Decodable {
            public let identifier: String
            public let msgType: String?
            public let info: [Info]
        }

        public struct Info: Decodable {
            public let language: String?
            public let event: String?
            public let headline: String?
            public let description: String?
            public let instruction: String?
            public let onset: String?
            public let effective: String?
            public let expires: String?
            public let senderName: String?
            public let web: String?
            public let parameter: [Pair]?
            public let area: [Area]?
        }

        public struct Area: Decodable {
            public let areaDesc: String
            public let geocode: [Pair]?
        }

        public struct Pair: Decodable {
            public let valueName: String
            public let value: String
        }
    }

    private static func meteoAlarmAlerts(feed: String, region: PlaceRegion) async -> [WeatherAlert]? {
        guard let url = URL(string: "https://feeds.meteoalarm.org/api/v1/warnings/feeds-\(feed)"),
              let (data, _) = try? await session.data(from: url),
              let decoded = try? JSONDecoder().decode(MeteoAlarmFeed.self, from: data) else { return nil }
        let now = Date()
        var alerts: [WeatherAlert] = []
        for warning in decoded.warnings where warning.alert.msgType != "Cancel" {
            // Prefer the English text; fall back to the first language.
            let infos = warning.alert.info
            guard let info = infos.first(where: { $0.language?.hasPrefix("en") == true }) ?? infos.first,
                  let parameters = info.parameter,
                  let level = parameters.first(where: { $0.valueName == "awareness_level" })
                      .flatMap({ Int($0.value.prefix { $0.isNumber }) })
                      .flatMap(WeatherAlert.Level.init(rawValue:)),
                  let areas = info.area, areas.contains(where: { area in
                      // Only NUTS-typed codes are Eurostat's; MeteoAlarm's own
                      // EMMA ids can look the same and mean another region.
                      region.matches(area.areaDesc, nutsCodes: (area.geocode ?? [])
                          .filter { $0.valueName.hasPrefix("NUTS") }.map(\.value))
                  })
            else { continue }
            let expires = info.expires.flatMap(parseDate)
            if let expires, expires <= now { continue }
            let type = parameters.first { $0.valueName == "awareness_type" }?.value
            // Some services put "N/A" in the text fields.
            func text(_ value: String?) -> String? {
                guard let value, !value.isEmpty, value != "N/A" else { return nil }
                return value
            }
            alerts.append(WeatherAlert(
                id: warning.uuid ?? warning.alert.identifier,
                event: eventName(type),
                level: level,
                headline: text(info.headline),
                description: text(info.description).flatMap { $0 == text(info.headline) ? nil : $0 },
                instruction: text(info.instruction),
                onset: (info.onset ?? info.effective).flatMap(parseDate),
                expires: expires,
                sender: info.senderName,
                web: info.web.flatMap(URL.init(string:))))
        }
        return dedupe(alerts)
    }

    /// MeteoAlarm's `awareness_type` ("10; rain") as a word.
    private static func eventName(_ type: String?) -> String {
        switch type.flatMap({ Int($0.prefix { $0.isNumber }) }) {
        case 1: "Wind"
        case 2: "Snow/Ice"
        case 3: "Thunderstorm"
        case 4: "Fog"
        case 5: "High Temperature"
        case 6: "Low Temperature"
        case 7: "Coastal Event"
        case 8: "Forest Fire"
        case 9: "Avalanche"
        case 10: "Rain"
        case 12: "Flood"
        case 13: "Rain-Flood"
        default: "Weather"
        }
    }

    /// The same event at the same level announced twice (an update keeps
    /// the old message in the feed): keep the one ending last.
    private static func dedupe(_ alerts: [WeatherAlert]) -> [WeatherAlert] {
        var best: [String: WeatherAlert] = [:]
        for alert in alerts {
            let key = "\(alert.event)|\(alert.level.rawValue)|\(alert.onset?.timeIntervalSince1970 ?? 0)"
            if let kept = best[key], (kept.expires ?? .distantFuture) >= (alert.expires ?? .distantFuture) { continue }
            best[key] = alert
        }
        // Back-to-back periods of one warning (services issue a day at a
        // time) read as one: extend the first to the last one's end.
        var merged: [WeatherAlert] = []
        for alert in best.values.sorted(by: { ($0.onset ?? .distantPast) < ($1.onset ?? .distantPast) }) {
            if let index = merged.lastIndex(where: { $0.event == alert.event && $0.level == alert.level }),
               let end = merged[index].expires, let start = alert.onset, start <= end.addingTimeInterval(10 * 60) {
                merged[index].expires = max(end, alert.expires ?? end)
                continue
            }
            merged.append(alert)
        }
        return merged.sorted { ($0.level, $1.onset ?? .distantPast) > ($1.level, $0.onset ?? .distantPast) }
    }

    // MARK: - National Weather Service

    private struct NWSResponse: Decodable {
        public let features: [Feature]
        public struct Feature: Decodable { let properties: Properties }
        public struct Properties: Decodable {
            public let id: String
            public let event: String?
            public let headline: String?
            public let description: String?
            public let instruction: String?
            public let severity: String?
            public let onset: String?
            public let effective: String?
            public let ends: String?
            public let expires: String?
            public let senderName: String?
            public let messageType: String?
        }
    }

    private static func nwsAlerts(latitude: Double, longitude: Double) async -> [WeatherAlert]? {
        let point = String(format: "%.4f,%.4f", latitude, longitude)
        guard let url = URL(string: "https://api.weather.gov/alerts/active?point=\(point)"),
              let (data, _) = try? await session.data(from: url),
              let decoded = try? JSONDecoder().decode(NWSResponse.self, from: data) else { return nil }
        return decoded.features.compactMap { feature in
            let p = feature.properties
            guard p.messageType != "Cancel" else { return nil }
            let level: WeatherAlert.Level
            switch p.severity {
            case "Extreme": level = .red
            case "Severe": level = .orange
            case "Moderate", "Minor": level = .yellow
            default: return nil
            }
            // NWS events already read "Winter Storm Warning"; keep them whole.
            let event = (p.event ?? "Weather").replacingOccurrences(of: " Warning", with: "")
            return WeatherAlert(id: p.id, event: event, level: level, headline: p.headline,
                                description: p.description, instruction: p.instruction,
                                onset: (p.onset ?? p.effective).flatMap(parseDate),
                                expires: (p.ends ?? p.expires).flatMap(parseDate),
                                sender: p.senderName, web: nil)
        }
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// Which country and region a point is in, for matching warnings: the
/// country and city from MapKit, the region and district names from
/// Open-Meteo's geocoding of that city, plus the NUTS3 code from Eurostat
/// inside the EU. Cached per rounded coordinate, since borders don't move.
public struct PlaceRegion: Codable {
    public var countryCode: String
    /// Region, county and city names, normalized (lowercased, no accents).
    public var names: [String]
    public var nuts3: String?

    public func matches(_ areaName: String, nutsCodes: [String]) -> Bool {
        if let nuts3, nutsCodes.contains(where: { $0.count >= 3 && nuts3.hasPrefix($0) }) { return true }
        // A NUTS-coded warning names its regions by code; don't guess by name.
        if !nutsCodes.isEmpty, nuts3 != nil { return false }
        let area = Self.normalize(areaName)
        guard !area.isEmpty else { return false }
        return names.contains { $0 == area || $0.contains(area) && area.count >= 4 || area.contains($0) && $0.count >= 4 }
    }

    public static func lookup(latitude: Double, longitude: Double) async -> PlaceRegion? {
        let key = String(format: "WeatherRegion:%.2f,%.2f", latitude, longitude)
        if let data = UserDefaults.standard.data(forKey: key),
           let cached = try? JSONDecoder().decode(PlaceRegion.self, from: data) { return cached }
        let location = CLLocation(latitude: latitude, longitude: longitude)
        guard let english = await mapItem(location, locale: Locale(identifier: "en_US")),
              let country = english.addressRepresentations?.region?.identifier else { return nil }
        // The names in the country's own language too: warnings use those.
        let localLocale = localLocale(country)
        let local = await mapItem(location, locale: localLocale)
        // MapKit names the city but not the region or county (CLGeocoder's
        // administrativeArea / subAdministrativeArea are gone in iOS / macOS
        // 26), and Italy's warnings name regions, Germany's and Austria's
        // districts: those come from Open-Meteo's geocoding of the city.
        var names: [String] = []
        for (item, language) in [(english, "en"), (local, localLocale.language.languageCode?.identifier ?? "en")] {
            guard let city = item?.addressRepresentations?.cityName else { continue }
            names.append(city)
            names += await adminNames(city: city, country: country, language: language, near: location)
        }
        names = names.map(normalize).filter { !$0.isEmpty }
        let region = PlaceRegion(countryCode: country, names: Array(Set(names)),
                                 nuts3: await nuts3(latitude: latitude, longitude: longitude))
        UserDefaults.standard.set(try? JSONEncoder().encode(region), forKey: key)
        return region
    }

    private static func mapItem(_ location: CLLocation, locale: Locale) async -> MKMapItem? {
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        request.preferredLocale = locale
        return try? await request.mapItems.first
    }

    /// The region, county and district names (Open-Meteo's admin1…admin4,
    /// in `language`) of the place called `city` nearest to the point, if
    /// one is within 30 km.
    private static func adminNames(city: String, country: String, language: String, near location: CLLocation) async -> [String] {
        struct Response: Decodable {
            struct Result: Decodable {
                let latitude: Double, longitude: Double
                let admin1: String?, admin2: String?, admin3: String?, admin4: String?
            }
            let results: [Result]?
        }
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "10"),
                                  URLQueryItem(name: "language", value: language),
                                  URLQueryItem(name: "countryCode", value: country), URLQueryItem(name: "format", value: "json")]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let results = (try? JSONDecoder().decode(Response.self, from: data))?.results else { return [] }
        func distance(_ r: Response.Result) -> CLLocationDistance {
            CLLocation(latitude: r.latitude, longitude: r.longitude).distance(from: location)
        }
        guard let nearest = results.min(by: { distance($0) < distance($1) }), distance(nearest) < 30_000 else { return [] }
        return [nearest.admin1, nearest.admin2, nearest.admin3, nearest.admin4].compactMap { $0 }
    }

    /// A locale in the country's main language ("it_IT" for IT).
    private static func localLocale(_ country: String) -> Locale {
        let candidates = Locale.availableIdentifiers.filter { $0.hasSuffix("_\(country)") && !$0.contains("@") }
        let pick = candidates.first { $0.lowercased().hasPrefix(country.lowercased() + "_") }
            ?? candidates.sorted { $0.count < $1.count }.first
        return Locale(identifier: pick ?? "en_US")
    }

    private static func nuts3(latitude: Double, longitude: Double) async -> String? {
        struct Response: Decodable {
            struct Feature: Decodable { let properties: Properties }
            struct Properties: Decodable { let nuts_id: String; let stat_levl_code: Int? }
            let features: [Feature]
        }
        guard let url = URL(string: "https://gisco-services.ec.europa.eu/id/nuts?x=\(longitude)&y=\(latitude)&proj=4326&geometry=no"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let ids = response.features.map(\.properties.nuts_id)
        return ids.max { $0.count < $1.count }
    }

    public static func normalize(_ name: String) -> String {
        var text = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        for prefix in ["judetul ", "municipiul ", "county of ", "province of ", "provincia di ", "provincia de ",
                       "departement ", "landkreis ", "kreis "] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        for suffix in [" county", " province", " region", " oblast"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
