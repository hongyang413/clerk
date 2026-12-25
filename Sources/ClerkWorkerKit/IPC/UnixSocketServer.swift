import ClerkCore
import Darwin
import Foundation

public struct WorkerServiceHandlers: Sendable {
    public let health: @Sendable () async throws -> WorkerHealth
    public let capabilities: @Sendable () async throws -> WorkerCapabilities
    public let modelStatus: @Sendable () async throws -> WorkerModelStatus
    public let runJob: @Sendable (WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error>
    public let cancelJob: @Sendable (String) async throws -> Bool
    public let unloadModels: @Sendable () async throws -> Void
    public let shutdown: @Sendable () async throws -> Void

    public init(
        health: @escaping @Sendable () async throws -> WorkerHealth,
        capabilities: @escaping @Sendable () async throws -> WorkerCapabilities,
        modelStatus: @escaping @Sendable () async throws -> WorkerModelStatus,
        runJob: @escaping @Sendable (WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error>,
        cancelJob: @escaping @Sendable (String) async throws -> Bool,
        unloadModels: @escaping @Sendable () async throws -> Void,
        shutdown: @escaping @Sendable () async throws -> Void
    ) {
        self.health = health
        self.capabilities = capabilities
        self.modelStatus = modelStatus
        self.runJob = runJob
        self.cancelJob = cancelJob
        self.unloadModels = unloadModels
        self.shutdown = shutdown
    }
}

public final class UnixSocketServer: @unchecked Sendable {
    public let socketPath: String
    private let handlers: WorkerServiceHandlers
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isRunning = false
    private let acceptQueue = DispatchQueue(label: "io.github.hongyang413.clerk.worker.unix-socket-accept", qos: .userInitiated)

    public init(socketPath: String, handlers: WorkerServiceHandlers) {
        self.socketPath = socketPath
        self.handlers = handlers
    }

    deinit {
        stop()
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }

        guard !isRunning else { return }

        let parentURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            throw UnixSocketError.systemCallFailed(call: "socket", errno: err, message: String(cString: strerror(err)))
        }
        POSIXSocketHelpers.disableSigPipe(fd: fd)

        var addr = try POSIXSocketHelpers.makeUnixAddress(path: socketPath)
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw UnixSocketError.systemCallFailed(call: "bind", errno: err, message: String(cString: strerror(err)))
        }

        guard chmod(socketPath, 0o600) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw UnixSocketError.systemCallFailed(call: "chmod", errno: err, message: String(cString: strerror(err)))
        }

        guard Darwin.listen(fd, 128) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw UnixSocketError.systemCallFailed(call: "listen", errno: err, message: String(cString: strerror(err)))
        }

        self.listenFD = fd
        self.isRunning = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        let running = isRunning
        listenFD = -1
        isRunning = false
        lock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if running {
            unlink(socketPath)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            lock.lock()
            let running = isRunning
            lock.unlock()
            if !running { break }

            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }

            if clientFD < 0 {
                let err = errno
                if err == EINTR { continue }
                break
            }

            POSIXSocketHelpers.disableSigPipe(fd: clientFD)
            let handlers = self.handlers
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.handleClient(fd: clientFD, handlers: handlers)
                Darwin.close(clientFD)
            }
        }
    }

    private func handleClient(fd: Int32, handlers: WorkerServiceHandlers) async {
        do {
            let request = try readHTTPRequest(fd: fd)
            let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path

            switch (request.method, path) {
            case ("GET", "/v1/health"):
                let health = try await handlers.health()
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: health)

            case ("GET", "/v1/capabilities"):
                let caps = try await handlers.capabilities()
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: caps)

            case ("GET", "/v1/models/status"):
                let status = try await handlers.modelStatus()
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: status)

            case ("POST", "/v1/jobs"):
                let jobRequest: WorkerJobRequest
                do {
                    jobRequest = try JSONDecoder().decode(WorkerJobRequest.self, from: request.body)
                } catch {
                    try sendError(fd: fd, statusCode: 400, statusText: "Bad Request", message: "Invalid WorkerJobRequest JSON: \(error.localizedDescription)")
                    return
                }
                await streamJob(fd: fd, request: jobRequest, handlers: handlers)

            case ("POST", "/v1/models/unload"):
                try await handlers.unloadModels()
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: ["status": "unloaded"])

            case ("POST", "/v1/shutdown"):
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: ["status": "shutting_down"])
                try await handlers.shutdown()
                stop()

            case ("POST", _) where path.hasPrefix("/v1/jobs/") && path.hasSuffix("/cancel"):
                let trimmed = path.dropFirst("/v1/jobs/".count).dropLast("/cancel".count)
                let jobID = String(trimmed)
                if jobID.isEmpty || jobID.contains("/") {
                    try sendError(fd: fd, statusCode: 400, statusText: "Bad Request", message: "Invalid job ID")
                    return
                }
                let cancelled = try await handlers.cancelJob(jobID)
                try sendJSON(fd: fd, statusCode: 200, statusText: "OK", value: CancelResponse(cancelled: cancelled, jobID: jobID))

            default:
                try sendError(fd: fd, statusCode: 404, statusText: "Not Found", message: "Unknown endpoint: \(request.method) \(path)")
            }
        } catch {
            try? sendError(fd: fd, statusCode: 500, statusText: "Internal Server Error", message: error.localizedDescription)
        }
    }

    private func streamJob(fd: Int32, request: WorkerJobRequest, handlers: WorkerServiceHandlers) async {
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nConnection: close\r\n\r\n"
        do {
            try POSIXSocketHelpers.writeAll(fd: fd, data: Data(header.utf8))
        } catch {
            return
        }

        let encoder = JSONEncoder()
        let stream = handlers.runJob(request)
        do {
            for try await event in stream {
                var lineData = try encoder.encode(event)
                lineData.append(0x0A) // '\n'
                try POSIXSocketHelpers.writeAll(fd: fd, data: lineData)
            }
        } catch {
            let failedEvent = WorkerJobStreamEvent.failed(stage: nil, message: error.localizedDescription)
            if var lineData = try? encoder.encode(failedEvent) {
                lineData.append(0x0A)
                try? POSIXSocketHelpers.writeAll(fd: fd, data: lineData)
            }
        }
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private struct CancelResponse: Codable {
        let cancelled: Bool
        let jobID: String

        enum CodingKeys: String, CodingKey {
            case cancelled
            case jobID = "job_id"
        }
    }

    private func readHTTPRequest(fd: Int32) throws -> HTTPRequest {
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
                throw UnixSocketError.invalidHTTPResponse("Request headers too large")
            }
        }

        guard let range = headerEndRange else {
            throw UnixSocketError.invalidHTTPResponse("Missing header terminator")
        }

        let headerData = buffer[..<range.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw UnixSocketError.invalidHTTPResponse("Invalid UTF-8 headers")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            throw UnixSocketError.invalidHTTPResponse("Missing request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            throw UnixSocketError.invalidHTTPResponse("Malformed request line: \(requestLine)")
        }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colonIdx = line.firstIndex(of: ":") {
                let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        var body = Data(buffer[range.upperBound...])
        while body.count < contentLength {
            let chunk = try POSIXSocketHelpers.readChunk(fd: fd)
            if chunk.isEmpty { break }
            body.append(chunk)
        }
        if body.count > contentLength {
            body = Data(body.prefix(contentLength))
        }

        return HTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func sendJSON<T: Encodable>(fd: Int32, statusCode: Int, statusText: String, value: T) throws {
        let body = try JSONEncoder().encode(value)
        let header = "HTTP/1.1 \(statusCode) \(statusText)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        try POSIXSocketHelpers.writeAll(fd: fd, data: response)
    }

    private func sendError(fd: Int32, statusCode: Int, statusText: String, message: String) throws {
        try sendJSON(fd: fd, statusCode: statusCode, statusText: statusText, value: ["error": message])
    }
}
