import ClerkCore
import Darwin
import Foundation

public enum WorkerProcessError: Error, LocalizedError, Sendable {
    case executableNotFound(searched: [String])
    case failedToStart(String)
    case startupTimeout(socketPath: String)
    case crashed(exitCode: Int32, terminationReason: String, stderrTail: String)

    public var errorDescription: String? {
        switch self {
        case let .executableNotFound(searched):
            return "Could not locate clerk-worker executable. Searched: \(searched.joined(separator: ", "))"
        case let .failedToStart(reason):
            return "clerk-worker failed to start: \(reason)"
        case let .startupTimeout(socketPath):
            return "Timed out waiting for clerk-worker to listen on \(socketPath)"
        case let .crashed(exitCode, terminationReason, stderrTail):
            let suffix = stderrTail.isEmpty ? "" : ": \(stderrTail)"
            return "clerk-worker exited unexpectedly (\(terminationReason), status \(exitCode))\(suffix)"
        }
    }
}

public actor WorkerProcessManager: WorkerClientProtocol {
    public enum MemoryMode: Sendable, Equatable {
        case lazyIdleExit(timeoutSeconds: TimeInterval)
        case alwaysResident
    }

    public static var defaultSocketPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Clerk/run/worker.sock").path
    }

    public static var defaultModelsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Clerk/models")
    }

    private let socketPath: String
    private let modelsDirectory: URL
    private let bundledModelsDirectory: URL?
    private let explicitExecutableURL: URL?
    private var externalSocketPath: String?
    private var memoryMode: MemoryMode
    private var process: Process?
    private var activeJobCount = 0
    private var idleShutdownTask: Task<Void, Never>?

    public init(
        socketPath: String = WorkerProcessManager.defaultSocketPath,
        modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory,
        bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory,
        executableURL: URL? = nil,
        externalSocketPath: String? = nil,
        memoryMode: MemoryMode = .lazyIdleExit(timeoutSeconds: 600)
    ) {
        self.socketPath = socketPath
        self.modelsDirectory = modelsDirectory
        self.bundledModelsDirectory = bundledModelsDirectory
        self.explicitExecutableURL = executableURL
        self.externalSocketPath = (externalSocketPath?.isEmpty == true) ? nil : externalSocketPath
        self.memoryMode = memoryMode
    }

    public func updateConfiguration(memoryMode: MemoryMode, externalSocketPath: String?) {
        self.memoryMode = memoryMode
        let normalized = (externalSocketPath?.isEmpty == true) ? nil : externalSocketPath
        self.externalSocketPath = normalized
    }

    public func health() async throws -> WorkerHealth {
        let client = try await ensureClient()
        return try await client.health()
    }

    public func capabilities() async throws -> WorkerCapabilities {
        let client = try await ensureClient()
        return try await client.capabilities()
    }

    public func modelStatus() async throws -> WorkerModelStatus {
        let client = try await ensureClient()
        return try await client.modelStatus()
    }

    public nonisolated func runJob(_ request: WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.beginJob()
                defer {
                    Task { await self.endJob() }
                }
                do {
                    let client = try await self.ensureClient()
                    var sawTerminalEvent = false
                    for try await event in client.runJob(request) {
                        switch event {
                        case .completed, .failed:
                            sawTerminalEvent = true
                        case .progress:
                            break
                        }
                        continuation.yield(event)
                    }
                    if !sawTerminalEvent {
                        try await self.throwIfWorkerCrashed()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func cancelJob(id: String) async throws {
        let client = try await ensureClient()
        try await client.cancelJob(id: id)
    }

    public func forceStop() async {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil

        if externalSocketPath != nil {
            let client = UnixSocketClient(socketPath: activeSocketPath)
            try? await client.shutdown()
            return
        }

        guard let proc = process, proc.isRunning else {
            process = nil
            return
        }

        let pid = proc.processIdentifier
        proc.terminate()

        let deadline = Date().addingTimeInterval(0.8)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if proc.isRunning {
            kill(pid, SIGKILL)
        }
        process = nil
    }

    public func unloadModels() async throws {
        let client = try await ensureClient()
        try await client.unloadModels()
    }

    public func shutdown() async throws {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil

        if externalSocketPath != nil {
            let client = UnixSocketClient(socketPath: activeSocketPath)
            try await client.shutdown()
            return
        }

        guard let proc = process, proc.isRunning else {
            process = nil
            return
        }

        let client = UnixSocketClient(socketPath: socketPath)
        try? await client.shutdown()

        let deadline = Date().addingTimeInterval(2.0)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if proc.isRunning {
            proc.terminate()
        }
        process = nil
    }

    private var activeSocketPath: String {
        externalSocketPath ?? socketPath
    }

    private var workerLogURL: URL {
        URL(fileURLWithPath: socketPath)
            .deletingLastPathComponent()
            .appendingPathComponent("worker.log")
    }

    private func throwIfWorkerCrashed() async throws {
        guard externalSocketPath == nil, let proc = process else { return }

        let deadline = Date().addingTimeInterval(0.25)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        guard !proc.isRunning else { return }
        process = nil

        let reasonText: String
        switch proc.terminationReason {
        case .exit: reasonText = "exit"
        case .uncaughtSignal: reasonText = "signal"
        @unknown default: reasonText = "unknown"
        }

        let tail = Self.readStderrTail(from: workerLogURL, maxBytes: 600)
        throw WorkerProcessError.crashed(
            exitCode: proc.terminationStatus,
            terminationReason: reasonText,
            stderrTail: tail
        )
    }

    private static func readStderrTail(from url: URL, maxBytes: Int) -> String {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return "" }
        let slice = data.count > maxBytes ? data.suffix(maxBytes) : data[...]
        return String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func beginJob() {
        activeJobCount += 1
        idleShutdownTask?.cancel()
        idleShutdownTask = nil
    }

    private func endJob() {
        activeJobCount = max(0, activeJobCount - 1)
        scheduleIdleShutdownIfNeeded()
    }

    private func scheduleIdleShutdownIfNeeded() {
        guard externalSocketPath == nil else { return }
        guard activeJobCount == 0 else { return }
        guard case let .lazyIdleExit(timeoutSeconds) = memoryMode, timeoutSeconds > 0 else { return }

        idleShutdownTask?.cancel()
        idleShutdownTask = Task { [weak self] in
            let nanos = UInt64(max(1.0, timeoutSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            await self.shutdownIfIdle()
        }
    }

    private func shutdownIfIdle() async {
        guard activeJobCount == 0 else { return }
        try? await shutdown()
    }

    private func ensureClient() async throws -> UnixSocketClient {
        if let externalSocketPath {
            return UnixSocketClient(socketPath: externalSocketPath)
        }

        let client = UnixSocketClient(socketPath: socketPath)
        if let proc = process, proc.isRunning {
            if (try? await client.health()) != nil {
                return client
            }
        }

        let execURL = try resolveExecutableURL()
        let runDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = execURL
        let idleTimeoutArg: String
        switch memoryMode {
        case let .lazyIdleExit(timeoutSeconds):
            idleTimeoutArg = String(Int(max(1, timeoutSeconds)))
        case .alwaysResident:
            idleTimeoutArg = "0"
        }
        var args = [
            "--socket", socketPath,
            "--idle-timeout", idleTimeoutArg,
            "--models-dir", modelsDirectory.path,
        ]
        if let bundledModelsDirectory,
           FileManager.default.fileExists(atPath: bundledModelsDirectory.path) {
            args.append(contentsOf: ["--bundled-models-dir", bundledModelsDirectory.path])
        }
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice

        var logHandle: FileHandle?
        if FileManager.default.createFile(atPath: workerLogURL.path, contents: nil),
           let handle = try? FileHandle(forWritingTo: workerLogURL) {
            proc.standardError = handle
            logHandle = handle
        } else {
            proc.standardError = FileHandle.nullDevice
        }

        do {
            try proc.run()
            try? logHandle?.close()
        } catch {
            try? logHandle?.close()
            throw WorkerProcessError.failedToStart(error.localizedDescription)
        }
        self.process = proc

        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            if !proc.isRunning {
                self.process = nil
                throw WorkerProcessError.failedToStart("Process exited with status \(proc.terminationStatus)")
            }
            if (try? await client.health()) != nil {
                return client
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        proc.terminate()
        self.process = nil
        throw WorkerProcessError.startupTimeout(socketPath: socketPath)
    }

    private func resolveExecutableURL() throws -> URL {
        var candidates: [URL] = []
        if let explicitExecutableURL {
            candidates.append(explicitExecutableURL)
        }
        let bundleHelper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/clerk-worker")
        candidates.append(bundleHelper)

        if let mainExec = Bundle.main.executableURL {
            candidates.append(mainExec.deletingLastPathComponent().appendingPathComponent("clerk-worker"))
        }

        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        throw WorkerProcessError.executableNotFound(searched: candidates.map(\.path))
    }
}
