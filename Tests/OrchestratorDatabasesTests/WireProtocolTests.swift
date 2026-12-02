import XCTest
import NIOCore
@testable import OrchestratorDatabases
import OrchestratorShared

final class WireProtocolTests: XCTestCase {
    func testStartupMessageLayout() {
        var buf = FrontendMessage.startup(user: "ann", database: "shop")
        XCTAssertEqual(buf.getInteger(at: 0, as: Int32.self), Int32(buf.readableBytes))
        XCTAssertEqual(buf.getInteger(at: 4, as: Int32.self), 196_608)
        buf.moveReaderIndex(forwardBy: 8)
        var pairs: [String] = []
        while let s = buf.readCString(), !s.isEmpty { pairs.append(s) }
        XCTAssertEqual(pairs, ["user", "ann", "database", "shop", "application_name", "Orchestrator", "client_encoding", "UTF8"])
        XCTAssertEqual(buf.readableBytes, 0)
    }

    func testQueryAndCancelEncoding() {
        let q = FrontendMessage.query("SELECT 1")
        XCTAssertEqual(Array(q.readableBytesView), [UInt8(ascii: "Q"), 0, 0, 0, 13] + Array("SELECT 1".utf8) + [0])
        let c = FrontendMessage.cancelRequest(processID: 42, secretKey: 7)
        XCTAssertEqual(Array(c.readableBytesView), [0, 0, 0, 16, 0x04, 0xD2, 0x16, 0x2E, 0, 0, 0, 42, 0, 0, 0, 7])
        XCTAssertEqual(Array(FrontendMessage.terminate().readableBytesView), [UInt8(ascii: "X"), 0, 0, 0, 4])
    }

    func testParseWaitsForAWholeMessage() throws {
        var buf = ByteBufferAllocator().buffer(capacity: 16)
        buf.writeInteger(UInt8(ascii: "Z"))
        buf.writeInteger(Int32(5))
        XCTAssertNil(try BackendMessage.parse(from: &buf))
        XCTAssertEqual(buf.readerIndex, 0)
        buf.writeInteger(UInt8(ascii: "I"))
        XCTAssertEqual(try BackendMessage.parse(from: &buf), .readyForQuery(UInt8(ascii: "I")))
        XCTAssertNil(try BackendMessage.parse(from: &buf))
    }

    func testDecodeRowDescriptionAndDataRowWithNull() throws {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        message(&buf, "T") { p in
            p.writeInteger(Int16(2))
            for (name, oid) in [("id", UInt32(23)), ("note", UInt32(25))] {
                p.writeCString(name)
                p.writeInteger(Int32(0)); p.writeInteger(Int16(0)); p.writeInteger(oid)
                p.writeInteger(Int16(-1)); p.writeInteger(Int32(-1)); p.writeInteger(Int16(0))
            }
        }
        message(&buf, "D") { p in
            p.writeInteger(Int16(2))
            p.writeInteger(Int32(1)); p.writeString("7")
            p.writeInteger(Int32(-1))
        }
        message(&buf, "C") { $0.writeCString("SELECT 1") }
        XCTAssertEqual(try BackendMessage.parse(from: &buf),
                       .rowDescription([FieldDescription(name: "id", typeOID: 23), FieldDescription(name: "note", typeOID: 25)]))
        guard case .dataRow(let row) = try BackendMessage.parse(from: &buf) else { return XCTFail("no DataRow") }
        XCTAssertEqual(try BackendMessage.decodeDataRow(row), ["7", nil])
        XCTAssertEqual(try BackendMessage.parse(from: &buf), .commandComplete("SELECT 1"))
    }

    func testDecodeErrorResponse() throws {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        message(&buf, "E") { p in
            for (code, value) in [("S", "ERROR"), ("V", "ERROR"), ("C", "22012"), ("M", "division by zero"), ("P", "8")] {
                p.writeInteger(Character(code).asciiValue!); p.writeCString(value)
            }
            p.writeInteger(UInt8(0))
        }
        guard case .error(let fields) = try BackendMessage.parse(from: &buf) else { return XCTFail("no ErrorResponse") }
        let error = DatabaseServerError(fields: fields)
        XCTAssertEqual(error.sqlState, "22012")
        XCTAssertEqual(error.message, "division by zero")
        XCTAssertEqual(error.position, 8)
    }

    func testDecodeAuthenticationRequests() throws {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        message(&buf, "R") { $0.writeInteger(Int32(5)); $0.writeBytes([1, 2, 3, 4]) }
        message(&buf, "R") { $0.writeInteger(Int32(10)); $0.writeCString("SCRAM-SHA-256-PLUS"); $0.writeCString("SCRAM-SHA-256"); $0.writeInteger(UInt8(0)) }
        XCTAssertEqual(try BackendMessage.parse(from: &buf), .authentication(.md5Password(salt: [1, 2, 3, 4])))
        XCTAssertEqual(try BackendMessage.parse(from: &buf), .authentication(.sasl(mechanisms: ["SCRAM-SHA-256-PLUS", "SCRAM-SHA-256"])))
    }

    func testMalformedLengthIsAProtocolError() {
        var buf = ByteBufferAllocator().buffer(capacity: 8)
        buf.writeInteger(UInt8(ascii: "Z"))
        buf.writeInteger(Int32(2))
        XCTAssertThrowsError(try BackendMessage.parse(from: &buf))
    }

    func testMD5Password() {
        XCTAssertEqual(MD5Password.response(user: "md5user", password: "md5-secret", salt: [1, 2, 3, 4]),
                       "md5683becbfbf4cc297e2fcbcf72c90c0ff")
    }

    /// RFC 7677 section 3.
    func testSCRAMSHA256RFC7677Vector() throws {
        var client = SCRAMClient(user: "user", password: "pencil", clientNonce: "rOprNGfwEbeRWgbNEkqO")
        XCTAssertEqual(client.clientFirstMessage(), "n,,n=user,r=rOprNGfwEbeRWgbNEkqO")
        let serverFirst = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
        XCTAssertEqual(try client.clientFinalMessage(serverFirst: serverFirst),
                       "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=")
        XCTAssertNoThrow(try client.verify(serverFinal: "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="))
        XCTAssertThrowsError(try client.verify(serverFinal: "v=AAAATRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="))
    }

    func testSCRAMRefusesANonceThatDoesNotExtendOurs() {
        var client = SCRAMClient(password: "x", clientNonce: "abc")
        _ = client.clientFirstMessage()
        XCTAssertThrowsError(try client.clientFinalMessage(serverFirst: "r=zzz123,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"))
    }

    func testSSHTunnelArguments() {
        let args = SSHTunnelProcess.arguments(SSHTunnel(host: "bastion", port: 2222, user: "ops", identityFile: "/k/id"),
                                              localPort: 60000, dbHost: "db.internal", dbPort: 5432)
        XCTAssertEqual(args, ["-N", "-L", "127.0.0.1:60000:db.internal:5432", "-o", "ExitOnForwardFailure=yes", "-o", "BatchMode=yes",
                              "-o", "ServerAliveInterval=30", "-p", "2222", "-i", "/k/id", "ops@bastion"])
    }

    /// ssh exiting before the forward is up is the failure, in ssh's words
    /// (nothing listens on port 1).
    func testSSHTunnelThatCannotConnectFailsWithSSHsReason() async throws {
        setenv(AppSupportNamespace.overrideEnvVar, "OrchestratorTest", 1)
        let started = Date()
        do {
            _ = try await SSHTunnelProcess.start(SSHTunnel(host: "127.0.0.1", port: 1), to: "db", port: 5432, connectionID: UUID())
            XCTFail("a tunnel to nowhere opened")
        } catch let error as DatabaseClientError {
            XCTAssertTrue(error.message.lowercased().contains("refused"), error.message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testDryRunGuards() {
        XCTAssertTrue(DryRun.endsTransaction("COMMIT"))
        XCTAssertTrue(DryRun.endsTransaction("prepare transaction 'x'"))
        XCTAssertFalse(DryRun.endsTransaction("PREPARE p AS SELECT 1"))
        XCTAssertEqual(DryRun.returningProbe(["DELETE FROM t WHERE a = 1 -- old"]), "DELETE FROM t WHERE a = 1 -- old\nRETURNING *")
        XCTAssertNil(DryRun.returningProbe(["UPDATE t SET a = 1 RETURNING a"]))
        XCTAssertNil(DryRun.returningProbe(["INSERT INTO t VALUES (1)"]))
        XCTAssertNil(DryRun.returningProbe(["DELETE FROM t", "DELETE FROM u"]))
    }

    func testAScriptsOwnBeginCommitIsUnwrapped() {
        XCTAssertEqual(DryRun.unwrapped(["BEGIN", "UPDATE t SET a = 1", "DO $$ BEGIN PERFORM 1; END $$", "COMMIT"]),
                       ["UPDATE t SET a = 1", "DO $$ BEGIN PERFORM 1; END $$"])
        XCTAssertEqual(DryRun.unwrapped(["start transaction", "delete from t", "end"]), ["delete from t"])
        XCTAssertEqual(DryRun.unwrapped(["UPDATE t SET a = 1"]), ["UPDATE t SET a = 1"])
        // Anything else that controls the transaction stays a refusal.
        XCTAssertNil(DryRun.unwrapped(["BEGIN", "UPDATE t SET a = 1", "ROLLBACK"]))
        XCTAssertNil(DryRun.unwrapped(["BEGIN", "UPDATE t SET a = 1", "SAVEPOINT s", "COMMIT"]))
        XCTAssertNil(DryRun.unwrapped(["UPDATE t SET a = 1", "COMMIT"]))
        let plan = ApprovedScript(["BEGIN", "UPDATE t SET a = 1", "COMMIT", "BEGIN", "DELETE FROM t", "COMMIT"])
        XCTAssertTrue(plan.ownsTransaction)
        XCTAssertEqual(plan.statements.count, 6)
        XCTAssertEqual(ApprovedScript.headline("-- fix\n  UPDATE invoicing_contracts c\n  SET a = 1"), "UPDATE invoicing_contracts c")
    }

    func testPreparedNameIsStable() {
        XCTAssertEqual(ParameterizedRun.preparedName("SELECT $1"), ParameterizedRun.preparedName("SELECT $1"))
        XCTAssertNotEqual(ParameterizedRun.preparedName("SELECT $1"), ParameterizedRun.preparedName("SELECT $2"))
        XCTAssertThrowsError(try ParameterizedRun.single("SELECT $1; SELECT $2"))
    }

    private func message(_ buf: inout ByteBuffer, _ type: Character, _ body: (inout ByteBuffer) -> Void) {
        var payload = ByteBufferAllocator().buffer(capacity: 32)
        body(&payload)
        buf.writeInteger(type.asciiValue!)
        buf.writeInteger(Int32(payload.readableBytes + 4))
        buf.writeBuffer(&payload)
    }
}
