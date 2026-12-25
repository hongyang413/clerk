import Darwin
import Foundation

public enum UnixSocketError: Error, LocalizedError, Sendable {
    case socketPathTooLong(String)
    case systemCallFailed(call: String, errno: Int32, message: String)
    case invalidHTTPResponse(String)
    case httpError(statusCode: Int, body: String)
    case connectionClosed

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(path):
            return "Unix socket path exceeds maximum length: \(path)"
        case let .systemCallFailed(call, code, message):
            return "POSIX \(call) failed (errno \(code)): \(message)"
        case let .invalidHTTPResponse(detail):
            return "Invalid HTTP response over Unix socket: \(detail)"
        case let .httpError(statusCode, body):
            return "Worker HTTP error \(statusCode): \(body)"
        case .connectionClosed:
            return "Unix socket connection closed unexpectedly"
        }
    }
}

enum POSIXSocketHelpers {
    static func makeUnixAddress(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            throw UnixSocketError.socketPathTooLong(path)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (idx, byte) in pathBytes.enumerated() {
                rawBuffer[idx] = byte
            }
        }
        return addr
    }

    static func disableSigPipe(fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    let err = errno
                    throw UnixSocketError.systemCallFailed(
                        call: "write",
                        errno: err,
                        message: String(cString: strerror(err))
                    )
                }
                if written == 0 {
                    throw UnixSocketError.connectionClosed
                }
                totalWritten += written
            }
        }
    }

    static func readChunk(fd: Int32, maxBytes: Int = 65536) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        while true {
            let count = Darwin.read(fd, &buffer, maxBytes)
            if count < 0 {
                if errno == EINTR { continue }
                let err = errno
                throw UnixSocketError.systemCallFailed(
                    call: "read",
                    errno: err,
                    message: String(cString: strerror(err))
                )
            }
            if count == 0 {
                return Data()
            }
            return Data(buffer[0..<count])
        }
    }
}
