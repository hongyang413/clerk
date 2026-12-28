import Darwin
import Foundation

// MARK: - Errors

public enum LocalAgentError: Error, LocalizedError, Sendable, Equatable {
    case binaryNotFound(provider: LocalAgentProvider)
    case notAuthenticated(provider: LocalAgentProvider, detail: String)
    case quotaExceeded(provider: LocalAgentProvider, detail: String)
    case timedOut(seconds: Int)
    case invalidOutput(detail: String)
    case processFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .binaryNotFound(provider):
            return "未检测到 \(provider.displayName) CLI，请先安装并在终端完成登录。"
        case let .notAuthenticated(provider, _):
            if provider == .codex {
                return "Codex (codex) 鉴权失败或未登录，请检查 `~/.codex` 配置或在终端运行 `codex login`；若 CLI 版本过旧，请先点击「更新」。"
            }
            return "\(provider.displayName) 未登录或凭证已失效，请在终端运行 `\(provider.loginCommand)` 完成登录。"
        case let .quotaExceeded(provider, _):
            return "\(provider.displayName) 当前额度已达上限，请稍后重试或切换为云端 API。"
        case let .timedOut(seconds):
            return "本地 Agent 执行超时（超过 \(seconds) 秒）。建议在「设置 → AI 总结」中降低思考级别、更换更轻量的模型或调大超时上限后重试。"
        case let .invalidOutput(detail):
            return "本地 Agent 返回结果格式异常：\(detail)"
        case let .processFailed(exitCode, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "本地 Agent 执行失败（退出码 \(exitCode)）。"
            }
            let snippet = String(trimmed.prefix(240))
            return "本地 Agent 执行失败（退出码 \(exitCode)）：\(snippet)"
        }
    }
}

// MARK: - Command Runner Abstraction

public struct LocalAgentCommandRequest: Sendable {
    public let executablePath: String
    public let arguments: [String]
    public let workingDirectoryURL: URL
    public let environment: [String: String]
    public let timeoutSeconds: Int

    public init(
        executablePath: String,
        arguments: [String],
        workingDirectoryURL: URL,
        environment: [String: String],
        timeoutSeconds: Int
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectoryURL = workingDirectoryURL
        self.environment = environment
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct LocalAgentCommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let durationMs: Int

    public init(exitCode: Int32, stdout: Data, stderr: Data, durationMs: Int) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.durationMs = durationMs
    }
}

public protocol LocalAgentCommandRunning: Sendable {
    func run(_ request: LocalAgentCommandRequest) async throws -> LocalAgentCommandResult
}

private final class LockedProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var didTimeOut = false
    private var wasTerminatedByUs = false

    func store(_ process: Process) {
        lock.lock()
        self.process = process
        let shouldTerminate = wasTerminatedByUs
        lock.unlock()
        if shouldTerminate {
            Self.terminate(process)
        }
    }

    func markTimedOutAndTerminate() {
        lock.lock()
        didTimeOut = true
        wasTerminatedByUs = true
        let active = process
        lock.unlock()
        if let active {
            Self.terminate(active)
        }
    }

    func markCancelledAndTerminate() {
        lock.lock()
        wasTerminatedByUs = true
        let active = process
        lock.unlock()
        if let active {
            Self.terminate(active)
        }
    }

    func clear() -> Bool {
        lock.lock()
        process = nil
        let timedOut = didTimeOut
        lock.unlock()
        return timedOut
    }

    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.8) {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    func set(_ data: Data) {
        lock.lock()
        value = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        let copy = value
        lock.unlock()
        return copy
    }
}

public final class FoundationProcessCommandRunner: LocalAgentCommandRunning, Sendable {
    public init() {}

    public func run(_ request: LocalAgentCommandRequest) async throws -> LocalAgentCommandResult {
        let box = LockedProcessBox()
        let startedAt = Date()
        let timeoutSeconds = max(1, request.timeoutSeconds)

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            box.markTimedOutAndTerminate()
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: request.executablePath)
                process.arguments = request.arguments
                process.currentDirectoryURL = request.workingDirectoryURL
                process.environment = request.environment
                process.standardInput = FileHandle.nullDevice

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdoutBox = LockedDataBox()
                let stderrBox = LockedDataBox()
                let drainGroup = DispatchGroup()

                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    drainGroup.leave()
                }

                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    drainGroup.leave()
                }

                process.terminationHandler = { finishedProcess in
                    drainGroup.notify(queue: .global(qos: .utility)) {
                        let timedOut = box.clear()
                        let durationMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1000.0).rounded()))
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else if timedOut {
                            continuation.resume(throwing: LocalAgentError.timedOut(seconds: timeoutSeconds))
                        } else {
                            continuation.resume(returning: LocalAgentCommandResult(
                                exitCode: finishedProcess.terminationStatus,
                                stdout: stdoutBox.get(),
                                stderr: stderrBox.get(),
                                durationMs: durationMs
                            ))
                        }
                    }
                }

                do {
                    try process.run()
                    box.store(process)
                } catch {
                    _ = box.clear()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            box.markCancelledAndTerminate()
        }
    }
}

// MARK: - Binary Detection

public struct LocalAgentDetection: Sendable, Equatable {
    public let executablePath: String?
    public let version: String?
    public let semanticVersion: String?
    public let isVersionOutdated: Bool

    public init(
        executablePath: String?,
        version: String?,
        semanticVersion: String? = nil,
        isVersionOutdated: Bool = false
    ) {
        self.executablePath = executablePath
        self.version = version
        self.semanticVersion = semanticVersion
        self.isVersionOutdated = isVersionOutdated
    }
}

public enum LocalAgentBinaryResolver {
    public static func preferredSearchDirectories(
        home: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) -> [String] {
        var dirs: [String] = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.gemini/antigravity/bin",
            "\(home)/.volta/bin",
            "\(home)/.asdf/shims",
            "\(home)/.fnm/current/bin",
            "\(home)/.nvm/current/bin",
        ]

        let nvmNodeRoot = "\(home)/.nvm/versions/node"
        if let entries = try? fileManager.contentsOfDirectory(atPath: nvmNodeRoot) {
            let sorted = entries
                .filter { !$0.hasPrefix(".") }
                .sorted { lhs, rhs in
                    compareSemverTuple(parseSemverTuple(lhs), parseSemverTuple(rhs)) == .orderedDescending
                }
            if let latest = sorted.first {
                dirs.append("\(nvmNodeRoot)/\(latest)/bin")
            }
        }
        return dirs
    }

    public static func resolveExecutable(
        named binaryName: String,
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        var candidates = preferredSearchDirectories(fileManager: fileManager).map { "\($0)/\(binaryName)" }
        if let pathEnv = environment["PATH"], !pathEnv.isEmpty {
            for dir in pathEnv.split(separator: ":") {
                let entry = String(dir).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty else { continue }
                candidates.append("\(entry)/\(binaryName)")
            }
        }

        var seen = Set<String>()
        for candidate in candidates {
            guard seen.insert(candidate).inserted else { continue }
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func resolveExecutablePath(
        for provider: LocalAgentProvider,
        customPath: String = "",
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expanded = (trimmedCustom as NSString).expandingTildeInPath
            return fileManager.isExecutableFile(atPath: expanded) ? expanded : nil
        }

        return resolveExecutable(
            named: provider.binaryName,
            fileManager: fileManager,
            environment: environment
        )
    }

    public static func enrichedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> [String: String] {
        var env = base
        let preferred = preferredSearchDirectories(fileManager: fileManager)
        let existing = (base["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var merged: [String] = []
        var seen = Set<String>()
        for dir in preferred + existing {
            if seen.insert(dir).inserted {
                merged.append(dir)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    public static func extractVersion(
        from stdout: String,
        stderr: String,
        provider: LocalAgentProvider
    ) -> (display: String?, semver: String?) {
        func nonWarningLines(from raw: String) -> [String] {
            raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { line in
                    guard !line.isEmpty else { return false }
                    return !line.lowercased().hasPrefix("warning:")
                }
        }

        let primaryLines = nonWarningLines(from: stdout)
        let lines = primaryLines.isEmpty ? nonWarningLines(from: stderr) : primaryLines
        guard !lines.isEmpty else {
            return (display: nil, semver: nil)
        }

        let pattern = #"\b\d+\.\d+\.\d+\b"#
        var firstSemver: String?
        var semverLine: String?
        var binaryLine: String?
        let lowerBinary = provider.binaryName.lowercased()

        for line in lines {
            if binaryLine == nil && line.lowercased().contains(lowerBinary) {
                binaryLine = line
            }
            if firstSemver == nil,
               let range = line.range(of: pattern, options: .regularExpression) {
                firstSemver = String(line[range])
                semverLine = line
            }
        }

        let display = semverLine ?? binaryLine ?? lines.first
        return (display: display, semver: firstSemver)
    }

    public static func isVersion(_ version: String, lessThan minimum: String) -> Bool {
        guard let lhs = parseSemverTuple(version),
              let rhs = parseSemverTuple(minimum) else {
            return false
        }
        return compareSemverTuple(lhs, rhs) == .orderedAscending
    }

    private static func parseSemverTuple(_ raw: String) -> (Int, Int, Int)? {
        guard let range = raw.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else {
            return nil
        }
        let parts = String(raw[range]).split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    private static func compareSemverTuple(_ lhs: (Int, Int, Int)?, _ rhs: (Int, Int, Int)?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (l?, r?):
            if l.0 != r.0 { return l.0 < r.0 ? .orderedAscending : .orderedDescending }
            if l.1 != r.1 { return l.1 < r.1 ? .orderedAscending : .orderedDescending }
            if l.2 != r.2 { return l.2 < r.2 ? .orderedAscending : .orderedDescending }
            return .orderedSame
        case (_?, nil):
            return .orderedDescending
        case (nil, _?):
            return .orderedAscending
        case (nil, nil):
            return .orderedSame
        }
    }

    public static func detect(
        provider: LocalAgentProvider,
        customPath: String = "",
        runner: any LocalAgentCommandRunning = FoundationProcessCommandRunner()
    ) async -> LocalAgentDetection {
        guard let executablePath = resolveExecutablePath(for: provider, customPath: customPath) else {
            return LocalAgentDetection(executablePath: nil, version: nil)
        }

        let workdir = FileManager.default.temporaryDirectory
        let request = LocalAgentCommandRequest(
            executablePath: executablePath,
            arguments: ["--version"],
            workingDirectoryURL: workdir,
            environment: enrichedEnvironment(),
            timeoutSeconds: 5
        )
        let extracted: (display: String?, semver: String?)
        if let result = try? await runner.run(request), result.exitCode == 0 {
            let stdoutText = String(data: result.stdout, encoding: .utf8) ?? ""
            let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
            extracted = extractVersion(from: stdoutText, stderr: stderrText, provider: provider)
        } else {
            extracted = (display: nil, semver: nil)
        }

        let isOutdated: Bool
        if let minVersion = provider.minimumRecommendedVersion,
           let semver = extracted.semver {
            isOutdated = isVersion(semver, lessThan: minVersion)
        } else {
            isOutdated = false
        }

        return LocalAgentDetection(
            executablePath: executablePath,
            version: extracted.display,
            semanticVersion: extracted.semver,
            isVersionOutdated: isOutdated
        )
    }

    // MARK: - Model Catalog Discovery

    public static func stripANSIEscapes(from raw: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#) else {
            return raw
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return regex.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: "")
    }

    public static func parseAntigravityModels(from rawOutput: String) -> [LocalAgentModelOption] {
        let cleaned = stripANSIEscapes(from: rawOutput)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        let suffixPairs: [(slugSuffix: String, effort: LocalAgentReasoningEffort, labelSuffix: String)] = [
            ("-xhigh", .xhigh, "(XHigh)"),
            ("-medium", .medium, "(Medium)"),
            ("-high", .high, "(High)"),
            ("-low", .low, "(Low)"),
            ("-max", .max, "(Max)"),
        ]

        var order: [String] = []
        var displayByBase: [String: String] = [:]
        var effortsByBase: [String: Set<LocalAgentReasoningEffort>] = [:]
        var variantsByBase: [String: [LocalAgentReasoningEffort: String]] = [:]

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.localizedCaseInsensitiveContains("fetching available models") {
                continue
            }

            let parts: [String]
            if line.contains("\t") {
                parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: true).map {
                    String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if let range = line.range(of: #"\s{2,}"#, options: .regularExpression) {
                let slug = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let label = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                parts = [slug, label]
            } else {
                continue
            }

            guard parts.count == 2 else { continue }
            let slug = parts[0]
            var displayName = parts[1]
            guard !slug.isEmpty, !slug.contains(" "), !displayName.isEmpty else { continue }

            var baseSlug = slug
            var matchedEffort: LocalAgentReasoningEffort?
            for pair in suffixPairs {
                if slug.hasSuffix(pair.slugSuffix) {
                    baseSlug = String(slug.dropLast(pair.slugSuffix.count))
                    matchedEffort = pair.effort
                    if displayName.lowercased().hasSuffix(pair.labelSuffix.lowercased()) {
                        displayName = String(displayName.dropLast(pair.labelSuffix.count))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    break
                }
            }

            if !order.contains(baseSlug) {
                order.append(baseSlug)
                displayByBase[baseSlug] = displayName
            }
            if let matchedEffort {
                effortsByBase[baseSlug, default: []].insert(matchedEffort)
                variantsByBase[baseSlug, default: [:]][matchedEffort] = slug
            }
        }

        var options: [LocalAgentModelOption] = order.map { baseSlug in
            let effortSet = effortsByBase[baseSlug] ?? []
            let sortedEfforts = LocalAgentReasoningEffort.canonicalOrder.filter { effortSet.contains($0) }
            let defaultEffort: LocalAgentReasoningEffort? = sortedEfforts.isEmpty
                ? nil
                : LocalAgentReasoningEffort.recommendedDefault(forSupportedEfforts: sortedEfforts)
            return LocalAgentModelOption(
                id: baseSlug,
                displayName: displayByBase[baseSlug] ?? baseSlug,
                supportedEfforts: sortedEfforts,
                defaultEffort: defaultEffort,
                effortVariantIDs: variantsByBase[baseSlug] ?? [:]
            )
        }

        if let heliumIndex = options.firstIndex(where: { $0.id == "gemini-helium" }), heliumIndex > 0 {
            let helium = options.remove(at: heliumIndex)
            options.insert(helium, at: 0)
        }
        return options
    }

    public static func parseCodexConfigDefaultModel(from tomlText: String) -> String? {
        for rawLine in tomlText.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            if trimmed.hasPrefix("[") {
                break
            }
            let uncommented = stripTOMLInlineComment(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIndex = uncommented.firstIndex(of: "=") else { continue }
            let key = String(uncommented[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard key == "model" else { continue }
            var value = String(uncommented[uncommented.index(after: eqIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if (value.hasPrefix("\"") && value.hasSuffix("\""))
                || (value.hasPrefix("'") && value.hasSuffix("'")),
               value.count >= 2 {
                value.removeFirst()
                value.removeLast()
            }
            let finalValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return finalValue.isEmpty ? nil : finalValue
        }
        return nil
    }

    private static func stripTOMLInlineComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if inDouble && ch == "\\" {
                result.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inDouble && !inSingle {
                break
            }
            result.append(ch)
        }
        return result
    }

    public static func parseCodexModels(
        from stdout: String,
        configTOMLText: String? = nil
    ) -> (models: [LocalAgentModelOption], cliDefaultModel: String?) {
        let cliDefaultModel = configTOMLText.flatMap { parseCodexConfigDefaultModel(from: $0) }
        guard let start = stdout.firstIndex(of: "{"),
              let end = stdout.lastIndex(of: "}"),
              start < end else {
            return (models: [], cliDefaultModel: cliDefaultModel)
        }
        let jsonSlice = String(stdout[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let catalog = try? JSONDecoder().decode(CodexDebugModelsPayload.self, from: data) else {
            return (models: [], cliDefaultModel: cliDefaultModel)
        }

        var options: [LocalAgentModelOption] = []
        var seen = Set<String>()
        for entry in catalog.models {
            let slug = entry.slug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slug.isEmpty else { continue }
            if let visibility = entry.visibility?.lowercased(), !visibility.isEmpty, visibility != "list" {
                continue
            }
            guard seen.insert(slug).inserted else { continue }
            let rawDisplay = entry.display_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = rawDisplay.isEmpty ? slug : rawDisplay

            var effortSet = Set<LocalAgentReasoningEffort>()
            for level in entry.supported_reasoning_levels ?? [] {
                if let rawEffort = level.effort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   let parsed = LocalAgentReasoningEffort(rawValue: rawEffort),
                   parsed != .cliDefault {
                    effortSet.insert(parsed)
                }
            }
            let sortedEfforts = LocalAgentReasoningEffort.canonicalOrder.filter { effortSet.contains($0) }
            let defaultEffort: LocalAgentReasoningEffort?
            if let rawDefault = entry.default_reasoning_level?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               let parsedDefault = LocalAgentReasoningEffort(rawValue: rawDefault),
               parsedDefault != .cliDefault,
               sortedEfforts.contains(parsedDefault) {
                defaultEffort = parsedDefault
            } else {
                defaultEffort = sortedEfforts.isEmpty
                    ? nil
                    : LocalAgentReasoningEffort.recommendedDefault(forSupportedEfforts: sortedEfforts)
            }

            options.append(LocalAgentModelOption(
                id: slug,
                displayName: displayName,
                supportedEfforts: sortedEfforts,
                defaultEffort: defaultEffort
            ))
        }
        return (models: options, cliDefaultModel: cliDefaultModel)
    }

    public static func fetchModelCatalog(
        provider: LocalAgentProvider,
        executablePath: String,
        runner: any LocalAgentCommandRunning = FoundationProcessCommandRunner(),
        codexConfigPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> LocalAgentModelCatalog {
        let workdir = FileManager.default.temporaryDirectory
        let env = enrichedEnvironment(base: environment)

        switch provider {
        case .antigravity:
            let request = LocalAgentCommandRequest(
                executablePath: executablePath,
                arguments: ["models"],
                workingDirectoryURL: workdir,
                environment: env,
                timeoutSeconds: 15
            )
            if let result = try? await runner.run(request), result.exitCode == 0 {
                let stdoutText = String(data: result.stdout, encoding: .utf8) ?? ""
                let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
                let combined = stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stderrText : stdoutText
                let parsed = parseAntigravityModels(from: combined)
                if !parsed.isEmpty {
                    return LocalAgentModelCatalog(
                        provider: .antigravity,
                        models: parsed,
                        cliDefaultModel: nil,
                        isFallback: false
                    )
                }
            }
            return LocalAgentModelCatalog(
                provider: .antigravity,
                models: provider.fallbackModelOptions,
                cliDefaultModel: nil,
                isFallback: true
            )

        case .codex:
            let resolvedConfigPath: String
            if let codexConfigPath, !codexConfigPath.isEmpty {
                resolvedConfigPath = codexConfigPath
            } else if let codexHome = environment["CODEX_HOME"], !codexHome.isEmpty {
                resolvedConfigPath = (codexHome as NSString).appendingPathComponent("config.toml")
            } else {
                resolvedConfigPath = "\(NSHomeDirectory())/.codex/config.toml"
            }
            let configTOMLText = try? String(contentsOfFile: resolvedConfigPath, encoding: .utf8)
            let cliDefault = configTOMLText.flatMap { parseCodexConfigDefaultModel(from: $0) }

            let request = LocalAgentCommandRequest(
                executablePath: executablePath,
                arguments: ["debug", "models"],
                workingDirectoryURL: workdir,
                environment: env,
                timeoutSeconds: 10
            )
            if let result = try? await runner.run(request), result.exitCode == 0 {
                let stdoutText = String(data: result.stdout, encoding: .utf8) ?? ""
                let parsed = parseCodexModels(from: stdoutText, configTOMLText: configTOMLText)
                if !parsed.models.isEmpty {
                    return LocalAgentModelCatalog(
                        provider: .codex,
                        models: parsed.models,
                        cliDefaultModel: parsed.cliDefaultModel,
                        isFallback: false
                    )
                }
            }

            if let cliDefault {
                return LocalAgentModelCatalog(
                    provider: .codex,
                    models: [
                        LocalAgentModelOption(
                            id: cliDefault,
                            displayName: cliDefault,
                            supportedEfforts: [.low, .medium, .high],
                            defaultEffort: .low
                        )
                    ],
                    cliDefaultModel: cliDefault,
                    isFallback: true
                )
            }
            return LocalAgentModelCatalog(
                provider: .codex,
                models: [],
                cliDefaultModel: nil,
                isFallback: true
            )
        }
    }
}

// MARK: - Local Agent PostProcessor

public final class LocalAgentPostProcessor: PostProcessor, Sendable {
    public let id = "local_agent"

    private let config: LocalAgentConfig
    private let archiveDirectoryURL: URL?
    private let summaryPrompt: String
    private let domainGlossary: [String]
    private let commandRunner: any LocalAgentCommandRunning
    private let resolvedExecutableOverride: String?

    private static let finalMergeGapSeconds: Double = 30.0
    private static let finalMergeMaxChars = 1_200

    public init(
        config: LocalAgentConfig,
        archiveDirectoryURL: URL? = nil,
        summaryPrompt: String = DefaultAIPrompts.summarySynthesisInstructions,
        domainGlossary: [String] = [],
        commandRunner: any LocalAgentCommandRunning = FoundationProcessCommandRunner(),
        resolvedExecutableOverride: String? = nil
    ) {
        self.config = config
        self.archiveDirectoryURL = archiveDirectoryURL
        let trimmedSummary = summaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summaryPrompt = trimmedSummary.isEmpty ? DefaultAIPrompts.summarySynthesisInstructions : trimmedSummary
        var seen = Set<String>()
        self.domainGlossary = domainGlossary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        self.commandRunner = commandRunner
        self.resolvedExecutableOverride = resolvedExecutableOverride
    }

    // MARK: - Antigravity Argument & Envelope Helpers

    public static func buildAntigravityArguments(
        prompt: String,
        schemaFilePath: String,
        config: LocalAgentConfig,
        timeoutSeconds: Int
    ) -> [String] {
        var args: [String] = [
            "-p", prompt,
            "--output-format", "json",
            "--json-schema", schemaFilePath,
            "--sandbox",
            "--print-timeout", "\(timeoutSeconds)s",
        ]
        if !config.allowMCPTools {
            args.append("--disable-slash-commands")
        }
        let effortSuffixes = ["-low", "-medium", "-high", "-xhigh", "-max"]
        let effectiveModel = config.effectiveModel
        if let effectiveModel {
            args.append(contentsOf: ["--model", effectiveModel])
        }
        if let effortValue = config.reasoningEffort.cliValue {
            let loweredModel = effectiveModel?.lowercased() ?? ""
            let isSuffixed = effortSuffixes.contains(where: { loweredModel.hasSuffix($0) })
            let isOrchestrator = loweredModel.contains("orchestrator")
            if !isSuffixed && !isOrchestrator {
                args.append(contentsOf: ["--effort", effortValue])
            }
        }
        return args
    }

    public static func decodeEnvelopePayload<T: Decodable>(
        from stdoutData: Data,
        as type: T.Type
    ) throws -> T {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(AntigravityEnvelope.self, from: stdoutData) else {
            let preview = String(data: stdoutData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(200) ?? "<non-utf8>"
            throw LocalAgentError.invalidOutput(detail: "无法解析 JSON 外层响应：\(preview)")
        }

        if let status = envelope.status?.uppercased(), !status.isEmpty, status != "SUCCESS" {
            throw LocalAgentError.invalidOutput(detail: "返回状态异常（\(status)）")
        }

        if let structured = envelope.structured_output {
            let payloadData = try JSONEncoder().encode(structured)
            return try decoder.decode(T.self, from: payloadData)
        }

        if let rawResponse = envelope.response?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawResponse.isEmpty {
            let cleaned = stripCodeFence(rawResponse)
            guard let responseData = cleaned.data(using: .utf8) else {
                throw LocalAgentError.invalidOutput(detail: "response 无法按 UTF-8 编码")
            }
            return try decoder.decode(T.self, from: responseData)
        }

        throw LocalAgentError.invalidOutput(detail: "缺少 structured_output 与 response 字段")
    }

    public static func classifyFailure(
        provider: LocalAgentProvider,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timeoutSeconds: Int? = nil
    ) -> LocalAgentError {
        let combined = "\(stderr)\n\(stdout)"
        let lowered = combined.lowercased()

        if (provider == .antigravity && exitCode == 3)
            || lowered.contains("print timeout")
            || lowered.contains("timed out") {
            let resolvedSeconds = timeoutSeconds ?? parseTimeoutSeconds(from: combined) ?? 600
            return .timedOut(seconds: resolvedSeconds)
        }

        let authSignals = [
            "401", "unauthorized", "not logged in", "unauthenticated",
            "sign in", "login required", "auth", "credential", "token expired",
            "agy login",
        ]
        if authSignals.contains(where: { lowered.contains($0) }) {
            return .notAuthenticated(provider: provider, detail: combined)
        }

        let quotaSignals = [
            "429", "quota", "rate limit", "resource_exhausted", "too many requests",
            "limit exceeded", "exhausted",
        ]
        if quotaSignals.contains(where: { lowered.contains($0) }) {
            return .quotaExceeded(provider: provider, detail: combined)
        }

        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            : stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .processFailed(exitCode: exitCode, stderr: message)
    }

    private static func parseTimeoutSeconds(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"after\s+(?:(\d+)m)?(?:(\d+)s)?"#, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else {
            return nil
        }
        let minutes = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? 0
        let seconds = Range(match.range(at: 2), in: text).flatMap { Int(text[$0]) } ?? 0
        let total = minutes * 60 + seconds
        return total > 0 ? total : nil
    }

    // MARK: - Codex Argument, Payload & Read-Only Archive Helpers

    public static func buildCodexArguments(
        prompt: String,
        schemaFilePath: String,
        outputFilePath: String,
        workingDirectoryPath: String,
        config: LocalAgentConfig
    ) -> [String] {
        var args: [String] = [
            "exec",
            "--ephemeral",
            "--skip-git-repo-check",
            "-s", "read-only",
            "-C", workingDirectoryPath,
            "--color", "never",
            "--output-schema", schemaFilePath,
            "-o", outputFilePath,
            "--web-search", "disabled",
            "--no-subagents",
            "--reasoning-summary", "none",
            "--verbosity", "low",
            "--no-read-memories",
        ]
        if let effectiveModel = config.effectiveModel {
            args.append(contentsOf: ["-m", effectiveModel])
        }
        if let effortValue = config.reasoningEffort.cliValue {
            args.append(contentsOf: ["--effort", effortValue])
        }
        args.append(prompt)
        return args
    }

    public static func decodeCodexPayload<T: Decodable>(
        outputFileURL: URL,
        stdoutData: Data,
        as type: T.Type
    ) throws -> T {
        let decoder = JSONDecoder()

        if let fileData = try? Data(contentsOf: outputFileURL),
           let fileText = String(data: fileData, encoding: .utf8) {
            let cleaned = stripCodeFence(fileText)
            if !cleaned.isEmpty,
               let payloadData = cleaned.data(using: .utf8),
               let decoded = try? decoder.decode(T.self, from: payloadData) {
                return decoded
            }
        }

        if let stdoutText = String(data: stdoutData, encoding: .utf8) {
            let cleaned = stripCodeFence(stdoutText)
            if !cleaned.isEmpty,
               let payloadData = cleaned.data(using: .utf8),
               let decoded = try? decoder.decode(T.self, from: payloadData) {
                return decoded
            }
            if let extracted = extractJSONObjectSubstring(from: stdoutText),
               let payloadData = extracted.data(using: .utf8),
               let decoded = try? decoder.decode(T.self, from: payloadData) {
                return decoded
            }
        }

        let filePreview = (try? String(contentsOf: outputFileURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(200) ?? ""
        let stdoutPreview = String(data: stdoutData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(200) ?? "<non-utf8>"
        let preview = filePreview.isEmpty ? String(stdoutPreview) : String(filePreview)
        throw LocalAgentError.invalidOutput(detail: "无法解析 Codex 输出 JSON：\(preview)")
    }

    public static func writeReadOnlyArchiveSnapshot(
        from archiveDirectoryURL: URL,
        to destinationURL: URL,
        maxFiles: Int = 12,
        maxTotalChars: Int = 9_000
    ) -> Bool {
        let fileManager = FileManager.default
        guard maxFiles > 0, maxTotalChars > 0,
              fileManager.fileExists(atPath: archiveDirectoryURL.path) else {
            return false
        }

        var mdFiles: [(url: URL, modified: Date)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .isHiddenKey]

        func collect(in dir: URL, depth: Int) {
            guard depth <= 2,
                  let entries = try? fileManager.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: Array(keys),
                      options: [.skipsHiddenFiles]
                  ) else {
                return
            }
            for entry in entries {
                guard let values = try? entry.resourceValues(forKeys: keys) else { continue }
                if values.isDirectory == true {
                    if entry.lastPathComponent == "_debug" {
                        continue
                    }
                    collect(in: entry, depth: depth + 1)
                } else if values.isRegularFile == true,
                          entry.pathExtension.lowercased() == "md" {
                    let filename = entry.lastPathComponent
                    if filename.contains("_对话实录") {
                        continue
                    }
                    mdFiles.append((url: entry, modified: values.contentModificationDate ?? .distantPast))
                }
            }
        }

        collect(in: archiveDirectoryURL, depth: 0)
        guard !mdFiles.isEmpty else { return false }

        mdFiles.sort { $0.modified > $1.modified }

        var sections: [String] = []
        var totalChars = 0
        let perFileLimit = 700

        for item in mdFiles.prefix(maxFiles) {
            guard totalChars < maxTotalChars else { break }
            guard let content = try? String(contentsOf: item.url, encoding: .utf8) else { continue }
            var trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let discussionRange = trimmed.range(of: "## 三、主题讨论精要") {
                trimmed = String(trimmed[..<discussionRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
            }

            let title = item.url.deletingPathExtension().lastPathComponent
            let remaining = maxTotalChars - totalChars
            let excerptLimit = min(perFileLimit, max(0, remaining - 32))
            guard excerptLimit > 0 else { break }
            let excerpt = String(trimmed.prefix(excerptLimit))
            let section = "## \(title)\n\(excerpt)"
            sections.append(section)
            totalChars += section.count
        }

        guard !sections.isEmpty else { return false }
        let snapshot = "# 历史纪要只读摘要副本\n\n" + sections.joined(separator: "\n\n---\n\n") + "\n"
        do {
            try snapshot.write(to: destinationURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Connection Test

    public func testConnection() async throws -> (version: String?, durationMs: Int) {
        guard let executablePath = resolveExecutable() else {
            throw LocalAgentError.binaryNotFound(provider: config.provider)
        }

        let detection = await LocalAgentBinaryResolver.detect(
            provider: config.provider,
            customPath: config.customBinaryPath,
            runner: commandRunner
        )

        let fileManager = FileManager.default
        let workdir = fileManager.temporaryDirectory
            .appendingPathComponent("clerk-agent-ping-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: workdir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workdir) }

        let pingSchema = """
        {"type":"object","properties":{"status":{"type":"string"}},"required":["status"],"additionalProperties":false}
        """
        let schemaURL = workdir.appendingPathComponent("ping_schema.json")
        try pingSchema.write(to: schemaURL, atomically: true, encoding: .utf8)

        let outputURL = workdir.appendingPathComponent("ping_out.json")
        let args: [String]
        switch config.provider {
        case .antigravity:
            var pingConfig = config
            pingConfig.allowArchiveReadAccess = false
            pingConfig.allowMCPTools = false
            args = Self.buildAntigravityArguments(
                prompt: "Reply with status ok.",
                schemaFilePath: schemaURL.path,
                config: pingConfig,
                timeoutSeconds: 30
            )
        case .codex:
            args = Self.buildCodexArguments(
                prompt: #"Reply with JSON {"status":"ok"}."#,
                schemaFilePath: schemaURL.path,
                outputFilePath: outputURL.path,
                workingDirectoryPath: workdir.path,
                config: config
            )
        }

        let request = LocalAgentCommandRequest(
            executablePath: executablePath,
            arguments: args,
            workingDirectoryURL: workdir,
            environment: LocalAgentBinaryResolver.enrichedEnvironment(),
            timeoutSeconds: 35
        )
        let result = try await commandRunner.run(request)
        if result.exitCode != 0 {
            let stdoutText = String(data: result.stdout, encoding: .utf8) ?? ""
            let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
            throw Self.classifyFailure(
                provider: config.provider,
                exitCode: result.exitCode,
                stdout: stdoutText,
                stderr: stderrText,
                timeoutSeconds: 30
            )
        }

        let pingPayload: PingResponse
        switch config.provider {
        case .antigravity:
            pingPayload = try Self.decodeEnvelopePayload(from: result.stdout, as: PingResponse.self)
        case .codex:
            pingPayload = try Self.decodeCodexPayload(
                outputFileURL: outputURL,
                stdoutData: result.stdout,
                as: PingResponse.self
            )
        }
        guard !pingPayload.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalAgentError.invalidOutput(detail: "连接测试返回空状态")
        }

        return (version: detection.version, durationMs: result.durationMs)
    }

    // MARK: - PostProcessor

    public func process(
        transcript: AlignedTranscript,
        context: RecordingContext
    ) async throws -> MeetingArtifact {
        guard !transcript.segments.isEmpty else {
            return MeetingArtifact(
                recordingID: context.recordingID,
                title: Self.fallbackTitle(context: context),
                sourceTitle: context.sourceTitle,
                category: .personalNote,
                recordedAt: context.recordedAt,
                duration: context.duration,
                summary: "无有效语音转写内容。",
                actionItems: [],
                decisions: [],
                keyTopics: [],
                cleanedTranscript: [],
                rawTranscript: []
            )
        }

        guard let executablePath = resolveExecutable() else {
            throw LocalAgentError.binaryNotFound(provider: config.provider)
        }

        let fileManager = FileManager.default
        let debugURL = Self.resolveDebugDirectoryURL(context.debugOutputDirectory)

        // Step 0: Deterministic pre-cleaning & compact speaker IDs
        let compressed = TranscriptCompressor.compress(transcript.segments)
        if let debugURL {
            try? fileManager.createDirectory(at: debugURL, withIntermediateDirectories: true)
            try? compressed.formatDebugLog().write(
                to: debugURL.appendingPathComponent("04_compressed_input.log"),
                atomically: true,
                encoding: .utf8
            )
        }

        let knownCompactIDs = Set(compressed.reverseSpeakerMap.keys).sorted(by: TranscriptCompressor.compactSpeakerSort)
        let indexedLines = compressed.segments.enumerated().map { idx, seg in
            "[\(idx) \(TranscriptCompressor.formatCompactTimestamp(seg.start)) \(seg.speaker)] \(seg.text)"
        }.joined(separator: "\n")

        let speakerStats = knownCompactIDs.map { sid -> String in
            let segs = compressed.segments.filter { $0.speaker == sid }
            let dur = Int(segs.reduce(0.0) { $0 + max(0, $1.end - $1.start) }.rounded())
            let chars = segs.reduce(0) { $0 + $1.text.count }
            return "- \(sid): \(segs.count) 段, 累计约 \(dur) 秒, 约 \(chars) 字"
        }.joined(separator: "\n")

        let workdir = fileManager.temporaryDirectory
            .appendingPathComponent("clerk-agent-\(context.recordingID)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: workdir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workdir) }

        let transcriptFileURL = workdir.appendingPathComponent("transcript_indexed.txt")
        try indexedLines.write(to: transcriptFileURL, atomically: true, encoding: .utf8)

        let schemaURL = workdir.appendingPathComponent("schema.json")
        try Self.summarySchemaJSON.write(to: schemaURL, atomically: true, encoding: .utf8)

        let outputFileURL = workdir.appendingPathComponent("output.json")
        var hasArchiveSnapshot = false
        if config.allowArchiveReadAccess,
           let archiveDirectoryURL {
            let snapshotURL = workdir.appendingPathComponent("archive_context.md")
            hasArchiveSnapshot = Self.writeReadOnlyArchiveSnapshot(
                from: archiveDirectoryURL,
                to: snapshotURL
            )
        }

        let prompt = buildPrompt(
            context: context,
            language: transcript.language,
            speakerStats: speakerStats,
            knownCompactIDs: knownCompactIDs,
            hasArchiveSnapshot: hasArchiveSnapshot
        )

        let clampedTimeout = max(60, min(1800, config.timeoutSeconds))
        let args: [String]
        switch config.provider {
        case .antigravity:
            args = Self.buildAntigravityArguments(
                prompt: prompt,
                schemaFilePath: schemaURL.path,
                config: config,
                timeoutSeconds: clampedTimeout
            )
        case .codex:
            args = Self.buildCodexArguments(
                prompt: prompt,
                schemaFilePath: schemaURL.path,
                outputFilePath: outputFileURL.path,
                workingDirectoryPath: workdir.path,
                config: config
            )
        }

        let request = LocalAgentCommandRequest(
            executablePath: executablePath,
            arguments: args,
            workingDirectoryURL: workdir,
            environment: LocalAgentBinaryResolver.enrichedEnvironment(),
            timeoutSeconds: clampedTimeout + 15
        )
        let result = try await commandRunner.run(request)
        let stdoutText = String(data: result.stdout, encoding: .utf8) ?? ""
        let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
        let outputFileText = (config.provider == .codex)
            ? (try? String(contentsOf: outputFileURL, encoding: .utf8))
            : nil

        if let debugURL {
            try? fileManager.createDirectory(at: debugURL, withIntermediateDirectories: true)
            let logText = Self.formatDebugLog(
                provider: config.provider,
                executablePath: executablePath,
                args: args,
                prompt: prompt,
                result: result,
                stdoutText: stdoutText,
                stderrText: stderrText,
                outputFileText: outputFileText
            )
            try? logText.write(
                to: debugURL.appendingPathComponent("05_local_agent_io.log"),
                atomically: true,
                encoding: .utf8
            )
        }

        if result.exitCode != 0 {
            throw Self.classifyFailure(
                provider: config.provider,
                exitCode: result.exitCode,
                stdout: stdoutText,
                stderr: stderrText,
                timeoutSeconds: clampedTimeout
            )
        }

        let payload: LocalAgentSummaryResponse
        switch config.provider {
        case .antigravity:
            payload = try Self.decodeEnvelopePayload(from: result.stdout, as: LocalAgentSummaryResponse.self)
        case .codex:
            payload = try Self.decodeCodexPayload(
                outputFileURL: outputFileURL,
                stdoutData: result.stdout,
                as: LocalAgentSummaryResponse.self
            )
        }
        return reconstructArtifact(
            payload: payload,
            compressed: compressed,
            knownCompactIDs: knownCompactIDs,
            rawTranscript: transcript.segments,
            context: context
        )
    }

    // MARK: - Deterministic Reconstruction

    private func reconstructArtifact(
        payload: LocalAgentSummaryResponse,
        compressed: CompressedTranscript,
        knownCompactIDs: [String],
        rawTranscript: [SpeakerSegment],
        context: RecordingContext
    ) -> MeetingArtifact {
        let protectedTerms = Set(domainGlossary)

        // 1. Apply globalReplacements (longest `from` first, respecting protected terms)
        var workingSegments = compressed.segments
        var dedupGlobal: [String: String] = [:]
        for item in payload.globalReplacements {
            let from = item.from.trimmingCharacters(in: .whitespacesAndNewlines)
            let to = item.to.trimmingCharacters(in: .whitespacesAndNewlines)
            guard from.count >= 2, !to.isEmpty, from != to else { continue }
            guard !protectedTerms.contains(from) else { continue }
            if dedupGlobal[from] == nil {
                dedupGlobal[from] = to
            }
        }

        let sortedRules = dedupGlobal.sorted { $0.key.count > $1.key.count }
        var globalHits = 0
        for (from, to) in sortedRules {
            for idx in workingSegments.indices {
                let parts = workingSegments[idx].text.components(separatedBy: from)
                if parts.count > 1 {
                    globalHits += parts.count - 1
                    workingSegments[idx] = CompressedSegment(
                        start: workingSegments[idx].start,
                        end: workingSegments[idx].end,
                        speaker: workingSegments[idx].speaker,
                        text: parts.joined(separator: to)
                    )
                }
            }
        }

        // 2. Build unified speaker profiles and display names
        var groupCanonicalName: [String: String] = [:]
        var groupMemberIDs: [String: [String]] = [:]
        var mappingBySpeaker: [String: LocalAgentSpeakerMapping] = [:]

        for mapping in payload.speakerMappings {
            let sid = mapping.speakerId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else { continue }
            let group = mapping.canonicalGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedGroup = group.isEmpty ? sid : group
            if groupCanonicalName[resolvedGroup] == nil {
                let inferred = mapping.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
                groupCanonicalName[resolvedGroup] = inferred.isEmpty ? resolvedGroup : inferred
            }
            groupMemberIDs[resolvedGroup, default: []].append(sid)
            mappingBySpeaker[sid] = LocalAgentSpeakerMapping(
                speakerId: sid,
                canonicalGroup: resolvedGroup,
                inferredName: groupCanonicalName[resolvedGroup] ?? sid,
                roleDescription: mapping.roleDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        var speakerProfiles: [SpeakerProfile] = []
        var speakerToGroup: [String: String] = [:]
        for sid in knownCompactIDs {
            if let mapped = mappingBySpeaker[sid] {
                speakerToGroup[sid] = mapped.canonicalGroup
                speakerProfiles.append(SpeakerProfile(
                    id: sid,
                    inferredName: groupCanonicalName[mapped.canonicalGroup] ?? mapped.inferredName,
                    roleDescription: mapped.roleDescription
                ))
            } else {
                speakerToGroup[sid] = sid
                groupCanonicalName[sid] = sid
                groupMemberIDs[sid, default: []].append(sid)
                speakerProfiles.append(SpeakerProfile(id: sid, inferredName: sid, roleDescription: ""))
            }
        }

        var groupDisplayName: [String: String] = [:]
        for (group, members) in groupMemberIDs {
            var seen = Set<String>()
            let uniqueMembers = members.filter { seen.insert($0).inserted }.sorted(by: TranscriptCompressor.compactSpeakerSort)
            let name = groupCanonicalName[group] ?? group
            if name == uniqueMembers.joined(separator: "/") {
                groupDisplayName[group] = name
            } else {
                groupDisplayName[group] = "\(name)（\(uniqueMembers.joined(separator: "/"))）"
            }
        }

        // 3. Deterministically coalesce adjacent segments with same canonical group
        var cleanedTranscript: [SpeakerSegment] = []
        var cleanedGroups: [String] = []
        for seg in workingSegments {
            let group = speakerToGroup[seg.speaker] ?? seg.speaker
            let label = groupDisplayName[group] ?? seg.speaker
            if let last = cleanedTranscript.last,
               cleanedGroups.last == group,
               (seg.start - last.end) <= Self.finalMergeGapSeconds,
               (last.text.count + seg.text.count) <= Self.finalMergeMaxChars {
                cleanedTranscript[cleanedTranscript.count - 1] = SpeakerSegment(
                    start: last.start,
                    end: max(last.end, seg.end),
                    speaker: label,
                    text: Self.joinSentences(last.text, seg.text)
                )
            } else {
                cleanedTranscript.append(SpeakerSegment(
                    start: seg.start,
                    end: max(seg.start, seg.end),
                    speaker: label,
                    text: seg.text
                ))
                cleanedGroups.append(group)
            }
        }

        let resolvedTitle = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = RecordingCategory(rawValue: payload.category.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .meeting
        let actionItems = payload.actionItems.compactMap { item -> ActionItem? in
            let desc = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !desc.isEmpty else { return nil }
            let owner = item.owner.trimmingCharacters(in: .whitespacesAndNewlines)
            let due = item.due.trimmingCharacters(in: .whitespacesAndNewlines)
            return ActionItem(
                description: desc,
                owner: owner.isEmpty ? nil : owner,
                due: due.isEmpty ? nil : due
            )
        }

        var notesParts: [String] = []
        let trimmedMergeNotes = payload.mergeNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMergeNotes.isEmpty {
            notesParts.append(trimmedMergeNotes)
        }
        if globalHits > 0 {
            notesParts.append("本地 Agent 纠错替换 \(globalHits) 处（\(sortedRules.count) 条全局规则）。")
        }

        let discussion = payload.discussionMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)

        return MeetingArtifact(
            recordingID: context.recordingID,
            title: resolvedTitle.isEmpty ? Self.fallbackTitle(context: context) : resolvedTitle,
            sourceTitle: context.sourceTitle,
            category: resolvedCategory,
            recordedAt: context.recordedAt,
            duration: context.duration,
            summary: payload.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            actionItems: actionItems,
            decisions: payload.decisions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            keyTopics: payload.keyTopics.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            speakerProfiles: speakerProfiles,
            organizedSections: [],
            summaryDiscussionMarkdown: discussion.isEmpty ? nil : discussion,
            correctionNotes: notesParts.isEmpty ? nil : notesParts.joined(separator: "\n"),
            cleanedTranscript: cleanedTranscript,
            rawTranscript: rawTranscript,
            hasAISummary: true
        )
    }

    // MARK: - Helpers

    private func resolveExecutable() -> String? {
        if let resolvedExecutableOverride, !resolvedExecutableOverride.isEmpty {
            return resolvedExecutableOverride
        }
        return LocalAgentBinaryResolver.resolveExecutablePath(
            for: config.provider,
            customPath: config.customBinaryPath
        )
    }

    private func buildPrompt(
        context: RecordingContext,
        language: String,
        speakerStats: String,
        knownCompactIDs: [String],
        hasArchiveSnapshot: Bool = false
    ) -> String {
        let glossaryBlock: String
        if domainGlossary.isEmpty {
            glossaryBlock = ""
        } else {
            glossaryBlock = """

            用户常用专有名词参考词表（遇到发音相近的明显误识别时优先校正为此词表，且严禁把这些标准词作为 `from` 替换）：
            \(domainGlossary.joined(separator: "、"))
            """
        }

        let archiveBlock: String
        if hasArchiveSnapshot {
            archiveBlock = "\n- 可选上下文：当前目录下已附带只读的 `archive_context.md`（近期历史纪要摘要索引），可在遇到陌生人名、项目代号或背景疑问时按需查阅（禁止修改任何文件，禁止扫描其他目录）。"
        } else {
            archiveBlock = ""
        }

        return """
        你是专业的中文语音转写校对与会议纪要专家。请按以下高效步骤阅读当前目录下的 `transcript_indexed.txt`（格式为 `[编号 MM:SS S0] 文本`），完成校对与总结：
        1. **通读全文**：完整阅读当前目录下的 `transcript_indexed.txt`（长文本可分段读取，确保不遗漏中后段细节）。
        2. **按需轻查**：若遇到陌生人名、项目代号或声纹存疑，可查阅当前目录下的只读 `archive_context.md`（若存在）或局部回查原文；**禁止扫描其他目录，禁止编写或反复运行 Shell/Python 脚本遍历目录或逐词统计频次**。
        3. **一次性结构化输出**：完成通读与必要核验后，直接按 JSON Schema 输出：
           - `globalReplacements`：ASR 高频专有名词/同音误识别全局替换规则（**严禁重抄全文**）。
           - `speakerMappings`：必须覆盖全部短编号（\(knownCompactIDs.joined(separator: "、"))）。若多个编号实为同一人，赋予相同的 `canonicalGroup`（如 `G1`）与相同的 `inferredName`；无法 100% 确定时加“（疑似）”。
           - 结构化会议纪要：`title`、`category`、`summary`、`keyTopics`、`decisions`、`actionItems`、`discussionMarkdown`。

        录音信息：
        - 原始标题：\(context.sourceTitle ?? "无")
        - 时长：\(Self.formatDuration(context.duration))
        - 语言：\(language)
        - 说话人统计：
        \(speakerStats)
        \(glossaryBlock)

        会议总结偏好与要求：
        \(summaryPrompt)

        约束规则：
        - 严格按 JSON Schema 输出所有必需字段；在当前 JSON Schema 下，`actionItems` 的 `owner` / `due` 必须为字符串，未提及统一填空字符串 `""`（覆盖上方要求中的 `null` 说明）。
        - 严禁虚构原文不存在的事实、数字、承诺或姓名；时间戳必须对应原文。\(archiveBlock)
        """
    }

    private static let summarySchemaJSON = """
    {
      "type": "object",
      "properties": {
        "globalReplacements": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "from": { "type": "string" },
              "to": { "type": "string" },
              "reason": { "type": "string" }
            },
            "required": ["from", "to", "reason"],
            "additionalProperties": false
          }
        },
        "speakerMappings": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "speakerId": { "type": "string" },
              "canonicalGroup": { "type": "string" },
              "inferredName": { "type": "string" },
              "roleDescription": { "type": "string" }
            },
            "required": ["speakerId", "canonicalGroup", "inferredName", "roleDescription"],
            "additionalProperties": false
          }
        },
        "mergeNotes": { "type": "string" },
        "title": { "type": "string" },
        "category": {
          "type": "string",
          "enum": ["personalNote", "oneOnOne", "meeting", "lecture"]
        },
        "summary": { "type": "string" },
        "keyTopics": {
          "type": "array",
          "items": { "type": "string" }
        },
        "decisions": {
          "type": "array",
          "items": { "type": "string" }
        },
        "actionItems": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "description": { "type": "string" },
              "owner": { "type": "string" },
              "due": { "type": "string" }
            },
            "required": ["description", "owner", "due"],
            "additionalProperties": false
          }
        },
        "discussionMarkdown": { "type": "string" }
      },
      "required": [
        "globalReplacements",
        "speakerMappings",
        "mergeNotes",
        "title",
        "category",
        "summary",
        "keyTopics",
        "decisions",
        "actionItems",
        "discussionMarkdown"
      ],
      "additionalProperties": false
    }
    """

    private static func stripCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: "\n")
        if !lines.isEmpty { lines.removeFirst() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractJSONObjectSubstring(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        return String(text[start...end])
    }

    private static func joinSentences(_ lhs: String, _ rhs: String) -> String {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if let last = a.last, "。！？；：、，.!?;:".contains(last) {
            return "\(a)\(b)"
        }
        return "\(a)。\(b)"
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return "\(h)小时\(m)分\(s)秒"
        }
        if m > 0 {
            return "\(m)分\(s)秒"
        }
        return "\(s)秒"
    }

    private static func fallbackTitle(context: RecordingContext) -> String {
        if let sourceTitle = context.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            return sourceTitle
        }
        return "Untitled"
    }

    private static func resolveDebugDirectoryURL(_ rawPath: String?) -> URL? {
        guard let trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }

    private static func formatDebugLog(
        provider: LocalAgentProvider,
        executablePath: String,
        args: [String],
        prompt: String,
        result: LocalAgentCommandResult,
        stdoutText: String,
        stderrText: String,
        outputFileText: String? = nil
    ) -> String {
        var sections = [
            "=== 05 本地 Agent 执行日志 ===",
            "Provider: \(provider.displayName)",
            "Executable: \(executablePath)",
            "Args: \(args.joined(separator: " "))",
            "Exit Code: \(result.exitCode)",
            "Duration: \(result.durationMs) ms",
            "",
            "--- PROMPT ---",
            prompt,
            "",
            "--- STDOUT ---",
            stdoutText,
            "",
            "--- STDERR ---",
            stderrText,
        ]
        if let outputFileText {
            sections.append("")
            sections.append("--- OUTPUT FILE ---")
            sections.append(outputFileText)
        }
        return sections.joined(separator: "\n")
    }
}

// MARK: - Wire Models

private struct CodexDebugModelsPayload: Decodable {
    let models: [CodexDebugModelEntry]
}

private struct CodexDebugModelEntry: Decodable {
    let slug: String
    let display_name: String?
    let visibility: String?
    let default_reasoning_level: String?
    let supported_reasoning_levels: [CodexDebugReasoningLevel]?
}

private struct CodexDebugReasoningLevel: Decodable {
    let effort: String?
}

private struct AntigravityEnvelope: Decodable {
    let status: String?
    let response: String?
    let structured_output: AnySendable?
}

private struct PingResponse: Decodable {
    let status: String
}

private struct LocalAgentGlobalReplacement: Decodable {
    let from: String
    let to: String
    let reason: String
}

private struct LocalAgentSpeakerMapping: Decodable {
    let speakerId: String
    let canonicalGroup: String
    let inferredName: String
    let roleDescription: String
}

private struct LocalAgentActionItem: Decodable {
    let description: String
    let owner: String
    let due: String
}

private struct LocalAgentSummaryResponse: Decodable {
    let globalReplacements: [LocalAgentGlobalReplacement]
    let speakerMappings: [LocalAgentSpeakerMapping]
    let mergeNotes: String
    let title: String
    let category: String
    let summary: String
    let keyTopics: [String]
    let decisions: [String]
    let actionItems: [LocalAgentActionItem]
    let discussionMarkdown: String
}
