import Foundation

/// The four groups of the report, in the order the pane shows them. The
/// raw value is the `group` field of every result (and the group header).
public enum DoctorGroup: String, Sendable, CaseIterable {
    case cli = "Command-line tools"
    case models = "AI models"
    case integrations = "Integrations"
    case system = "Permissions and local services"
    case security = "CVE Watch"

    /// The muted note after the header.
    public var subtitle: String? {
        switch self {
        case .cli: return "resolved through your login shell PATH"
        case .models: return "on-device"
        case .integrations: return "keychain + reachability"
        case .system: return nil
        case .security: return "feeds, OSV, field reports"
        }
    }
}

/// What a check needs from the running app that Core cannot reach on its
/// own (the open projects' sockets, the phone link). The app fills it in
/// at boot; tests and `orc` leave the defaults.
public struct DoctorHost: Sendable {
    public struct PhoneLinkSnapshot: Sendable {
        /// Listening / off / failed, as Settings → iPhone shows it.
        public var listener: String
        public var isListening: Bool
        /// Paired (confirmed) device names.
        public var paired: [String]
        /// Names of the devices connected right now.
        public var connected: [String]
        /// Most recent time any paired device said hello.
        public var lastSeen: Date?

        public init(listener: String, isListening: Bool, paired: [String], connected: [String], lastSeen: Date?) {
            self.listener = listener
            self.isListening = isListening
            self.paired = paired
            self.connected = connected
            self.lastSeen = lastSeen
        }
    }

    /// Control sockets of the open projects (the assistant root included).
    public var controlSocketPaths: @Sendable () async -> [String]
    /// The phone link as the app sees it; nil when no app is around.
    public var phoneLink: @Sendable () async -> PhoneLinkSnapshot?

    public init(controlSocketPaths: @escaping @Sendable () async -> [String] = { [] },
                phoneLink: @escaping @Sendable () async -> PhoneLinkSnapshot? = { nil }) {
        self.controlSocketPaths = controlSocketPaths
        self.phoneLink = phoneLink
    }
}

/// Builds the result of one check without repeating its identity.
public struct DoctorCheckBuilder: Sendable {
    public let id: String
    public let group: DoctorGroup
    public let name: String
    public let neededBy: [String]

    public func ok(_ detail: String) -> DoctorCheckResult {
        result(.ok, detail, nil, nil)
    }

    public func attention(_ detail: String, impact: String? = nil, fix: String? = nil) -> DoctorCheckResult {
        result(.attention, detail, impact, fix)
    }

    public func missing(_ detail: String, impact: String? = nil, fix: String? = nil) -> DoctorCheckResult {
        result(.missing, detail, impact, fix)
    }

    public func off(_ detail: String, fix: String? = nil) -> DoctorCheckResult {
        result(.off, detail, nil, fix)
    }

    private func result(_ status: DoctorStatus, _ detail: String, _ impact: String?, _ fix: String?) -> DoctorCheckResult {
        DoctorCheckResult(id: id, group: group.rawValue, name: name, status: status,
                          detail: detail, impact: impact, fix: fix, neededBy: neededBy)
    }
}

extension DoctorCheck {
    /// A check whose body receives a builder for its own identity.
    public init(id: String, group: DoctorGroup, name: String, neededBy: [String] = [],
                run: @escaping @Sendable (DoctorCheckBuilder) async -> DoctorCheckResult) {
        let builder = DoctorCheckBuilder(id: id, group: group, name: name, neededBy: neededBy)
        self.init(id: id, group: group.rawValue, name: name, neededBy: neededBy) {
            await run(builder)
        }
    }
}

/// Fix strings follow three conventions the Settings pane turns into a
/// button: `Settings → <Tab>` opens that tab, a URL (`https://…`,
/// `x-apple.systempreferences:…`) opens, anything else is a command the
/// pane copies to the clipboard. The pane never runs an installer.
public enum DoctorFix {
    public static let phoneTab = "Settings → iPhone"
    public static let extensionTab = "Settings → Extension"
    public static let microphonePrivacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    public static let accessibilityPrivacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
}

/// Every check the app registers at boot, in report order.
public enum DoctorChecks {
    public static func all(host: DoctorHost) -> [DoctorCheck] {
        DoctorCLIChecks.checks
            + DoctorModelChecks.checks
            + DoctorIntegrationChecks.checks(host: host)
            + DoctorSystemChecks.checks(host: host)
    }
}
