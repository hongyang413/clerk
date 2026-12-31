import Foundation
import Testing
@testable import ClerkCore

private final class MockLocalAgentCommandRunner: LocalAgentCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedRequests: [LocalAgentCommandRequest] = []
    private let handler: @Sendable (LocalAgentCommandRequest) throws -> LocalAgentCommandResult

    init(handler: @escaping @Sendable (LocalAgentCommandRequest) throws -> LocalAgentCommandResult) {
        self.handler = handler
    }

    var requests: [LocalAgentCommandRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    func run(_ request: LocalAgentCommandRequest) async throws -> LocalAgentCommandResult {
        lock.withLock {
            recordedRequests.append(request)
        }
        return try handler(request)
    }
}

@Suite("Integrations: LocalAgentPostProcessor")
struct LocalAgentPostProcessorTests {
    @Test("buildAntigravityArguments enforces sandbox, omits add-dir, and passes model/effort flags")
    func antigravityArgumentConstruction() throws {
        let defaultConfig = LocalAgentConfig()
        let defaultArgs = LocalAgentPostProcessor.buildAntigravityArguments(
            prompt: "test prompt",
            schemaFilePath: "/tmp/schema.json",
            config: defaultConfig,
            timeoutSeconds: 600
        )
        #expect(defaultArgs.contains("-p"))
        #expect(defaultArgs.contains("--output-format"))
        #expect(defaultArgs.contains("json"))
        #expect(defaultArgs.contains("--json-schema"))
        #expect(defaultArgs.contains("/tmp/schema.json"))
        #expect(defaultArgs.contains("--sandbox"))
        #expect(defaultArgs.contains("--print-timeout"))
        #expect(defaultArgs.contains("600s"))
        #expect(defaultArgs.contains("--disable-slash-commands"))
        #expect(!defaultArgs.contains("--add-dir"))
        #expect(defaultArgs.contains("--model"))
        #expect(defaultArgs.contains("gemini-helium"))
        #expect(defaultArgs.contains("--effort"))
        #expect(defaultArgs.contains("medium"))

        let followDefaultConfig = LocalAgentConfig(
            followCLIDefaultModel: true,
            reasoningEffort: .cliDefault
        )
        let followDefaultArgs = LocalAgentPostProcessor.buildAntigravityArguments(
            prompt: "test prompt",
            schemaFilePath: "/tmp/schema.json",
            config: followDefaultConfig,
            timeoutSeconds: 600
        )
        #expect(!followDefaultArgs.contains("--model"))
        #expect(!followDefaultArgs.contains("--effort"))

        let suffixedModelConfig = LocalAgentConfig(
            model: "gemini-helium-low",
            reasoningEffort: .high
        )
        let suffixedArgs = LocalAgentPostProcessor.buildAntigravityArguments(
            prompt: "test prompt",
            schemaFilePath: "/tmp/schema.json",
            config: suffixedModelConfig,
            timeoutSeconds: 600
        )
        #expect(suffixedArgs.contains("gemini-helium-low"))
        #expect(!suffixedArgs.contains("--effort"))

        let orchestratorConfig = LocalAgentConfig(
            model: "gemini-pro-orchestrator-neon",
            reasoningEffort: .medium
        )
        let orchestratorArgs = LocalAgentPostProcessor.buildAntigravityArguments(
            prompt: "test prompt",
            schemaFilePath: "/tmp/schema.json",
            config: orchestratorConfig,
            timeoutSeconds: 600
        )
        #expect(orchestratorArgs.contains("gemini-pro-orchestrator-neon"))
        #expect(!orchestratorArgs.contains("--effort"))

        let extendedConfig = LocalAgentConfig(
            model: "gemini-4-hydrogen",
            reasoningEffort: .low,
            allowArchiveReadAccess: true,
            allowMCPTools: true,
            timeoutSeconds: 900
        )
        let extendedArgs = LocalAgentPostProcessor.buildAntigravityArguments(
            prompt: "test prompt",
            schemaFilePath: "/tmp/schema.json",
            config: extendedConfig,
            timeoutSeconds: 900
        )
        #expect(!extendedArgs.contains("--disable-slash-commands"))
        #expect(!extendedArgs.contains("--add-dir"))
        #expect(extendedArgs.contains("--model"))
        #expect(extendedArgs.contains("gemini-4-hydrogen"))
        #expect(extendedArgs.contains("--effort"))
        #expect(extendedArgs.contains("low"))
        #expect(extendedArgs.contains("900s"))
    }

    @Test("decodeEnvelopePayload prefers structured_output and falls back to response")
    func envelopeDecoding() throws {
        struct Sample: Decodable, Equatable { let status: String }

        let structuredJSON = """
        {
          "status": "SUCCESS",
          "response": "{\\"status\\":\\"from_response\\"}",
          "structured_output": {"status": "from_structured"}
        }
        """
        let fromStructured = try LocalAgentPostProcessor.decodeEnvelopePayload(
            from: Data(structuredJSON.utf8),
            as: Sample.self
        )
        #expect(fromStructured == Sample(status: "from_structured"))

        let fallbackJSON = """
        {
          "status": "SUCCESS",
          "response": "```json\\n{\\"status\\":\\"from_response\\"}\\n```"
        }
        """
        let fromFallback = try LocalAgentPostProcessor.decodeEnvelopePayload(
            from: Data(fallbackJSON.utf8),
            as: Sample.self
        )
        #expect(fromFallback == Sample(status: "from_response"))
    }

    @Test("process reconstructs cleaned transcript with glossary protection and speaker unification")
    func processReconstructsArtifactDeterministically() async throws {
        let agentResponse = """
        {
          "status": "SUCCESS",
          "structured_output": {
            "globalReplacements": [
              {"from": "克勒克", "to": "Clerk", "reason": "product name"},
              {"from": "Qwen", "to": "WRONG", "reason": "should be rejected as protected"}
            ],
            "speakerMappings": [
              {"speakerId": "S0", "canonicalGroup": "G1", "inferredName": "张总", "roleDescription": "主持人"},
              {"speakerId": "S1", "canonicalGroup": "G2", "inferredName": "小李", "roleDescription": "前端"},
              {"speakerId": "S2", "canonicalGroup": "G1", "inferredName": "张总", "roleDescription": "同一人"}
            ],
            "mergeNotes": "S0 与 S2 声纹合并为张总。",
            "title": "Clerk v1.0.3 评审",
            "category": "meeting",
            "summary": "1. 对齐了本地 Agent 接入方案。\\n2. 确认先上线 Antigravity。",
            "keyTopics": ["本地 Agent", "全局 Tips"],
            "decisions": ["仅上线已实测通过的 agy"],
            "actionItems": [
              {"description": "完成全局 Tips 组件", "owner": "小李", "due": "本周五"},
              {"description": "观察额度消耗", "owner": "", "due": ""}
            ],
            "discussionMarkdown": "### 1. 方案评审 [00:00 - 00:30]\\n- 确认先支持 agy。"
          }
        }
        """

        let runner = MockLocalAgentCommandRunner { _ in
            LocalAgentCommandResult(
                exitCode: 0,
                stdout: Data(agentResponse.utf8),
                stderr: Data(),
                durationMs: 1200
            )
        }

        let processor = LocalAgentPostProcessor(
            config: LocalAgentConfig(),
            domainGlossary: ["Qwen"],
            commandRunner: runner,
            resolvedExecutableOverride: "/mock/bin/agy"
        )

        let transcript = AlignedTranscript(
            audio: "test.wav",
            duration: 30,
            language: "zh",
            segments: [
                SpeakerSegment(start: 0, end: 5, speaker: "SPEAKER_00", text: "今天评审克勒克和 Qwen 方案。"),
                SpeakerSegment(start: 6, end: 12, speaker: "SPEAKER_02", text: "补充一句，我们要保持克制。"),
                SpeakerSegment(start: 14, end: 20, speaker: "SPEAKER_01", text: "明白，本周五前交付。"),
            ]
        )
        let context = RecordingContext(
            recordingID: "rec-local-agent-1",
            sourceTitle: "评审录音",
            recordedAt: Date(timeIntervalSince1970: 1_735_000_000),
            duration: 30,
            sourceID: "src-1"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)
        #expect(artifact.hasAISummary == true)
        #expect(artifact.title == "Clerk v1.0.3 评审")
        #expect(artifact.category == .meeting)
        #expect(artifact.actionItems.count == 2)
        #expect(artifact.actionItems[0].owner == "小李")
        #expect(artifact.actionItems[0].due == "本周五")
        #expect(artifact.actionItems[1].owner == nil)
        #expect(artifact.actionItems[1].due == nil)

        // S0 and S2 merged into G1 ("张总（S0/S2）"), gap <= 30s coalesced into 1 turn
        #expect(artifact.cleanedTranscript.count == 2)
        #expect(artifact.cleanedTranscript[0].speaker == "张总（S0/S2）")
        #expect(artifact.cleanedTranscript[0].start == 0)
        #expect(artifact.cleanedTranscript[0].end == 12)
        #expect(artifact.cleanedTranscript[0].text.contains("Clerk"))
        #expect(artifact.cleanedTranscript[0].text.contains("Qwen"))
        #expect(!artifact.cleanedTranscript[0].text.contains("WRONG"))
        #expect(artifact.cleanedTranscript[1].speaker == "小李（S1）")
        #expect(artifact.correctionNotes?.contains("S0 与 S2") == true)
    }

    @Test("process sanitizes leaked speaker IDs in summary and meta-inference notes in roleDescription while keeping raw IDs in profiles and transcript")
    func processSanitizesSummaryAndRoleDescription() async throws {
        let agentResponse = """
        {
          "status": "SUCCESS",
          "structured_output": {
            "globalReplacements": [],
            "speakerMappings": [
              {"speakerId": "S0", "canonicalGroup": "G1", "inferredName": "老林", "roleDescription": "核心项目负责人（S3在第68段直接称呼“老林”，对照参考词表确认）。把控全切边界。"},
              {"speakerId": "S1", "canonicalGroup": "G2", "inferredName": "研发代表A", "roleDescription": "参与评审（负责核心后端模块）。"},
              {"speakerId": "S2", "canonicalGroup": "G1", "inferredName": "老林", "roleDescription": "同一人（声纹漂移误拆）"}
            ],
            "mergeNotes": "S0 与 S2 声纹合并为老林。",
            "title": "迁移评审",
            "category": "meeting",
            "summary": "1. S0/S2要求先梳理方案。\\n2. S1反馈接口风险，AWS S3 存储桶保持不变。",
            "keyTopics": ["迁移"],
            "decisions": ["老林（S0）拍板延后上线"],
            "actionItems": [
              {"description": "S1整理接口清单", "owner": "研发代表A（S1等）", "due": "周五"}
            ],
            "discussionMarkdown": "### 1. 方案讨论 [00:00 - 00:30]\\n- S0强调边界，S1提出需要调整。"
          }
        }
        """

        let runner = MockLocalAgentCommandRunner { _ in
            LocalAgentCommandResult(
                exitCode: 0,
                stdout: Data(agentResponse.utf8),
                stderr: Data(),
                durationMs: 900
            )
        }
        let processor = LocalAgentPostProcessor(
            config: LocalAgentConfig(),
            commandRunner: runner,
            resolvedExecutableOverride: "/mock/bin/agy"
        )
        let transcript = AlignedTranscript(
            audio: "test.wav",
            duration: 30,
            language: "zh",
            segments: [
                SpeakerSegment(start: 0, end: 5, speaker: "SPEAKER_00", text: "先梳理方案。"),
                SpeakerSegment(start: 6, end: 12, speaker: "SPEAKER_02", text: "AWS S3 不动。"),
                SpeakerSegment(start: 14, end: 20, speaker: "SPEAKER_01", text: "我来整理清单。"),
            ]
        )
        let context = RecordingContext(
            recordingID: "rec-sanitize-1",
            sourceTitle: "评审录音",
            recordedAt: Date(timeIntervalSince1970: 1_735_000_000),
            duration: 30,
            sourceID: "src-1"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)

        // Summary body & owner sanitized
        #expect(!artifact.summary.contains("S0"))
        #expect(!artifact.summary.contains("S1"))
        #expect(!artifact.summary.contains("S2"))
        #expect(artifact.summary.contains("老林要求先梳理方案"))
        #expect(artifact.summary.contains("研发代表A反馈接口风险"))
        #expect(artifact.summary.contains("AWS S3 存储桶"))
        #expect(artifact.decisions == ["老林拍板延后上线"])
        #expect(artifact.actionItems[0].description == "研发代表A整理接口清单")
        #expect(artifact.actionItems[0].owner == "研发代表A")
        #expect(artifact.summaryDiscussionMarkdown?.contains("老林强调边界") == true)
        #expect(artifact.summaryDiscussionMarkdown?.contains("研发代表A提出需要调整") == true)
        #expect(artifact.summaryDiscussionMarkdown?.contains("S0") == false)
        #expect(artifact.summaryDiscussionMarkdown?.contains("S1") == false)

        // roleDescription stripped of meta-inference, normal business note preserved
        let s0Profile = artifact.speakerProfiles.first { $0.id == "S0" }
        let s1Profile = artifact.speakerProfiles.first { $0.id == "S1" }
        #expect(s0Profile?.roleDescription.contains("第68段") == false)
        #expect(s0Profile?.roleDescription.contains("参考词表") == false)
        #expect(s0Profile?.roleDescription.contains("核心项目负责人") == true)
        #expect(s1Profile?.roleDescription.contains("（负责核心后端模块）") == true)

        // Raw IDs preserved in speakerProfiles & cleanedTranscript
        #expect(artifact.speakerProfiles.map(\.id) == ["S0", "S1", "S2"])
        #expect(artifact.cleanedTranscript[0].speaker == "老林（S0/S2）")
        #expect(artifact.cleanedTranscript[1].speaker == "研发代表A（S1）")
        #expect(artifact.correctionNotes?.contains("S0 与 S2") == true)
    }

    @Test("classifyFailure maps auth, quota, and generic errors cleanly")
    func failureClassification() {
        let authErr = LocalAgentPostProcessor.classifyFailure(
            provider: .antigravity,
            exitCode: 1,
            stdout: "",
            stderr: "Error: 401 Unauthorized, please sign in"
        )
        if case .notAuthenticated(let provider, _) = authErr {
            #expect(provider == .antigravity)
        } else {
            Issue.record("Expected notAuthenticated, got \(authErr)")
        }

        let quotaErr = LocalAgentPostProcessor.classifyFailure(
            provider: .antigravity,
            exitCode: 1,
            stdout: "",
            stderr: "RESOURCE_EXHAUSTED: quota limit exceeded"
        )
        if case .quotaExceeded(let provider, _) = quotaErr {
            #expect(provider == .antigravity)
        } else {
            Issue.record("Expected quotaExceeded, got \(quotaErr)")
        }

        let genericErr = LocalAgentPostProcessor.classifyFailure(
            provider: .antigravity,
            exitCode: 2,
            stdout: "",
            stderr: "unexpected crash"
        )
        if case .processFailed(let code, let stderr) = genericErr {
            #expect(code == 2)
            #expect(stderr.contains("unexpected crash"))
        } else {
            Issue.record("Expected processFailed, got \(genericErr)")
        }

        let timeoutErr = LocalAgentPostProcessor.classifyFailure(
            provider: .antigravity,
            exitCode: 3,
            stdout: "",
            stderr: "[agy] print timeout after 5m0s with turn in progress; returning partial output",
            timeoutSeconds: 300
        )
        if case .timedOut(let seconds) = timeoutErr {
            #expect(seconds == 300)
        } else {
            Issue.record("Expected timedOut(300), got \(timeoutErr)")
        }
    }

    @Test("testConnection succeeds and fails via mock command runner")
    func testConnectionPaths() async throws {
        let successRunner = MockLocalAgentCommandRunner { req in
            if req.arguments == ["--version"] {
                return LocalAgentCommandResult(exitCode: 0, stdout: Data("1.6.4\n".utf8), stderr: Data(), durationMs: 50)
            }
            let body = #"{"status":"SUCCESS","structured_output":{"status":"ok"}}"#
            return LocalAgentCommandResult(exitCode: 0, stdout: Data(body.utf8), stderr: Data(), durationMs: 420)
        }
        let okProcessor = LocalAgentPostProcessor(
            config: LocalAgentConfig(),
            commandRunner: successRunner,
            resolvedExecutableOverride: "/mock/bin/agy"
        )
        let outcome = try await okProcessor.testConnection()
        #expect(outcome.durationMs == 420)

        let failRunner = MockLocalAgentCommandRunner { req in
            if req.arguments == ["--version"] {
                return LocalAgentCommandResult(exitCode: 0, stdout: Data("1.6.4\n".utf8), stderr: Data(), durationMs: 50)
            }
            return LocalAgentCommandResult(exitCode: 1, stdout: Data(), stderr: Data("not logged in".utf8), durationMs: 120)
        }
        let failProcessor = LocalAgentPostProcessor(
            config: LocalAgentConfig(),
            commandRunner: failRunner,
            resolvedExecutableOverride: "/mock/bin/agy"
        )
        await #expect(throws: LocalAgentError.self) {
            _ = try await failProcessor.testConnection()
        }

        let missingProcessor = LocalAgentPostProcessor(
            config: LocalAgentConfig(customBinaryPath: "/nonexistent/path/to/agy"),
            commandRunner: successRunner
        )
        await #expect(throws: LocalAgentError.self) {
            _ = try await missingProcessor.testConnection()
        }
    }

    @Test("buildCodexArguments enforces read-only sandbox and excludes writable add-dir or trust flags")
    func codexArgumentConstruction() {
        let defaultArgs = LocalAgentPostProcessor.buildCodexArguments(
            prompt: "summarize",
            schemaFilePath: "/tmp/schema.json",
            outputFilePath: "/tmp/out.json",
            workingDirectoryPath: "/tmp/work",
            config: LocalAgentConfig(provider: .codex)
        )
        #expect(defaultArgs.first == "exec")
        #expect(defaultArgs.contains("--ephemeral"))
        #expect(defaultArgs.contains("--skip-git-repo-check"))
        #expect(defaultArgs.contains("-s"))
        #expect(defaultArgs.contains("read-only"))
        #expect(defaultArgs.contains("-C"))
        #expect(defaultArgs.contains("/tmp/work"))
        #expect(defaultArgs.contains("--color"))
        #expect(defaultArgs.contains("never"))
        #expect(defaultArgs.contains("--output-schema"))
        #expect(defaultArgs.contains("/tmp/schema.json"))
        #expect(defaultArgs.contains("-o"))
        #expect(defaultArgs.contains("/tmp/out.json"))
        #expect(defaultArgs.contains("--web-search"))
        #expect(defaultArgs.contains("disabled"))
        #expect(defaultArgs.contains("--no-subagents"))
        #expect(defaultArgs.contains("--reasoning-summary"))
        #expect(defaultArgs.contains("none"))
        #expect(defaultArgs.contains("--verbosity"))
        #expect(defaultArgs.contains("low"))
        #expect(defaultArgs.contains("--no-read-memories"))
        #expect(defaultArgs.contains("--effort"))
        #expect(!defaultArgs.contains("--add-dir"))
        #expect(!defaultArgs.contains("--trust"))
        #expect(!defaultArgs.contains("-m"))
        #expect(defaultArgs.last == "summarize")

        let customModelArgs = LocalAgentPostProcessor.buildCodexArguments(
            prompt: "summarize",
            schemaFilePath: "/tmp/schema.json",
            outputFilePath: "/tmp/out.json",
            workingDirectoryPath: "/tmp/work",
            config: LocalAgentConfig(provider: .codex, model: "deepseek-flash", reasoningEffort: .high)
        )
        #expect(customModelArgs.contains("-m"))
        #expect(customModelArgs.contains("deepseek-flash"))
        #expect(customModelArgs.contains("--effort"))
        #expect(customModelArgs.contains("high"))
        #expect(!customModelArgs.contains("--add-dir"))
    }

    @Test("Codex process reads output file, creates read-only archive snapshot, and reconstructs artifact")
    func codexProcessAndArchiveSnapshot() async throws {
        let archiveDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-codex-archive-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: archiveDir) }
        try "# 上周例会\n老张和小李讨论了 Clerk 本地 Agent 方案。".write(
            to: archiveDir.appendingPathComponent("last_week.md"),
            atomically: true,
            encoding: .utf8
        )

        let codexJSON = """
        {
          "globalReplacements": [{"from": "克勒克", "to": "Clerk", "reason": "product"}],
          "speakerMappings": [
            {"speakerId": "S0", "canonicalGroup": "G1", "inferredName": "老张", "roleDescription": "PM"},
            {"speakerId": "S1", "canonicalGroup": "G2", "inferredName": "小李", "roleDescription": "研发"}
          ],
          "mergeNotes": "无合并",
          "title": "Codex 接入评审",
          "category": "meeting",
          "summary": "1. 验证 Codex 0.180.0 可用。",
          "keyTopics": ["Codex"],
          "decisions": ["接入 Codex 与一键安装/更新"],
          "actionItems": [{"description": "打包 1.0.3", "owner": "小李", "due": "今天"}],
          "discussionMarkdown": "### 1. Codex 实测 [00:00 - 00:20]\\n- 正常返回 JSON。"
        }
        """

        let runner = MockLocalAgentCommandRunner { req in
            let workdir = req.workingDirectoryURL
            let snapshotURL = workdir.appendingPathComponent("archive_context.md")
            #expect(FileManager.default.fileExists(atPath: snapshotURL.path))
            #expect(!req.arguments.contains("--add-dir"))
            #expect(req.arguments.last?.contains("archive_context.md") == true)

            if let outIdx = req.arguments.firstIndex(of: "-o"), outIdx + 1 < req.arguments.count {
                let outURL = URL(fileURLWithPath: req.arguments[outIdx + 1])
                try codexJSON.write(to: outURL, atomically: true, encoding: .utf8)
            }
            return LocalAgentCommandResult(exitCode: 0, stdout: Data("done".utf8), stderr: Data(), durationMs: 850)
        }

        let processor = LocalAgentPostProcessor(
            config: LocalAgentConfig(provider: .codex, allowArchiveReadAccess: true),
            archiveDirectoryURL: archiveDir,
            commandRunner: runner,
            resolvedExecutableOverride: "/mock/bin/codex"
        )
        let transcript = AlignedTranscript(
            audio: "test.wav",
            duration: 20,
            language: "zh",
            segments: [
                SpeakerSegment(start: 0, end: 10, speaker: "SPEAKER_00", text: "今天验克勒克的 Codex。"),
                SpeakerSegment(start: 11, end: 20, speaker: "SPEAKER_01", text: "已经通过，准备打包。"),
            ]
        )
        let context = RecordingContext(
            recordingID: "rec-codex-1",
            sourceTitle: "Codex 测试",
            recordedAt: Date(timeIntervalSince1970: 1_735_000_000),
            duration: 20,
            sourceID: "src-codex"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)
        #expect(artifact.hasAISummary == true)
        #expect(artifact.title == "Codex 接入评审")
        #expect(artifact.cleanedTranscript.count == 2)
        #expect(artifact.cleanedTranscript[0].speaker == "老张（S0）")
        #expect(artifact.cleanedTranscript[0].text.contains("Clerk"))
        #expect(artifact.cleanedTranscript[1].speaker == "小李（S1）")
    }

    @Test("Codex testConnection succeeds via output file and maps 401 to notAuthenticated")
    func codexTestConnectionPaths() async throws {
        let okRunner = MockLocalAgentCommandRunner { req in
            if req.arguments == ["--version"] {
                let stdout = "WARNING: proceeding, even though we could not create PATH aliases\ncodex-cli 0.180.0\n"
                return LocalAgentCommandResult(exitCode: 0, stdout: Data(stdout.utf8), stderr: Data(), durationMs: 30)
            }
            if let outIdx = req.arguments.firstIndex(of: "-o"), outIdx + 1 < req.arguments.count {
                let outURL = URL(fileURLWithPath: req.arguments[outIdx + 1])
                try #"{"status":"ok"}"#.write(to: outURL, atomically: true, encoding: .utf8)
            }
            return LocalAgentCommandResult(exitCode: 0, stdout: Data(), stderr: Data(), durationMs: 510)
        }
        let okProcessor = LocalAgentPostProcessor(
            config: LocalAgentConfig(provider: .codex),
            commandRunner: okRunner,
            resolvedExecutableOverride: "/mock/bin/codex"
        )
        let outcome = try await okProcessor.testConnection()
        #expect(outcome.durationMs == 510)
        #expect(outcome.version == "codex-cli 0.180.0")

        let unauthorizedRunner = MockLocalAgentCommandRunner { req in
            if req.arguments == ["--version"] {
                return LocalAgentCommandResult(exitCode: 0, stdout: Data("codex-cli 0.46.0\n".utf8), stderr: Data(), durationMs: 30)
            }
            return LocalAgentCommandResult(
                exitCode: 1,
                stdout: Data(),
                stderr: Data("ERROR: exceeded retry limit, last status: 401 Unauthorized".utf8),
                durationMs: 900
            )
        }
        let failProcessor = LocalAgentPostProcessor(
            config: LocalAgentConfig(provider: .codex),
            commandRunner: unauthorizedRunner,
            resolvedExecutableOverride: "/mock/bin/codex"
        )
        do {
            _ = try await failProcessor.testConnection()
            Issue.record("Expected notAuthenticated error")
        } catch let error as LocalAgentError {
            if case let .notAuthenticated(provider, _) = error {
                #expect(provider == .codex)
            } else {
                Issue.record("Expected notAuthenticated(.codex), got \(error)")
            }
        }
    }

    @Test("extractVersion ignores warning lines and isVersion compares semver correctly")
    func versionParsingAndComparison() {
        let codexNew = LocalAgentBinaryResolver.extractVersion(
            from: "WARNING: proceeding, even though we could not create PATH aliases: File exists (os error 17)\ncodex-cli 0.180.0\n",
            stderr: "",
            provider: .codex
        )
        #expect(codexNew.display == "codex-cli 0.180.0")
        #expect(codexNew.semver == "0.180.0")
        #expect(LocalAgentBinaryResolver.isVersion("0.180.0", lessThan: "0.100.0") == false)

        let codexOld = LocalAgentBinaryResolver.extractVersion(
            from: "codex-cli 0.46.0\n",
            stderr: "",
            provider: .codex
        )
        #expect(codexOld.display == "codex-cli 0.46.0")
        #expect(codexOld.semver == "0.46.0")
        #expect(LocalAgentBinaryResolver.isVersion("0.46.0", lessThan: "0.100.0") == true)

        let agyVer = LocalAgentBinaryResolver.extractVersion(
            from: "1.6.4\n",
            stderr: "",
            provider: .antigravity
        )
        #expect(agyVer.display == "1.6.4")
        #expect(agyVer.semver == "1.6.4")
        #expect(LocalAgentBinaryResolver.isVersion("not-a-version", lessThan: "0.100.0") == false)
    }

    @Test("LocalAgentTerminalScript builds transparent self-cleaning scripts with 0700 permissions")
    func terminalScriptGenerationAndPermissions() throws {
        let agyInstall = LocalAgentTerminalScript.scriptContent(for: .antigravity, action: .install)
        #expect(agyInstall.hasPrefix("#!/bin/zsh"))
        #expect(agyInstall.contains(LocalAgentProvider.antigravity.installCommand))
        #expect(agyInstall.contains(LocalAgentProvider.antigravity.loginCommand))
        #expect(agyInstall.contains(#"rm -f -- "$0""#))
        #expect(agyInstall.contains(#"exec "${SHELL:-/bin/zsh}" -l"#))

        let codexUpdate = LocalAgentTerminalScript.scriptContent(for: .codex, action: .update)
        #expect(codexUpdate.hasPrefix("#!/bin/zsh"))
        #expect(codexUpdate.contains(LocalAgentProvider.codex.updateCommand))
        #expect(codexUpdate.contains(LocalAgentProvider.codex.loginCommand))
        #expect(codexUpdate.contains(#"rm -f -- "$0""#))
        #expect(codexUpdate.contains(#"exec "${SHELL:-/bin/zsh}" -l"#))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-script-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scriptURL = try LocalAgentTerminalScript.writeTemporaryScript(
            for: .codex,
            action: .update,
            directory: tempDir
        )
        #expect(scriptURL.pathExtension == "command")
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)
        let written = try String(contentsOf: scriptURL, encoding: .utf8)
        #expect(written == codexUpdate)
    }

    @Test("parseAntigravityModels strips ANSI, groups effort variants, and promotes gemini-helium")
    func parseAntigravityModelsTest() {
        let raw = """
        \u{001B}[2K\r⠋ Fetching available models...
        gemini-4-neon-high            Gemini Neon (High)
        gemini-4-neon-low             Gemini Neon (Low)
        gemini-helium-medium          Gemini Helium (Medium)
        gemini-helium-high            Gemini Helium (High)
        gemini-helium-low             Gemini Helium (Low)
        gemini-helium-xhigh           Gemini Helium (XHigh)
        gemini-pro-orchestrator-neon  Orchestrator (Neon)
        """
        let models = LocalAgentBinaryResolver.parseAntigravityModels(from: raw)
        #expect(models.first?.id == "gemini-helium")
        #expect(models.first?.displayName == "Gemini Helium")
        #expect(models.first?.supportedEfforts == [.low, .medium, .high, .xhigh])
        #expect(models.first?.defaultEffort == .medium)
        #expect(models.first?.effortVariantIDs[.xhigh] == "gemini-helium-xhigh")

        let neon = models.first { $0.id == "gemini-4-neon" }
        #expect(neon?.supportedEfforts == [.low, .high])

        let orchestrator = models.first { $0.id == "gemini-pro-orchestrator-neon" }
        #expect(orchestrator?.supportedEfforts == [])
        #expect(orchestrator?.defaultEffort == nil)
    }

    @Test("parseCodexModels parses JSON catalog, filters visibility, and extracts TOML default model")
    func parseCodexModelsAndTOML() {
        let toml = """
        model_provider = "custom"
        model = "deepseek-flash" # inline comment
        [projects."/tmp/demo"]
        model = "should-ignore-section-key"
        """
        #expect(LocalAgentBinaryResolver.parseCodexConfigDefaultModel(from: toml) == "deepseek-flash")

        let stdout = """
        WARNING: proceeding, even though we could not create PATH aliases
        {"models":[
          {"slug":"deepseek-flash","display_name":"DeepSeek V4.1 Flash","visibility":"list","default_reasoning_level":"high","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"},{"effort":"max"}]},
          {"slug":"hidden-model","display_name":"Hidden","visibility":"hidden","supported_reasoning_levels":[{"effort":"low"}]}
        ]}
        """
        let parsed = LocalAgentBinaryResolver.parseCodexModels(from: stdout, configTOMLText: toml)
        #expect(parsed.cliDefaultModel == "deepseek-flash")
        #expect(parsed.models.count == 1)
        #expect(parsed.models[0].id == "deepseek-flash")
        #expect(parsed.models[0].supportedEfforts == [.low, .high, .max])
        #expect(parsed.models[0].defaultEffort == .high)
    }

    @Test("writeReadOnlyArchiveSnapshot excludes transcripts and _debug, and trims before discussion section")
    func archiveSnapshotFiltering() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-snap-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let debugDir = root.appendingPathComponent("_debug", isDirectory: true)
        try FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let noteContent = """
        # 测试会议
        ## 一、基本信息
        - 角色：周总
        ## 二、核心结论
        - 决策完成
        ## 三、主题讨论精要
        SHOULD_BE_EXCLUDED_DISCUSSION
        """
        try noteContent.write(to: root.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try "SHOULD_BE_EXCLUDED_TRANSCRIPT".write(to: root.appendingPathComponent("note_对话实录.md"), atomically: true, encoding: .utf8)
        try "SHOULD_BE_EXCLUDED_DEBUG".write(to: debugDir.appendingPathComponent("debug.md"), atomically: true, encoding: .utf8)

        let dest = root.appendingPathComponent("archive_context.md")
        let created = LocalAgentPostProcessor.writeReadOnlyArchiveSnapshot(from: root, to: dest)
        #expect(created == true)
        let text = try String(contentsOf: dest, encoding: .utf8)
        #expect(text.contains("周总"))
        #expect(text.contains("决策完成"))
        #expect(!text.contains("SHOULD_BE_EXCLUDED_DISCUSSION"))
        #expect(!text.contains("SHOULD_BE_EXCLUDED_TRANSCRIPT"))
        #expect(!text.contains("SHOULD_BE_EXCLUDED_DEBUG"))
    }

    @Test("LocalAgent schema includes evidence before inferredName and isolates evidence from roleDescription")
    func localAgentEvidenceFieldIsolation() async throws {
        final class CaptureBox: @unchecked Sendable {
            var schemaJSON = ""
            var prompt = ""
        }
        let capture = CaptureBox()
        let runner = MockLocalAgentCommandRunner { req in
            if let idx = req.arguments.firstIndex(of: "-p"), idx + 1 < req.arguments.count {
                capture.prompt = req.arguments[idx + 1]
            }
            if let idx = req.arguments.firstIndex(of: "--json-schema"), idx + 1 < req.arguments.count {
                capture.schemaJSON = (try? String(contentsOfFile: req.arguments[idx + 1], encoding: .utf8)) ?? ""
            }
            let payload: [String: Any] = [
                "status": "SUCCESS",
                "structured_output": [
                    "globalReplacements": [],
                    "speakerMappings": [
                        [
                            "speakerId": "S0",
                            "canonicalGroup": "G1",
                            "evidence": "第0段被称呼老林，对照参考词表确认林敏。",
                            "inferredName": "林敏（老林）",
                            "roleDescription": "核心项目负责人（S0在第0段被称呼“老林”，对照参考词表确认）。"
                        ]
                    ],
                    "mergeNotes": "S0确认为林敏。",
                    "title": "证据隔离测试",
                    "category": "oneOnOne",
                    "summary": "1. 林敏（老林）（S0）确认节奏。",
                    "keyTopics": ["测试"],
                    "decisions": ["由S0推进"],
                    "actionItems": [
                        ["description": "S0更新方案", "owner": "林敏（老林）（S0）", "due": ""]
                    ],
                    "discussionMarkdown": "### 1. 讨论 `[00:00 - 00:10]`\n- S0 确认方案。"
                ]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return LocalAgentCommandResult(exitCode: 0, stdout: data, stderr: Data(), durationMs: 120)
        }

        let processor = LocalAgentPostProcessor(
            config: LocalAgentConfig(provider: .antigravity),
            domainGlossary: ["林敏/老林（核心项目负责人）"],
            commandRunner: runner,
            resolvedExecutableOverride: "/mock/bin/agy"
        )
        let transcript = AlignedTranscript(
            audio: "a.wav",
            duration: 10,
            language: "zh",
            segments: [SpeakerSegment(start: 0, end: 10, speaker: "SPEAKER_00", text: "老林确认。")]
        )
        let context = RecordingContext(
            recordingID: "rec-ev-1",
            sourceTitle: "测试",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 10,
            sourceID: "src-ev"
        )
        let artifact = try await processor.process(transcript: transcript, context: context)
        let evRange = capture.schemaJSON.range(of: "\"evidence\"")
        let nameRange = capture.schemaJSON.range(of: "\"inferredName\"")
        #expect(evRange != nil && nameRange != nil && evRange!.lowerBound < nameRange!.lowerBound)
        #expect(capture.prompt.contains("林敏/老林"))
        #expect(capture.prompt.contains("宁缺毋滥"))
        #expect(artifact.speakerProfiles.first?.inferredName == "林敏（老林）")
        #expect(artifact.speakerProfiles.first?.roleDescription.contains("参考词表") == false)
        #expect(!artifact.summary.contains("S0"))
        #expect(artifact.actionItems.first?.owner == "林敏（老林）")
        #expect(artifact.decisions.first?.contains("S0") == false)
    }
}
