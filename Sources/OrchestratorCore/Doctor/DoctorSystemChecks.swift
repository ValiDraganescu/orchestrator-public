import ApplicationServices
import AVFoundation
import Foundation
import Security

/// macOS permissions and the local services around the app. Every probe
/// reads state; none prompts (`AXIsProcessTrusted`, not the `WithOptions`
/// prompt variant; `authorizationStatus`, never `requestAccess`).
public enum DoctorSystemChecks {
    public static func checks(host: DoctorHost) -> [DoctorCheck] {
        [microphone, accessibility, localHTTPS, codeSigning, controlSocket(host: host)]
    }

    static let microphone = DoctorCheck(id: "system.microphone", group: .system, name: "Microphone", neededBy: ["dictation"]) { c in
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return c.ok("granted")
        case .notDetermined:
            return c.attention("not asked yet", impact: "the first dictation shows the permission prompt")
        case .denied:
            return c.missing("denied", impact: "dictation and voice notes cannot hear you", fix: DoctorFix.microphonePrivacy)
        case .restricted:
            return c.missing("restricted by policy", impact: "dictation and voice notes cannot hear you", fix: DoctorFix.microphonePrivacy)
        @unknown default:
            return c.attention("unknown authorization state")
        }
    }

    static let accessibility = DoctorCheck(id: "system.accessibility", group: .system, name: "Accessibility", neededBy: ["dictation"]) { c in
        if AXIsProcessTrusted() {
            return c.ok("trusted · Option+Space can paste into other apps")
        }
        return c.missing("not trusted", impact: "Option+Space cannot paste dictation into other apps", fix: DoctorFix.accessibilityPrivacy)
    }

    static let localHTTPS = DoctorCheck(id: "system.local-https", group: .system, name: "Local HTTPS", neededBy: ["localhost-subdomains"]) { c in
        let certDir = LocalhostSubdomains.certDir
        guard DoctorProbe.isDirectory(certDir) else {
            return c.off("not set up · optional: create_localhost_subdomain sets it up on first use")
        }
        let fm = FileManager.default
        let certsPresent = fm.fileExists(atPath: "\(certDir)/local-dev.pem") && fm.fileExists(atPath: "\(certDir)/local-dev-key.pem")
        let (proxy, mappings) = LocalhostSubdomains.listMappings()
        let domains = LocalhostSubdomains.listDomains()
        let count = max(mappings.count, domains.count)
        let where_ = DoctorProbe.abbreviate(certDir) + "/"
        guard proxy != "none" else {
            return c.attention("\(where_) present · no Caddyfile or nginx.conf",
                               impact: "https://*.localhost subdomains do not resolve", fix: "create_localhost_subdomain")
        }
        let pidsOut = await DoctorProbe.run("/usr/bin/pgrep", ["-x", proxy], tag: "pgrep-\(proxy)", timeout: 3)
        let pids = DoctorParsers.pids(pidsOut.text)
        let proxyName = proxy == "caddy" ? "Caddy" : proxy
        let subdomains = "\(count) subdomain\(count == 1 ? "" : "s")"
        guard !pids.isEmpty else {
            let fix = proxy == "caddy"
                ? "sudo launchctl kickstart -k system/com.local-dev.caddy"
                : "sudo nginx -c \(certDir)/nginx.conf"
            return c.attention("\(proxyName) not running · \(subdomains) · certs in \(where_)",
                               impact: "https://*.localhost subdomains do not resolve", fix: fix)
        }
        guard certsPresent else {
            return c.attention("\(proxyName) running (pid \(pids[0])) · \(subdomains) · certificate files missing in \(where_)",
                               impact: "browsers refuse the local HTTPS endpoints", fix: "create_localhost_subdomain")
        }
        return c.ok("\(proxyName) running (pid \(pids[0])) · \(subdomains) · certs in \(where_)")
    }

    /// The Makefile's stable identity (ADR 0004) and its no-Apple-account fallback.
    static let appleDevelopmentPrefix = "Apple Development: "
    static let fallbackIdentity = "Orchestrator Dev"

    static let codeSigning = DoctorCheck(id: "system.code-signing", group: .system, name: "Code signing") { c in
        let bundlePath = Bundle.main.bundleURL.path
        guard bundlePath.hasSuffix(".app") else {
            return c.attention("unbundled build (\(DoctorProbe.abbreviate(bundlePath)))",
                               impact: "keychain ACLs and TCC grants do not carry over from the installed app", fix: "make install")
        }
        switch signingSubject(of: bundlePath) {
        case .failure(let why):
            return c.attention("signature unreadable · \(why)", impact: "keychain and TCC prompts may return after an install", fix: "make install")
        case .success(nil):
            return c.attention("ad-hoc signature",
                               impact: "keychain ACLs and TCC grants are lost on every install (ADR 0004)", fix: "make codesign-setup && make install")
        case .success(.some(let subject)):
            if subject.hasPrefix(appleDevelopmentPrefix) {
                return c.ok("\(subject) · keychain ACLs and TCC grants survive reinstalls")
            }
            if subject.hasPrefix(fallbackIdentity) {
                return c.attention("\(subject) (self-signed fallback)",
                                   impact: "keychain partition lists fall back to per-build cdhash, so prompts can return after an install",
                                   fix: "install the Apple Development certificate in Xcode, then make install")
            }
            return c.attention("signed by \(subject)", impact: "not the identity make install uses, grants may not carry over", fix: "make install")
        }
    }

    /// Subject summary of the leaf certificate, nil for an ad-hoc signature.
    static func signingSubject(of path: String) -> Result<String?, DoctorSigningError> {
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode)
        guard created == errSecSuccess, let code = staticCode else {
            return .failure(DoctorSigningError(message: "SecStaticCodeCreateWithPath \(created)"))
        }
        var info: CFDictionary?
        let copied = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard copied == errSecSuccess, let dict = info as? [String: Any] else {
            return .failure(DoctorSigningError(message: "SecCodeCopySigningInformation \(copied)"))
        }
        guard let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else {
            return .success(nil)
        }
        return .success(SecCertificateCopySubjectSummary(leaf) as String?)
    }

    public struct DoctorSigningError: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    static func controlSocket(host: DoctorHost) -> DoctorCheck {
        DoctorCheck(id: "system.control-socket", group: .system, name: "Control socket", neededBy: ["agents", "pull-requests"]) { c in
            let paths = await host.controlSocketPaths()
            guard let path = paths.first else {
                return c.off("no project open · each project gets its socket when it opens")
            }
            let status = await Task.detached(priority: .utility) { MCPStatusProbe.probe(socketPath: path) }.value
            let projects = "\(paths.count) project\(paths.count == 1 ? "" : "s")"
            switch status {
            case .online(let ms):
                return c.ok("answers in \(ms) ms · \(projects) listening · orc and the MCP tools reach the app")
            case .offline(let reason):
                return c.missing("\(reason) · \(projects)",
                                 impact: "orc and every MCP tool in the agent terminals cannot reach the app",
                                 fix: "quit and reopen Orchestrator")
            case .checking, .noProject:
                return c.attention("probe did not settle · \(projects)")
            }
        }
    }
}
