import ClerkCore
import ClerkWorkerKit
import Darwin
import Foundation

private struct CLIOptions {
    var socketPath: String = WorkerProcessManager.defaultSocketPath
    var idleTimeoutSeconds: TimeInterval = 600
    var modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory
    var bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory

    static func parse(_ arguments: [String]) -> CLIOptions {
        var opts = CLIOptions()
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            switch arg {
            case "--socket":
                if idx + 1 < arguments.count {
                    opts.socketPath = arguments[idx + 1]
                    idx += 2
                } else {
                    idx += 1
                }
            case "--idle-timeout":
                if idx + 1 < arguments.count, let val = TimeInterval(arguments[idx + 1]) {
                    opts.idleTimeoutSeconds = max(0, val)
                    idx += 2
                } else {
                    idx += 1
                }
            case "--models-dir":
                if idx + 1 < arguments.count {
                    opts.modelsDirectory = URL(fileURLWithPath: arguments[idx + 1], isDirectory: true)
                    idx += 2
                } else {
                    idx += 1
                }
            case "--bundled-models-dir":
                if idx + 1 < arguments.count {
                    opts.bundledModelsDirectory = URL(fileURLWithPath: arguments[idx + 1], isDirectory: true)
                    idx += 2
                } else {
                    idx += 1
                }
            default:
                idx += 1
            }
        }
        return opts
    }
}

@main
struct ClerkWorkerCLI {
    static func main() async {
        let options = CLIOptions.parse(CommandLine.arguments)
        let service = WorkerService(
            modelsDirectory: options.modelsDirectory,
            bundledModelsDirectory: options.bundledModelsDirectory
        )

        let shutdownSemaphore = DispatchSemaphore(value: 0)
        let triggerShutdown: @Sendable () -> Void = {
            shutdownSemaphore.signal()
        }

        let server = UnixSocketServer(
            socketPath: options.socketPath,
            handlers: service.makeHandlers(onShutdown: triggerShutdown)
        )

        do {
            try server.start()
        } catch {
            fputs("clerk-worker failed to bind socket \(options.socketPath): \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }

        // Ignore default SIGTERM/SIGINT so DispatchSource can handle graceful shutdown.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        sigTermSource.setEventHandler { triggerShutdown() }
        sigTermSource.resume()

        let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        sigIntSource.setEventHandler { triggerShutdown() }
        sigIntSource.resume()

        var idleWatchTask: Task<Void, Never>?
        if options.idleTimeoutSeconds > 0 {
            let timeout = options.idleTimeoutSeconds
            idleWatchTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    let idle = await service.idleSeconds()
                    if idle >= timeout {
                        triggerShutdown()
                        break
                    }
                }
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                shutdownSemaphore.wait()
                continuation.resume()
            }
        }

        idleWatchTask?.cancel()
        sigTermSource.cancel()
        sigIntSource.cancel()
        await service.unloadModels()
        server.stop()
    }
}
