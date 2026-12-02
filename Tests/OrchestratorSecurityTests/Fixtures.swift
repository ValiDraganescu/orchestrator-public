import Foundation
import XCTest
@testable import OrchestratorSecurity

/// `Fixtures/matching/*`: real OSV responses and one real Grok answer,
/// downloaded once (see each test's comment for the command).
enum MatchingFixtures {
    static func data(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let url = try XCTUnwrap(Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "Fixtures/matching"),
                                "missing fixture \(name)", file: file, line: line)
        return try Data(contentsOf: url)
    }

    static func text(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try XCTUnwrap(String(data: data(name, file: file, line: line), encoding: .utf8), file: file, line: line)
    }

    static func vuln(_ id: String) throws -> OSVVulnerability {
        try OSVClient.parseVulnerability(data("\(id).json"))
    }
}

/// Replays canned responses keyed by URL path (+ a request counter), and
/// records every request so tests can assert on bodies.
final class OSVFakeFetcher: HTTPFetching, @unchecked Sendable {
    struct Call { let request: URLRequest; let body: [String: Any]? }
    private let lock = NSLock()
    private var queue: [String: [(Int, Data)]] = [:]   // path → [(status, body)]
    private(set) var calls: [Call] = []

    func enqueue(_ path: String, status: Int = 200, data: Data) {
        lock.lock(); defer { lock.unlock() }
        queue[path, default: []].append((status, data))
    }
    func enqueue(_ path: String, status: Int = 200, json: Any) {
        enqueue(path, status: status, data: try! JSONSerialization.data(withJSONObject: json))
    }

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        let path = request.url!.path
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        calls.append(Call(request: request, body: body))
        guard var list = queue[path], !list.isEmpty else { throw URLError(.fileDoesNotExist) }
        let (status, data) = list.removeFirst()
        queue[path] = list
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// A Grok stand-in: returns the canned answer, counts concurrency.
final class FakeFieldReportEngine: FieldReportEngine, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var questions: [String] = []
    private(set) var active = 0
    private(set) var peak = 0
    var answer: FieldReportAnswer
    var delayNS: UInt64 = 0

    init(answer: FieldReportAnswer) { self.answer = answer }

    func ask(question: String, effort: String) async throws -> FieldReportAnswer {
        lock.lock()
        questions.append(question)
        active += 1
        peak = max(peak, active)
        lock.unlock()
        if delayNS > 0 { try await Task.sleep(nanoseconds: delayNS) }
        lock.lock()
        active -= 1
        lock.unlock()
        return answer
    }
}
