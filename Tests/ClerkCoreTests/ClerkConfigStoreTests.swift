import Foundation
import Testing
@testable import ClerkCore

@Suite("ClerkConfigStore Tests")
struct ClerkConfigStoreTests {
    @Test("Default config and save/load round-trip")
    func roundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-config-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ClerkConfigStore(fileURL: configURL)

        let initial = try await store.load()
        #expect(initial.shortRecordingDiarizationThresholdSeconds == 15.0)
        #expect(initial.powerMode == .powerSavingWakeRescan)
        #expect(initial.workerMemoryMode == .lazyIdleExit(timeoutSeconds: 600))
        #expect(initial.localOnlyMode == false)

        var updated = initial
        updated.powerMode = .realtimeAlwaysOn
        updated.workerMemoryMode = .alwaysResident
        updated.localOnlyMode = true
        updated.ai.baseURL = "https://custom.example.com/v1"
        updated.ai.model = "gpt-4.1"
        updated.setPushProvider(.feishu, enabled: true)
        updated.feishu.appID = "cli_123"
        updated.feishu.receiveID = "ou_456"
        updated.feishu.receiveIDType = .openID
        updated.externalWorkerSocketPath = "/tmp/ext-worker.sock"

        try await store.save(updated)
        let loaded = try await store.load()
        #expect(loaded == updated)
        #expect(loaded.effectiveWorkerSocketPath == "/tmp/ext-worker.sock")
    }

    @Test("Backward-compatible ClerkConfig decoding without modelMirror keys")
    func backwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "localOnlyMode": true,
          "asrModel": "qwen3-asr-0.6b-8bit",
          "ai": {
            "baseURL": "https://api.deepseek.com",
            "model": "deepseek-chat",
            "chunkCharacterLimit": 8000
          }
        }
        """
        let decoded = try JSONDecoder().decode(ClerkConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.localOnlyMode == true)
        #expect(decoded.asrModel == "qwen3-asr-0.6b-8bit")
        #expect(decoded.modelMirror == .modelScope)
        #expect(decoded.customModelMirrorURL == "")
        #expect(decoded.diarizationEnabled == true)
        #expect(decoded.shortRecordingDiarizationThresholdSeconds == 15.0)
        #expect(decoded.debugModeEnabled == false)
        #expect(decoded.ai.customDialoguePrompt == nil)
        #expect(decoded.ai.customSummaryPrompt == nil)
        #expect(decoded.ai.domainGlossary.isEmpty)
        #expect(decoded.ai.isUsingCustomDialoguePrompt == false)
        #expect(decoded.ai.effectiveDialoguePrompt == DefaultAIPrompts.dialogueOrganizationInstructions)
        #expect(decoded.ai.effectiveSummaryPrompt == DefaultAIPrompts.summarySynthesisInstructions)
    }

    @Test("AIConfig domainGlossary parsing, deduplication, and round-trip")
    func domainGlossaryParsingAndRoundTrip() throws {
        let parsed = AIConfig.parseDomainGlossary("星云平台，数据总线、星云平台\n网关, 引擎; 张三；  ")
        #expect(parsed == ["星云平台", "数据总线", "网关", "引擎", "张三"])

        var config = ClerkConfig()
        config.ai.domainGlossary = parsed
        #expect(config.ai.formattedDomainGlossary == "星云平台、数据总线、网关、引擎、张三")

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ClerkConfig.self, from: data)
        #expect(decoded.ai.domainGlossary == parsed)
    }

    @Test("effectiveModelMirrorBaseURL and fallback chain resolve presets, custom URL, and HF_ENDPOINT")
    func modelMirrorResolution() {
        var config = ClerkConfig()
        #expect(config.resolvedModelMirrorBaseURL(environment: [:]) == "https://www.modelscope.cn")
        #expect(config.resolvedModelMirrorBaseURL(environment: ["HF_ENDPOINT": "https://mirror.example.com/"]) == "https://www.modelscope.cn")
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: [:]) == [
                "https://www.modelscope.cn",
                "https://hf-mirror.com",
                "https://huggingface.co",
            ]
        )

        config.modelMirror = .hfMirror
        #expect(config.resolvedModelMirrorBaseURL(environment: [:]) == "https://hf-mirror.com")
        #expect(config.resolvedModelMirrorBaseURL(environment: ["HF_ENDPOINT": "https://mirror.example.com/"]) == "https://mirror.example.com")
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: ["HF_ENDPOINT": "https://mirror.example.com/"]) == [
                "https://mirror.example.com",
                "https://www.modelscope.cn",
                "https://huggingface.co",
            ]
        )

        config.modelMirror = .huggingFace
        #expect(config.resolvedModelMirrorBaseURL(environment: ["HF_ENDPOINT": "https://mirror.example.com"]) == "https://huggingface.co")
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: [:]) == [
                "https://huggingface.co",
                "https://www.modelscope.cn",
                "https://hf-mirror.com",
            ]
        )

        config.modelMirror = .custom
        config.customModelMirrorURL = "  https://custom.mirror.local/models/  "
        #expect(config.resolvedModelMirrorBaseURL(environment: [:]) == "https://custom.mirror.local/models")
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: [:]) == [
                "https://custom.mirror.local/models",
                "https://www.modelscope.cn",
                "https://hf-mirror.com",
                "https://huggingface.co",
            ]
        )

        config.customModelMirrorURL = "   "
        #expect(config.resolvedModelMirrorBaseURL(environment: ["HF_ENDPOINT": "https://fallback.example.com"]) == "https://fallback.example.com")
        #expect(config.resolvedModelMirrorBaseURL(environment: [:]) == "https://www.modelscope.cn")
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: [:]) == [
                "https://www.modelscope.cn",
                "https://hf-mirror.com",
                "https://huggingface.co",
            ]
        )

        config.customModelMirrorURL = "https://www.modelscope.cn/"
        #expect(
            config.resolvedModelMirrorFallbackChain(environment: [:]) == [
                "https://www.modelscope.cn",
                "https://hf-mirror.com",
                "https://huggingface.co",
            ]
        )
    }

    @Test("WorkerModelStatus backward-compatible decoding with and without model_sources")
    func workerModelStatusDecoding() throws {
        let legacyJSON = """
        {
          "ready": true,
          "models": {"qwen3": true},
          "details": "ok"
        }
        """
        let legacy = try JSONDecoder().decode(WorkerModelStatus.self, from: Data(legacyJSON.utf8))
        #expect(legacy.ready == true)
        #expect(legacy.models == ["qwen3": true])
        #expect(legacy.modelSources.isEmpty)
        #expect(legacy.details == "ok")

        let modern = WorkerModelStatus(
            ready: true,
            models: ["qwen3": true, "fluidaudio": false],
            modelSources: ["qwen3": "bundled", "fluidaudio": "missing"]
        )
        let data = try JSONEncoder().encode(modern)
        let decoded = try JSONDecoder().decode(WorkerModelStatus.self, from: data)
        #expect(decoded == modern)
    }

    @Test("Backward-compatible FeishuConfig decoding ignores legacy webhook fields")
    func feishuConfigDecodingAndRoundTrip() throws {
        let legacyJSON = """
        {
          "enabled": true,
          "mode": "webhook",
          "webhookURL": "https://open.feishu.cn/open-apis/bot/v2/hook/abc123",
          "appID": "cli_legacy",
          "rootFolderToken": "fld_legacy",
          "receiveID": "ou_legacy",
          "receiveIDType": "open_id"
        }
        """
        let decoded = try JSONDecoder().decode(FeishuConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.enabled == true)
        #expect(decoded.appID == "cli_legacy")
        #expect(decoded.rootFolderToken == "fld_legacy")
        #expect(decoded.receiveID == "ou_legacy")
        #expect(decoded.receiveIDType == .openID)

        let modern = FeishuConfig(
            enabled: true,
            appID: "cli_modern",
            rootFolderToken: "fld_modern",
            receiveID: "oc_modern",
            receiveIDType: .chatID
        )
        let encoded = try JSONEncoder().encode(modern)
        let roundTripped = try JSONDecoder().decode(FeishuConfig.self, from: encoded)
        #expect(roundTripped == modern)
    }

    @Test("ClerkConfig activePushProvider backward compatibility and round-trip")
    func activePushProviderCompatibilityAndRoundTrip() throws {
        let legacyEnabledJSON = """
        {
          "feishu": {
            "enabled": true,
            "appID": "cli_123"
          }
        }
        """
        let decodedEnabled = try JSONDecoder().decode(ClerkConfig.self, from: Data(legacyEnabledJSON.utf8))
        #expect(decodedEnabled.activePushProvider == .feishu)
        #expect(decodedEnabled.feishu.enabled == true)
        #expect(decodedEnabled.isPushProviderEnabled(.feishu) == true)

        let legacyDisabledJSON = """
        {
          "feishu": {
            "enabled": false,
            "appID": "cli_123"
          }
        }
        """
        let decodedDisabled = try JSONDecoder().decode(ClerkConfig.self, from: Data(legacyDisabledJSON.utf8))
        #expect(decodedDisabled.activePushProvider == nil)
        #expect(decodedDisabled.feishu.enabled == false)
        #expect(decodedDisabled.isPushProviderEnabled(.feishu) == false)

        var config = ClerkConfig()
        #expect(config.activePushProvider == nil)
        #expect(config.feishu.enabled == false)

        config.setPushProvider(.feishu, enabled: true)
        #expect(config.activePushProvider == .feishu)
        #expect(config.feishu.enabled == true)
        let enabledData = try JSONEncoder().encode(config)
        let enabledRoundTrip = try JSONDecoder().decode(ClerkConfig.self, from: enabledData)
        #expect(enabledRoundTrip.activePushProvider == .feishu)
        #expect(enabledRoundTrip.feishu.enabled == true)

        config.setPushProvider(.feishu, enabled: false)
        #expect(config.activePushProvider == nil)
        #expect(config.feishu.enabled == false)
        let disabledData = try JSONEncoder().encode(config)
        let disabledRoundTrip = try JSONDecoder().decode(ClerkConfig.self, from: disabledData)
        #expect(disabledRoundTrip.activePushProvider == nil)
        #expect(disabledRoundTrip.feishu.enabled == false)
    }

    @Test("Multi-channel push providers toggle independently and migrate from v1.0.5")
    func multiChannelPushProvidersIndependentAndLegacyMigration() throws {
        let v105JSON = """
        {
          "activePushProvider": "feishu",
          "feishu": {
            "enabled": true,
            "appID": "cli_v105"
          }
        }
        """
        let migrated = try JSONDecoder().decode(ClerkConfig.self, from: Data(v105JSON.utf8))
        #expect(migrated.feishu.enabled == true)
        #expect(migrated.feishu.appID == "cli_v105")
        #expect(migrated.localDirectoryPush.enabled == false)
        #expect(migrated.enabledPushProviders == [.feishu])

        var config = migrated
        config.localDirectoryPush.directoryPath = "/tmp/vault/meetings"
        config.setPushProvider(.localDirectory, enabled: true)
        #expect(config.feishu.enabled == true)
        #expect(config.localDirectoryPush.enabled == true)
        #expect(config.enabledPushProviders == [.localDirectory, .feishu])

        let encoded = try JSONEncoder().encode(config)
        let roundTrip = try JSONDecoder().decode(ClerkConfig.self, from: encoded)
        #expect(roundTrip.feishu.enabled == true)
        #expect(roundTrip.localDirectoryPush.enabled == true)
        #expect(roundTrip.localDirectoryPush.directoryPath == "/tmp/vault/meetings")
        #expect(roundTrip.enabledPushProviders == [.localDirectory, .feishu])

        config.setPushProvider(.feishu, enabled: false)
        #expect(config.feishu.enabled == false)
        #expect(config.localDirectoryPush.enabled == true)
        #expect(config.enabledPushProviders == [.localDirectory])
        #expect(config.activePushProvider == .localDirectory)
    }

    @Test("save writes config.json with 0600 POSIX permissions")
    func saveSetsRestrictiveFilePermissions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-config-perms-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ClerkConfigStore(fileURL: configURL)
        try await store.save(ClerkConfig())

        let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test("AIProviderPreset inference, empty default model, and legacy decoding without provider key")
    func aiProviderPresetInferenceAndDefaults() throws {
        let defaultAI = AIConfig()
        #expect(defaultAI.provider == .openAI)
        #expect(defaultAI.baseURL == "https://api.openai.com/v1")
        #expect(defaultAI.model == "")

        #expect(AIProviderPreset.infer(fromBaseURL: "https://api.openai.com/v1/") == .openAI)
        #expect(AIProviderPreset.infer(fromBaseURL: "https://api.deepseek.com") == .deepSeek)
        #expect(AIProviderPreset.infer(fromBaseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1") == .dashScope)
        #expect(AIProviderPreset.infer(fromBaseURL: "https://ark.cn-beijing.volces.com/api/v3") == .volcengine)
        #expect(AIProviderPreset.infer(fromBaseURL: "https://proxy.example.com/v1") == .custom)

        let legacyDeepSeekJSON = """
        {
          "baseURL": "https://api.deepseek.com",
          "model": "deepseek-chat"
        }
        """
        let deepSeek = try JSONDecoder().decode(AIConfig.self, from: Data(legacyDeepSeekJSON.utf8))
        #expect(deepSeek.provider == .deepSeek)
        #expect(deepSeek.model == "deepseek-chat")

        let legacyCustomJSON = """
        {
          "baseURL": "https://my-gateway.internal/v1",
          "model": "custom-model"
        }
        """
        let custom = try JSONDecoder().decode(AIConfig.self, from: Data(legacyCustomJSON.utf8))
        #expect(custom.provider == .custom)
        #expect(custom.model == "custom-model")
        #expect(custom.profile(for: .custom).isConnectionVerified == true)
    }

    @Test("AI provider profiles persist independently across switches and JSON round-trip")
    func aiProviderProfilesSwitchAndRoundTrip() throws {
        var ai = AIConfig(provider: .deepSeek, model: "deepseek-chat")
        ai.syncCurrentProviderProfile(isVerified: true)

        ai.switchProvider(to: .dashScope, currentProviderVerified: true)
        #expect(ai.provider == .dashScope)
        #expect(ai.baseURL == "https://dashscope.aliyuncs.com/compatible-mode/v1")
        #expect(ai.model == "")
        #expect(ai.profile(for: .dashScope).isConnectionVerified == false)

        ai.switchProvider(to: .custom, currentProviderVerified: false)
        ai.baseURL = "https://proxy.example.com/v1"
        ai.model = "my-custom-model"
        ai.syncCurrentProviderProfile(isVerified: false)

        ai.switchProvider(to: .deepSeek, currentProviderVerified: false)
        #expect(ai.provider == .deepSeek)
        #expect(ai.baseURL == "https://api.deepseek.com/v1")
        #expect(ai.model == "deepseek-chat")
        #expect(ai.profile(for: .deepSeek).isConnectionVerified == true)

        let data = try JSONEncoder().encode(ai)
        var decoded = try JSONDecoder().decode(AIConfig.self, from: data)
        #expect(decoded.profile(for: .deepSeek).model == "deepseek-chat")
        #expect(decoded.profile(for: .deepSeek).isConnectionVerified == true)
        #expect(decoded.profile(for: .custom).baseURL == "https://proxy.example.com/v1")
        #expect(decoded.profile(for: .custom).model == "my-custom-model")
        #expect(decoded.profile(for: .custom).isConnectionVerified == false)

        decoded.switchProvider(to: .custom, currentProviderVerified: true)
        #expect(decoded.baseURL == "https://proxy.example.com/v1")
        #expect(decoded.model == "my-custom-model")
    }

    @Test("AIConfig executionMode and localAgent backward-compatible decoding and round-trip")
    func aiConfigLocalAgentRoundTrip() throws {
        let legacyJSON = """
        {
          "provider": "deepseek",
          "baseURL": "https://api.deepseek.com/v1",
          "model": "deepseek-chat"
        }
        """
        let legacy = try JSONDecoder().decode(AIConfig.self, from: Data(legacyJSON.utf8))
        #expect(legacy.executionMode == .remoteAPI)
        #expect(legacy.localAgent.provider == .antigravity)
        #expect(legacy.localAgent.effectiveModel == "gemini-helium")
        #expect(legacy.localAgent.reasoningEffort == .medium)
        #expect(legacy.localAgent.followCLIDefaultModel == false)
        #expect(legacy.localAgent.allowArchiveReadAccess == true)
        #expect(legacy.localAgent.allowMCPTools == false)
        #expect(legacy.localAgent.timeoutSeconds == 600)
        #expect(legacy.localAgent.isConnectionVerified == false)

        let legacyCodexJSON = """
        {
          "executionMode": "local_agent",
          "localAgent": {
            "provider": "codex"
          }
        }
        """
        let legacyCodex = try JSONDecoder().decode(AIConfig.self, from: Data(legacyCodexJSON.utf8))
        #expect(legacyCodex.localAgent.provider == .codex)
        #expect(legacyCodex.localAgent.effectiveModel == nil)
        #expect(legacyCodex.localAgent.reasoningEffort == .low)
        #expect(legacyCodex.localAgent.timeoutSeconds == 600)

        let configured = AIConfig(
            executionMode: .localAgent,
            localAgent: LocalAgentConfig(
                provider: .antigravity,
                customBinaryPath: "/Users/test/.local/bin/agy",
                model: "gemini-4-hydrogen",
                followCLIDefaultModel: false,
                reasoningEffort: .low,
                allowArchiveReadAccess: true,
                allowMCPTools: true,
                timeoutSeconds: 600,
                isConnectionVerified: true
            )
        )
        let data = try JSONEncoder().encode(configured)
        let roundTrip = try JSONDecoder().decode(AIConfig.self, from: data)
        #expect(roundTrip.executionMode == .localAgent)
        #expect(roundTrip.localAgent == configured.localAgent)

        let followDefaultConfig = LocalAgentConfig(
            provider: .antigravity,
            model: "gemini-helium",
            followCLIDefaultModel: true,
            reasoningEffort: .cliDefault
        )
        #expect(followDefaultConfig.effectiveModel == nil)

        let codexConfig = AIConfig(
            executionMode: .localAgent,
            localAgent: LocalAgentConfig(
                provider: .codex,
                customBinaryPath: "/opt/homebrew/bin/codex",
                model: "deepseek-flash",
                followCLIDefaultModel: false,
                reasoningEffort: .low,
                allowArchiveReadAccess: true,
                allowMCPTools: false,
                timeoutSeconds: 420,
                isConnectionVerified: true
            )
        )
        let codexData = try JSONEncoder().encode(codexConfig)
        let codexRoundTrip = try JSONDecoder().decode(AIConfig.self, from: codexData)
        #expect(codexRoundTrip.executionMode == .localAgent)
        #expect(codexRoundTrip.localAgent == codexConfig.localAgent)

        let disabledArchive = AIConfig(
            executionMode: .localAgent,
            localAgent: LocalAgentConfig(allowArchiveReadAccess: false)
        )
        let disabledData = try JSONEncoder().encode(disabledArchive)
        let disabledRoundTrip = try JSONDecoder().decode(AIConfig.self, from: disabledData)
        #expect(disabledRoundTrip.localAgent.allowArchiveReadAccess == false)
    }

    @Test("AIConfig.allowArchiveReadAccess falls back to legacy localAgent flag and ClerkConfig normalizes fluidaudio")
    func sharedArchiveFlagAndLegacyDiarizationNormalization() throws {
        let legacyConfigJSON = """
        {
          "diarizationProvider": "fluidaudio",
          "ai": {
            "executionMode": "remote_api",
            "localAgent": {
              "provider": "antigravity",
              "allowArchiveReadAccess": false
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(ClerkConfig.self, from: Data(legacyConfigJSON.utf8))
        #expect(decoded.ai.allowArchiveReadAccess == false)
        #expect(decoded.ai.localAgent.allowArchiveReadAccess == false)
        #expect(decoded.diarizationProvider == "speech-swift-argmax")

        let modernJSON = """
        {
          "diarizationProvider": "  ",
          "ai": {
            "allowArchiveReadAccess": true,
            "localAgent": {
              "allowArchiveReadAccess": false
            }
          }
        }
        """
        let modern = try JSONDecoder().decode(ClerkConfig.self, from: Data(modernJSON.utf8))
        #expect(modern.ai.allowArchiveReadAccess == true)
        #expect(modern.diarizationProvider == "speech-swift-argmax")
    }
}
