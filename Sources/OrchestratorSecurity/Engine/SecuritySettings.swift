import Foundation

// Settings ▸ Security (spec §9, §10, §7, §11): source toggles and
// intervals, alert rules, field-report policy, auto-fix. Persisted as one
// JSON blob in `UserDefaults` (`SecuritySettings.defaultsKey`). Every key
// decodes with its default so a build that adds a field reads an older
// blob unchanged. Secrets (the NVD key) are NOT here: the engine takes
// them through an injected closure (`SecurityEngine.Configuration.nvdAPIKey`).

public struct SecuritySettings: Codable, Equatable, Sendable {
    public static let defaultsKey = "security.settings"

    /// One polled source: on/off and how often.
    public struct Source: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var interval: TimeInterval
        public init(enabled: Bool = true, interval: TimeInterval) {
            self.enabled = enabled
            self.interval = interval
        }
    }

    // MARK: Sources (spec §6, §8, §8b)

    /// CVE List deltaLog, every 5 min.
    public var cveList = Source(interval: 5 * 60)
    /// CISA KEV, hourly.
    public var kev = Source(interval: 3600)
    /// EPSS for the CVEs of open findings + watchlist, daily.
    public var epss = Source(interval: 24 * 3600)
    /// NVD on demand for unscored CVEs of open findings (the 12 h throttle
    /// per CVE is `NVDClient.recheckInterval`).
    public var nvdEnabled = true
    /// OSV: the full-inventory `querybatch`, daily.
    public var osv = Source(interval: 24 * 3600)
    /// No-fix findings re-query OSV this often (spec §8).
    public var noFixRequeryInterval: TimeInterval = 6 * 3600
    /// This Mac (Nix, Homebrew, local Docker images), daily.
    public var thisMac = Source(interval: 24 * 3600)
    /// Each project's main branch is fetched this often; a moved commit is
    /// rescanned and every checkout's branch delta recomputed.
    public var mainSyncInterval: TimeInterval = 15 * 60
    /// Package registries (npm, PyPI, crates.io, Go proxy, RubyGems,
    /// Packagist, git tags for SwiftPM): the newest stable release of each
    /// direct dependency of a starred project, for the Outdated view.
    public var releases = Source(interval: 12 * 3600)
    /// Which new releases of a starred project's direct dependencies post a
    /// Mac notification (one digest per project per pass).
    public var releaseAlerts: ReleaseAlertLevel = .minor

    // MARK: Alerts (spec §10)

    /// A record nobody scored counts as this severity for every rule.
    public var unscoredTreatedAs: Severity = .high
    /// Phone alarm: a KEV finding in a project.
    public var phoneAlarmOnKEV = true
    /// Mac notification: a finding in a project at or above this.
    public var notificationMinimum: Severity = .high
    /// Badge: a finding at or above this.
    public var badgeMinimum: Severity = .medium

    // MARK: Field reports (spec §7)

    /// Run by themselves for KEV / Critical / no-fix findings.
    public var fieldReportsAuto = true
    /// Refresh on record update, KEV, and daily for 7 days while open.
    public var fieldReportsRefresh = true
    public var fieldReportDailyBudgetUSD = FieldReports.defaultDailyBudgetUSD

    // MARK: Auto-fix (spec §11)

    public var autoFixKEV = true
    public var autoFixCritical = false
    public var maxAutoFixPerProject = 2
    public var maxAutoFixTotal = 4

    public init() {}

    // MARK: Codable with defaults

    private enum Keys: String, CodingKey {
        case cveList, kev, epss, nvdEnabled, osv, noFixRequeryInterval, thisMac, mainSyncInterval, releases, releaseAlerts
        case unscoredTreatedAs, phoneAlarmOnKEV, notificationMinimum, badgeMinimum
        case fieldReportsAuto, fieldReportsRefresh, fieldReportDailyBudgetUSD
        case autoFixKEV, autoFixCritical, maxAutoFixPerProject, maxAutoFixTotal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let d = SecuritySettings()
        cveList = (try? c.decodeIfPresent(Source.self, forKey: .cveList)) ?? d.cveList
        kev = (try? c.decodeIfPresent(Source.self, forKey: .kev)) ?? d.kev
        epss = (try? c.decodeIfPresent(Source.self, forKey: .epss)) ?? d.epss
        nvdEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .nvdEnabled)) ?? d.nvdEnabled
        osv = (try? c.decodeIfPresent(Source.self, forKey: .osv)) ?? d.osv
        noFixRequeryInterval = (try? c.decodeIfPresent(TimeInterval.self, forKey: .noFixRequeryInterval)) ?? d.noFixRequeryInterval
        thisMac = (try? c.decodeIfPresent(Source.self, forKey: .thisMac)) ?? d.thisMac
        mainSyncInterval = (try? c.decodeIfPresent(TimeInterval.self, forKey: .mainSyncInterval)) ?? d.mainSyncInterval
        releases = (try? c.decodeIfPresent(Source.self, forKey: .releases)) ?? d.releases
        releaseAlerts = (try? c.decodeIfPresent(ReleaseAlertLevel.self, forKey: .releaseAlerts)) ?? d.releaseAlerts
        unscoredTreatedAs = (try? c.decodeIfPresent(Severity.self, forKey: .unscoredTreatedAs)) ?? d.unscoredTreatedAs
        phoneAlarmOnKEV = (try? c.decodeIfPresent(Bool.self, forKey: .phoneAlarmOnKEV)) ?? d.phoneAlarmOnKEV
        notificationMinimum = (try? c.decodeIfPresent(Severity.self, forKey: .notificationMinimum)) ?? d.notificationMinimum
        badgeMinimum = (try? c.decodeIfPresent(Severity.self, forKey: .badgeMinimum)) ?? d.badgeMinimum
        fieldReportsAuto = (try? c.decodeIfPresent(Bool.self, forKey: .fieldReportsAuto)) ?? d.fieldReportsAuto
        fieldReportsRefresh = (try? c.decodeIfPresent(Bool.self, forKey: .fieldReportsRefresh)) ?? d.fieldReportsRefresh
        fieldReportDailyBudgetUSD = (try? c.decodeIfPresent(Double.self, forKey: .fieldReportDailyBudgetUSD)) ?? d.fieldReportDailyBudgetUSD
        autoFixKEV = (try? c.decodeIfPresent(Bool.self, forKey: .autoFixKEV)) ?? d.autoFixKEV
        autoFixCritical = (try? c.decodeIfPresent(Bool.self, forKey: .autoFixCritical)) ?? d.autoFixCritical
        maxAutoFixPerProject = (try? c.decodeIfPresent(Int.self, forKey: .maxAutoFixPerProject)) ?? d.maxAutoFixPerProject
        maxAutoFixTotal = (try? c.decodeIfPresent(Int.self, forKey: .maxAutoFixTotal)) ?? d.maxAutoFixTotal
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(cveList, forKey: .cveList)
        try c.encode(kev, forKey: .kev)
        try c.encode(epss, forKey: .epss)
        try c.encode(nvdEnabled, forKey: .nvdEnabled)
        try c.encode(osv, forKey: .osv)
        try c.encode(noFixRequeryInterval, forKey: .noFixRequeryInterval)
        try c.encode(thisMac, forKey: .thisMac)
        try c.encode(mainSyncInterval, forKey: .mainSyncInterval)
        try c.encode(releases, forKey: .releases)
        try c.encode(releaseAlerts, forKey: .releaseAlerts)
        try c.encode(unscoredTreatedAs, forKey: .unscoredTreatedAs)
        try c.encode(phoneAlarmOnKEV, forKey: .phoneAlarmOnKEV)
        try c.encode(notificationMinimum, forKey: .notificationMinimum)
        try c.encode(badgeMinimum, forKey: .badgeMinimum)
        try c.encode(fieldReportsAuto, forKey: .fieldReportsAuto)
        try c.encode(fieldReportsRefresh, forKey: .fieldReportsRefresh)
        try c.encode(fieldReportDailyBudgetUSD, forKey: .fieldReportDailyBudgetUSD)
        try c.encode(autoFixKEV, forKey: .autoFixKEV)
        try c.encode(autoFixCritical, forKey: .autoFixCritical)
        try c.encode(maxAutoFixPerProject, forKey: .maxAutoFixPerProject)
        try c.encode(maxAutoFixTotal, forKey: .maxAutoFixTotal)
    }

    // MARK: Persistence

    /// The stored settings, or the defaults when nothing (or something
    /// unreadable) is stored.
    public static func load(from defaults: UserDefaults = .standard) -> SecuritySettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(SecuritySettings.self, from: data) else { return SecuritySettings() }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    // MARK: Derived

    /// The severity a record counts as under the alert rules.
    public func effectiveSeverity(_ severity: Severity?) -> Severity {
        severity ?? unscoredTreatedAs
    }
}

/// Which new releases notify: none, a new major, a new major or minor, or
/// any (patches too).
public enum ReleaseAlertLevel: String, Codable, Sendable, CaseIterable {
    case off, major, minor, all

    public var label: String {
        switch self {
        case .off: return "Never"
        case .major: return "New major versions"
        case .minor: return "New major and minor versions"
        case .all: return "Every new release"
        }
    }

    /// Whether a release of `kind` is loud enough.
    public func notifies(_ kind: UpdateKind) -> Bool {
        switch self {
        case .off: return false
        case .major: return kind == .major
        case .minor: return kind != .patch
        case .all: return true
        }
    }
}

/// The settings as the engine reads them from any thread: the store writes
/// a new value, the engine reads the latest on each decision.
public final class SecuritySettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SecuritySettings

    public init(_ settings: SecuritySettings = SecuritySettings()) { current = settings }

    public var value: SecuritySettings {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}
