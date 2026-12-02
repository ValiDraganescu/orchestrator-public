import Foundation
import XCTest
@testable import OrchestratorSecurity

/// Real feed payloads under `Fixtures/feeds/`, downloaded once with curl
/// (cvelistV5 records, a trimmed deltaLog and KEV catalogue, a FIRST EPSS
/// answer, an NVD answer).
enum Fixtures {
    struct Missing: Error, CustomStringConvertible {
        var name: String
        var description: String { "missing fixture \(name).json" }
    }

    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/feeds") else {
            throw Missing(name: name)
        }
        return try Data(contentsOf: url)
    }

    static func record(_ id: String) throws -> CVERecord {
        try CVERecord.decode(try data(id))
    }

    /// A fixture record re-labelled as another CVE id (for deltaLog entries
    /// the fixture set does not carry).
    static func record(_ template: String, as id: String) throws -> Data {
        let text = try XCTUnwrap(String(data: try data(template), encoding: .utf8))
        return Data(text.replacingOccurrences(of: template, with: id).utf8)
    }
}

/// Canned HTTP. Routes match on the request URL's absolute string, exact
/// first then by prefix; every request is logged.
final class FakeFetcher: HTTPFetching, @unchecked Sendable {
    struct Response {
        var status: Int
        var body: Data
        var headers: [String: String]
    }
    enum Failure: Error { case offline }

    private let lock = NSLock()
    private var exact: [String: Response] = [:]
    private var prefixes: [(String, (URLRequest) -> Response?)] = []
    private(set) var requests: [URLRequest] = []
    /// Thrown instead of answering, for the whole fetcher.
    var failure: Error?

    func set(_ url: String, status: Int = 200, body: Data = Data(), headers: [String: String] = [:]) {
        lock.lock(); defer { lock.unlock() }
        exact[url] = Response(status: status, body: body, headers: headers)
    }

    func set(_ url: URL, status: Int = 200, body: Data = Data(), headers: [String: String] = [:]) {
        set(url.absoluteString, status: status, body: body, headers: headers)
    }

    func route(prefix: String, _ handler: @escaping (URLRequest) -> Response?) {
        lock.lock(); defer { lock.unlock() }
        prefixes.append((prefix, handler))
    }

    func requests(to prefix: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url?.absoluteString.hasPrefix(prefix) == true }
    }

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let failure = self.failure
        let url = request.url!.absoluteString
        var response = exact[url]
        if response == nil {
            for (prefix, handler) in prefixes where url.hasPrefix(prefix) {
                if let r = handler(request) { response = r; break }
            }
        }
        lock.unlock()
        if let failure { throw failure }
        guard let response else {
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        return (response.body, http)
    }
}

extension XCTestCase {
    func temporaryDatabaseURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrchestratorSecurityTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("security.sqlite")
    }

    func makeDatabase() throws -> SecurityDatabase {
        try SecurityDatabase(at: temporaryDatabaseURL())
    }
}
