import ClerkCore
import Darwin
import Foundation

public final class UnixSocketClient: WorkerClientProtocol, Sendable {
    public let socketPath: String

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    public func health() async throws -> WorkerHealth {
        try await sendRequest(method: "GET", path: "/v1/health", body: Optional<Int>.none)
    }

    public func capabilities() async throws -> WorkerCapabilities {
        try await sendRequest(method: "GET", path: "/v1/capabilities", body: Optional<Int>.none)
    }

    public func modelStatus() async throws -> WorkerModelStatus {
        try await sendRequest(method: "GET", path: "/v1/models/status", body: Optional<Int>.none)
    }

    public func runJob(_ request: WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error> {
        let socketPath = self.socketPath
        return AsyncThrowingStream { continuation in
            let fdHolder = FDHolder()
            continuation.onTermination = { _ in
                fdHolder.closeIfOpen()
            }

            Task.detached(priority: .userInitiated) {
                do {
                    let fd = try Self.connectSocket(path: socketPath)
                    fdHolder.set(fd)
                    defer { fdHolder.closeIfOpen() }

                    let payload = try JSONEncoder().encode(request)
                    let httpReq = Self.buildHTTPRequest(method: "POST", path: "/v1/jobs", body: payload)
                    try POSIXSocketHelpers.writeAll(fd: fd, data: httpReq)

                    let (statusCode, headers, initialBody) = try Self.readResponseHeader(fd: fd)
                    guard (200..<300).contains(statusCode) else {
                        let rest = (try? Self.readAllRemaining(fd: fd, initial: initialBody, contentLength: nil)) ?? initialBody
                        let bodyStr = String(data: rest, encoding: .utf8) ?? ""
                        throw UnixSocketError.httpError(statusCode: statusCode, body: bodyStr)
                    }

                    let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
                    if isChunked {
                        try Self.streamChunkedNDJSON(fd: fd, initial: initialBody, continuation: continuation)
                    } else {
                        try Self.streamRawNDJSON(fd: fd, initial: initialBody, continuation: continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public func cancelJob(id: String) async throws {
        let _: EmptyOrStatusResponse = try await sendRequest(method: "POST", path: "/v1/jobs/\(id)/cancel", body: Optional<Int>.none)
    }

    public func unloadModels() async throws {
        let _: EmptyOrStatusResponse = try await sendRequest(method: "POST", path: "/v1/models/unload", body: Optional<Int>.none)
    }

    public func shutdown() async throws {
        let _: EmptyOrStatusResponse = try await sendRequest(method: "POST", path: "/v1/shutdown", body: Optional<Int>.none)
    }

    private struct EmptyOrStatusResponse: Decodable {
        let status: String?
        let cancelled: Bool?
    }

    private func sendRequest<Req: Encodable & Sendable, Resp: Decodable & Sendable>(
        method: String,
        path: String,
        body: Req?
    ) async throws -> Resp {
        let socketPath = self.socketPath
        let bodyData = try body.map { try JSONEncoder().encode($0) }
        let responseData = try await Task.detached(priority: .userInitiated) {
            let fd = try Self.connectSocket(path: socketPath)
            defer { Darwin.close(fd) }

            let httpReq = Self.buildHTTPRequest(method: method, path: path, body: bodyData)
            try POSIXSocketHelpers.writeAll(fd: fd, data: httpReq)

            let (statusCode, headers, initialBody) = try Self.readResponseHeader(fd: fd)
            let contentLength = headers["content-length"].flatMap(Int.init)
            let fullBody = try Self.readAllRemaining(fd: fd, initial: initialBody, contentLength: contentLength)

            guard (200..<300).contains(statusCode) else {
                let bodyStr = String(data: fullBody, encoding: .utf8) ?? ""
                throw UnixSocketError.httpError(statusCode: statusCode, body: bodyStr)
            }

            return fullBody
        }.value

        return try JSONDecoder().decode(Resp.self, from: responseData)
    }

    private static func connectSocket(path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            throw UnixSocketError.systemCallFailed(call: "socket", errno: err, message: String(cString: strerror(err)))
        }
        POSIXSocketHelpers.disableSigPipe(fd: fd)

        var addr = try POSIXSocketHelpers.makeUnixAddress(path: path)
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard result == 0 else {
            let err = errno
            Darwin.close(fd)
            throw UnixSocketError.systemCallFailed(call: "connect", errno: err, message: String(cString: strerror(err)))
        }
        return fd
    }

    private static func buildHTTPRequest(method: String, path: String, body: Data?) -> Data {
        var header = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
        if let body {
            header += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
            var data = Data(header.utf8)
            data.append(body)
            return data
        } else {
            header += "Content-Length: 0\r\n\r\n"
            return Data(header.utf8)
        }
    }

    private static func readResponseHeader(fd: Int32) throws -> (Int, [String: String], Data) {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var headerEndRange: Range<Data.Index>?

        while headerEndRange == nil {
            let chunk = try POSIXSocketHelpers.readChunk(fd: fd)
            if chunk.isEmpty {
                throw UnixSocketError.connectionClosed
            }
            buffer.append(chunk)
            headerEndRange = buffer.range(of: delimiter)
            if buffer.count > 1_048_576 && headerEndRange == nil {
                throw UnixSocketError.invalidHTTPResponse("Response headers too large")
            }
        }

        guard let range = headerEndRange else {
            throw UnixSocketError.invalidHTTPResponse("Missing header terminator")
        }

        let headerData = buffer[..<range.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw UnixSocketError.invalidHTTPResponse("Invalid UTF-8 response headers")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw UnixSocketError.invalidHTTPResponse("Missing status line")
        }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
            throw UnixSocketError.invalidHTTPResponse("Malformed status line: \(statusLine)")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colonIdx = line.firstIndex(of: ":") {
                let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let initialBody = Data(buffer[range.upperBound...])
        return (statusCode, headers, initialBody)
    }

    private static func readAllRemaining(fd: Int32, initial: Data, contentLength: Int?) throws -> Data {
        var body = initial
        if let contentLength {
            while body.count < contentLength {
                let chunk = try POSIXSocketHelpers.readChunk(fd: fd)
                if chunk.isEmpty { break }
                body.append(chunk)
            }
            if body.count > contentLength {
                return Data(body.prefix(contentLength))
            }
            return body
        }

        while true {
            let chunk = try POSIXSocketHelpers.readChunk(fd: fd)
            if chunk.isEmpty { break }
            body.append(chunk)
        }
        return body
    }

    private static func streamRawNDJSON(
        fd: Int32,
        initial: Data,
        continuation: AsyncThrowingStream<WorkerJobStreamEvent, Error>.Continuation
    ) throws {
        var lineBuffer = initial
        let decoder = JSONDecoder()

        func drainLines() throws {
            while let nlIndex = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer[..<nlIndex]
                lineBuffer = Data(lineBuffer[lineBuffer.index(after: nlIndex)...])
                let trimmed = lineData.filter { $0 != 0x0D }
                if !trimmed.isEmpty {
                    let event = try decoder.decode(WorkerJobStreamEvent.self, from: trimmed)
                    continuation.yield(event)
                }
            }
        }

        try drainLines()
        while true {
            let chunk = try POSIXSocketHelpers.readChunk(fd: fd)
            if chunk.isEmpty {
                let trimmed = lineBuffer.filter { $0 != 0x0D && $0 != 0x0A && $0 != 0x20 }
                if !trimmed.isEmpty {
                    let event = try decoder.decode(WorkerJobStreamEvent.self, from: lineBuffer)
                    continuation.yield(event)
                }
                break
            }
            lineBuffer.append(chunk)
            try drainLines()
        }
    }

    private static func streamChunkedNDJSON(
        fd: Int32,
        initial: Data,
        continuation: AsyncThrowingStream<WorkerJobStreamEvent, Error>.Continuation
    ) throws {
        var rawBuffer = initial
        var ndjsonBuffer = Data()
        let decoder = JSONDecoder()
        let crlf = Data("\r\n".utf8)

        func drainNDJSONLines() throws {
            while let nlIndex = ndjsonBuffer.firstIndex(of: 0x0A) {
                let lineData = ndjsonBuffer[..<nlIndex]
                ndjsonBuffer = Data(ndjsonBuffer[ndjsonBuffer.index(after: nlIndex)...])
                let trimmed = lineData.filter { $0 != 0x0D }
                if !trimmed.isEmpty {
                    let event = try decoder.decode(WorkerJobStreamEvent.self, from: trimmed)
                    continuation.yield(event)
                }
            }
        }

        while true {
            while let crlfRange = rawBuffer.range(of: crlf) {
                let sizeData = rawBuffer[..<crlfRange.lowerBound]
                guard let sizeStr = String(data: sizeData, encoding: .utf8)?.split(separator: ";").first,
                      let chunkSize = Int(sizeStr.trimmingCharacters(in: .whitespaces), radix: 16) else {
                    throw UnixSocketError.invalidHTTPResponse("Invalid chunked transfer encoding size")
                }
                let payloadStart = crlfRange.upperBound
                let neededEnd = payloadStart + chunkSize + 2
                if rawBuffer.count < neededEnd {
                    break
                }
                if chunkSize == 0 {
                    try drainNDJSONLines()
                    return
                }
                let payload = rawBuffer[payloadStart..<(payloadStart + chunkSize)]
                ndjsonBuffer.append(payload)
                rawBuffer = Data(rawBuffer[neededEnd...])
                try drainNDJSONLines()
            }

            let next = try POSIXSocketHelpers.readChunk(fd: fd)
            if next.isEmpty { break }
            rawBuffer.append(next)
        }
        try drainNDJSONLines()
    }

    private final class FDHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32 = -1

        func set(_ fd: Int32) {
            lock.lock()
            self.fd = fd
            lock.unlock()
        }

        func closeIfOpen() {
            lock.lock()
            let current = fd
            fd = -1
            lock.unlock()
            if current >= 0 {
                Darwin.shutdown(current, SHUT_RDWR)
                Darwin.close(current)
            }
        }
    }
}
