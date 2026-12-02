import Foundation
import NIOCore

/// The messages the client sends (protocol 3.0), encoded into one buffer
/// each. Only what the simple query protocol needs.
enum FrontendMessage {
    /// Protocol 3.0 (`3 << 16`).
    static let protocolVersion: Int32 = 196_608
    static let sslRequestCode: Int32 = 80_877_103
    static let cancelRequestCode: Int32 = 80_877_102

    static func startup(user: String, database: String, applicationName: String = "Orchestrator") -> ByteBuffer {
        untyped { buf in
            buf.writeInteger(protocolVersion)
            for (key, value) in [("user", user), ("database", database), ("application_name", applicationName),
                                 ("client_encoding", "UTF8")] {
                buf.writeCString(key)
                buf.writeCString(value)
            }
            buf.writeInteger(UInt8(0))
        }
    }

    static func sslRequest() -> ByteBuffer {
        untyped { $0.writeInteger(sslRequestCode) }
    }

    static func cancelRequest(processID: Int32, secretKey: Int32) -> ByteBuffer {
        untyped { buf in
            buf.writeInteger(cancelRequestCode)
            buf.writeInteger(processID)
            buf.writeInteger(secretKey)
        }
    }

    /// Cleartext or MD5 password (`p`).
    static func password(_ text: String) -> ByteBuffer {
        typed("p") { $0.writeCString(text) }
    }

    /// SASLInitialResponse (`p`): mechanism, then the client-first-message.
    static func saslInitialResponse(mechanism: String, data: [UInt8]) -> ByteBuffer {
        typed("p") { buf in
            buf.writeCString(mechanism)
            buf.writeInteger(Int32(data.count))
            buf.writeBytes(data)
        }
    }

    /// SASLResponse (`p`): the raw client-final-message.
    static func saslResponse(_ data: [UInt8]) -> ByteBuffer {
        typed("p") { $0.writeBytes(data) }
    }

    static func query(_ sql: String) -> ByteBuffer {
        typed("Q") { $0.writeCString(sql) }
    }

    static func copyFail(_ reason: String) -> ByteBuffer {
        typed("f") { $0.writeCString(reason) }
    }

    static func terminate() -> ByteBuffer {
        typed("X") { _ in }
    }

    // MARK: - Framing

    /// Type byte, Int32 length (itself included), payload.
    private static func typed(_ type: Character, _ body: (inout ByteBuffer) -> Void) -> ByteBuffer {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        buf.writeInteger(type.asciiValue!)
        let lengthIndex = buf.writerIndex
        buf.writeInteger(Int32(0))
        body(&buf)
        buf.setInteger(Int32(buf.writerIndex - lengthIndex), at: lengthIndex)
        return buf
    }

    /// Startup, SSLRequest and CancelRequest have no type byte.
    private static func untyped(_ body: (inout ByteBuffer) -> Void) -> ByteBuffer {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        buf.writeInteger(Int32(0))
        body(&buf)
        buf.setInteger(Int32(buf.writerIndex), at: 0)
        return buf
    }
}

extension ByteBuffer {
    mutating func writeCString(_ string: String) {
        writeString(string)
        writeInteger(UInt8(0))
    }

    /// A NUL-terminated string at the reader index; nil when there is none.
    mutating func readCString() -> String? {
        guard let nul = readableBytesView.firstIndex(of: 0) else { return nil }
        let string = readString(length: nul - readerIndex)
        moveReaderIndex(forwardBy: 1)
        return string
    }
}
