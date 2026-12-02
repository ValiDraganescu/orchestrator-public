import Foundation

/// `/etc/os-release` → the OSV distro ecosystem, or why there is none.
public enum OSReleaseParser {
    public enum Result: Equatable, Sendable {
        /// `Debian:13`, `Ubuntu:24.04:LTS`, `Alpine:v3.24` (OSV), the RPM
        /// ones OSV indexes (`Red Hat:enterprise_linux:9`, `AlmaLinux:9`,
        /// `Rocky Linux:9`) and `Amazon Linux:2023` / `Amazon Linux:2`
        /// (ALAS).
        case distro(Ecosystem)
        /// A distro with no advisory source here (`fedora`, `ol`, `centos`,
        /// SUSE, …) or an unknown one; `id` is the `ID=` value.
        case unsupported(id: String, prettyName: String?)
    }

    public static func fields(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in ParseText.lines(text) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
            out[String(t[..<eq])] = ParseText.unquote(String(t[t.index(after: eq)...]))
        }
        return out
    }

    public static func ecosystem(_ text: String) -> Result {
        let f = fields(text)
        let id = (f["ID"] ?? "").lowercased()
        let versionID = f["VERSION_ID"] ?? ""
        switch id {
        case "debian":
            let major = versionID.split(separator: ".").first.map(String.init) ?? versionID
            guard !major.isEmpty, major.first?.isNumber == true else { return .unsupported(id: id, prettyName: f["PRETTY_NAME"]) }
            return .distro(Ecosystem("Debian:\(major)"))
        case "ubuntu":
            guard !versionID.isEmpty else { return .unsupported(id: id, prettyName: f["PRETTY_NAME"]) }
            let lts = (f["VERSION"] ?? "").contains("LTS")
            return .distro(Ecosystem(lts ? "Ubuntu:\(versionID):LTS" : "Ubuntu:\(versionID)"))
        case "alpine":
            let parts = versionID.split(separator: ".")
            guard parts.count >= 2 else { return .unsupported(id: id, prettyName: f["PRETTY_NAME"]) }
            return .distro(Ecosystem("Alpine:v\(parts[0]).\(parts[1])"))
        case "rhel", "almalinux", "rocky":
            // OSV keys these by major release (UBI images say `rhel`).
            let major = versionID.split(separator: ".").first.map(String.init) ?? ""
            guard major.first?.isNumber == true else { return .unsupported(id: id, prettyName: f["PRETTY_NAME"]) }
            let family = id == "rhel" ? "Red Hat:enterprise_linux" : id == "almalinux" ? "AlmaLinux" : "Rocky Linux"
            return .distro(Ecosystem("\(family):\(major)"))
        case "amzn":
            guard versionID == "2" || versionID == "2023" else { return .unsupported(id: id, prettyName: f["PRETTY_NAME"]) }
            return .distro(Ecosystem("Amazon Linux:\(versionID)"))
        default:
            return .unsupported(id: id, prettyName: f["PRETTY_NAME"])
        }
    }
}

/// `/var/lib/dpkg/status`: installed packages only. OSV's Debian and
/// Ubuntu advisories are keyed by SOURCE package, so the item is the source
/// name (and the source version when `Source:` states one), with the
/// binary package kept in `depPath` when it differs.
public enum DpkgStatusParser {
    public struct Entry: Hashable, Sendable {
        public var binary: String
        public var source: String
        public var version: String
        public var architecture: String?
    }

    public static func parse(_ text: String) -> [Entry] {
        var out: [Entry] = []
        for paragraph in paragraphs(text) {
            guard paragraph["Status"]?.hasSuffix(" installed") == true || paragraph["Status"] == "install ok installed" else { continue }
            guard let binary = paragraph["Package"], let version = paragraph["Version"] else { continue }
            var source = binary
            var sourceVersion = version
            if let s = paragraph["Source"] {
                if let paren = s.firstIndex(of: "(") , s.hasSuffix(")") {
                    source = s[..<paren].trimmingCharacters(in: .whitespaces)
                    sourceVersion = String(s[s.index(after: paren)..<s.index(before: s.endIndex)])
                } else {
                    source = s.trimmingCharacters(in: .whitespaces)
                }
            }
            out.append(Entry(binary: binary, source: source, version: sourceVersion, architecture: paragraph["Architecture"]))
        }
        return out
    }

    /// RFC 822-style paragraphs; continuation lines (leading space) are
    /// folded into the previous field.
    static func paragraphs(_ text: String) -> [[String: String]] {
        var out: [[String: String]] = []
        var current: [String: String] = [:]
        var lastKey: String?
        for line in ParseText.lines(text) {
            if line.isEmpty {
                if !current.isEmpty { out.append(current) }
                current = [:]
                lastKey = nil
                continue
            }
            if line.first == " " || line.first == "\t" {
                if let k = lastKey { current[k, default: ""] += "\n" + line }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            current[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            lastKey = key
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

/// `/lib/apk/db/installed`: `P:` name, `V:` version, `o:` origin (the
/// aport OSV's Alpine advisories are keyed by). The item is the origin,
/// with the binary subpackage in `depPath` when it differs.
public enum ApkInstalledParser {
    public struct Entry: Hashable, Sendable {
        public var package: String
        public var origin: String
        public var version: String
    }

    public static func parse(_ text: String) -> [Entry] {
        var out: [Entry] = []
        var fields: [String: String] = [:]
        func flush() {
            if let p = fields["P"], let v = fields["V"] {
                out.append(Entry(package: p, origin: fields["o"] ?? p, version: v))
            }
            fields = [:]
        }
        for line in ParseText.lines(text) {
            if line.isEmpty { flush(); continue }
            guard line.count >= 2, line[line.index(after: line.startIndex)] == ":" else { continue }
            let key = String(line.first!)
            if fields[key] == nil { fields[key] = String(line.dropFirst(2)) }
        }
        flush()
        return out
    }
}

/// What a read image's OS database says, as inventory items.
public enum ImageOSInventory {
    /// Items for one image's OS packages. `depPath` starts with
    /// `prefix` (`Dockerfile › FROM postgres:18`, or `postgres:18` for This
    /// Mac) and ends with the binary package when it differs from the
    /// source. RPM distros are listed by BINARY package (Red Hat's and
    /// Amazon's advisories name `openssl-libs`, not the source rpm) at
    /// `epoch:version-release`. An `.unsupported` distro yields no items and
    /// a problem.
    public static func items(osRelease: String, dpkgStatus: String?, apkInstalled: String?, rpmPackages: [RPMPackage]? = nil,
                             context: ParseContext, pathPrefix: [String]) -> (items: [InventoryItem], problem: InventoryProblem?) {
        switch OSReleaseParser.ecosystem(osRelease) {
        case .unsupported(let id, let pretty):
            let name = pretty ?? (id.isEmpty ? "unknown distro" : id)
            return ([], InventoryProblem(source: context.source, message: "not scanned: no advisory source covers \(name) (OSV has no \(id.isEmpty ? "data" : "`\(id)`") ecosystem)"))
        case .distro(let eco):
            var items: [InventoryItem] = []
            var seen = Set<String>()
            if let dpkg = dpkgStatus, eco.family == "Debian" || eco.family == "Ubuntu" {
                for e in DpkgStatusParser.parse(dpkg) where seen.insert("\(e.source)@\(e.version)").inserted {
                    let path = pathPrefix + (e.binary == e.source ? [] : [e.binary])
                    items.append(context.item(eco, e.source, e.version, depPath: path))
                }
            } else if let apk = apkInstalled, eco.family == "Alpine" {
                for e in ApkInstalledParser.parse(apk) where seen.insert("\(e.origin)@\(e.version)").inserted {
                    let path = pathPrefix + (e.package == e.origin ? [] : [e.package])
                    items.append(context.item(eco, e.origin, e.version, depPath: path))
                }
            } else if let rpms = rpmPackages, eco.versionScheme == .rpm {
                // Multilib installs list a package once per arch: one row.
                for p in rpms where seen.insert("\(p.name)@\(p.evr)").inserted {
                    items.append(context.item(eco, p.name, p.evr, depPath: pathPrefix))
                }
            } else {
                return ([], InventoryProblem(source: context.source, message: "\(eco.rawValue) image has no readable package database"))
            }
            return (items, nil)
        }
    }
}
