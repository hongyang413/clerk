import Foundation

public struct ChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct JSONSchemaDefinition: Sendable {
    public let name: String
    public let strict: Bool
    public let schema: [String: AnySendable]

    public init(name: String, strict: Bool = true, schema: [String: AnySendable]) {
        self.name = name
        self.strict = strict
        self.schema = schema
    }
}

/// Type-erased Sendable JSON value for constructing OpenAI JSON schemas and Feishu payloads.
public enum AnySendable: Codable, Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([AnySendable])
    case object([String: AnySendable])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([AnySendable].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: AnySendable].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

public enum LLMThinkingMode: String, Codable, Sendable, Equatable {
    case `default`
    case disabled
    case low
}

public struct LLMTokenUsage: Codable, Sendable, Equatable {
    public let promptTokens: Int
    public let completionTokens: Int
    public let totalTokens: Int
    public let promptCacheHitTokens: Int?

    public init(
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int,
        promptCacheHitTokens: Int? = nil
    ) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.promptCacheHitTokens = promptCacheHitTokens
    }
}

public struct LLMDebugExchange: Codable, Sendable, Equatable {
    public let stage: String
    public let timestamp: Date
    public let endpoint: String
    public let model: String
    public let temperature: Double
    public let responseFormatName: String?
    public let messages: [ChatMessage]
    public let responseContent: String?
    public let errorMessage: String?
    public let durationMs: Int
    public let usage: LLMTokenUsage?
    public let finishReason: String?

    public init(
        stage: String,
        timestamp: Date,
        endpoint: String,
        model: String,
        temperature: Double,
        responseFormatName: String?,
        messages: [ChatMessage],
        responseContent: String?,
        errorMessage: String?,
        durationMs: Int,
        usage: LLMTokenUsage? = nil,
        finishReason: String? = nil
    ) {
        self.stage = stage
        self.timestamp = timestamp
        self.endpoint = endpoint
        self.model = model
        self.temperature = temperature
        self.responseFormatName = responseFormatName
        self.messages = messages
        self.responseContent = responseContent
        self.errorMessage = errorMessage
        self.durationMs = durationMs
        self.usage = usage
        self.finishReason = finishReason
    }
}

public final class OpenAICompatibleClient: Sendable {
    public let baseURL: URL
    public let apiKey: String
    public let model: String
    public let maxRetries: Int
    public let baseRetryDelaySeconds: TimeInterval
    private let session: URLSession
    private let onExchange: (@Sendable (LLMDebugExchange) async -> Void)?

    public init(
        baseURL: URL,
        apiKey: String,
        model: String,
        session: URLSession = .shared,
        maxRetries: Int = 3,
        baseRetryDelaySeconds: TimeInterval = 0.5,
        onExchange: (@Sendable (LLMDebugExchange) async -> Void)? = nil
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.session = session
        self.maxRetries = max(0, maxRetries)
        self.baseRetryDelaySeconds = max(0.01, baseRetryDelaySeconds)
        self.onExchange = onExchange
    }

    public convenience init(
        baseURLString: String,
        apiKey: String,
        model: String,
        session: URLSession = .shared,
        maxRetries: Int = 3,
        baseRetryDelaySeconds: TimeInterval = 0.5,
        onExchange: (@Sendable (LLMDebugExchange) async -> Void)? = nil
    ) throws {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw IntegrationError.invalidURL(baseURLString)
        }
        self.init(
            baseURL: url,
            apiKey: apiKey,
            model: model,
            session: session,
            maxRetries: maxRetries,
            baseRetryDelaySeconds: baseRetryDelaySeconds,
            onExchange: onExchange
        )
    }

    public func testConnection() async throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw IntegrationError.invalidConfiguration("API key is empty")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IntegrationError.invalidConfiguration("Model name is empty")
        }

        let endpoint = endpointURL(path: "models")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        _ = try await executeWithRetry(request: request)
    }

    public func completeStructured<Response: Decodable & Sendable>(
        messages: [ChatMessage],
        schema: JSONSchemaDefinition,
        temperature: Double = 0.1,
        maxTokens: Int? = nil,
        stage: String = "chat",
        thinkingMode: LLMThinkingMode = .default
    ) async throws -> Response {
        let content = try await completeChat(
            messages: messages,
            responseFormat: .jsonSchema(schema),
            temperature: temperature,
            maxTokens: maxTokens,
            stage: stage,
            thinkingMode: thinkingMode
        )
        let jsonText = Self.extractJSONPayload(from: content)
        guard let data = jsonText.data(using: .utf8) else {
            throw IntegrationError.decodingError("Response content is not valid UTF-8")
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw IntegrationError.decodingError("JSON decode failed: \(error.localizedDescription). Payload: \(jsonText.prefix(200))")
        }
    }

    public func completeChat(
        messages: [ChatMessage],
        responseFormat: ResponseFormat? = nil,
        temperature: Double = 0.2,
        maxTokens: Int? = nil,
        stage: String = "chat",
        thinkingMode: LLMThinkingMode = .default
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw IntegrationError.invalidConfiguration("API key is empty")
        }

        let endpoint = endpointURL(path: "chat/completions")
        let formatName: String? = switch responseFormat {
        case .none: nil
        case .jsonObject: "json_object"
        case let .jsonSchema(def): def.name
        }
        let startedAt = Date()

        func makeRequest(includeThinking: Bool) throws -> URLRequest {
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 300
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let thinkingParams = includeThinking
                ? Self.thinkingParameters(for: thinkingMode, baseURL: baseURL, model: model)
                : (thinking: nil, reasoningEffort: nil, enableThinking: nil)
            let payload = ChatCompletionRequest(
                model: model,
                messages: messages,
                temperature: temperature,
                maxTokens: maxTokens,
                responseFormat: responseFormat?.wireFormat,
                thinking: thinkingParams.thinking,
                reasoningEffort: thinkingParams.reasoningEffort,
                enableThinking: thinkingParams.enableThinking
            )
            req.httpBody = try JSONEncoder().encode(payload)
            return req
        }

        let initialThinkingParams = Self.thinkingParameters(for: thinkingMode, baseURL: baseURL, model: model)
        var useThinkingParams = initialThinkingParams.thinking != nil
            || initialThinkingParams.reasoningEffort != nil
            || initialThinkingParams.enableThinking != nil
        var didFallbackFromThinking400 = false
        var request = try makeRequest(includeThinking: useThinkingParams)

        do {
            let maxDecodeAttempts = maxRetries > 0 ? 2 : 1
            var content = ""
            var tokenUsage: LLMTokenUsage?
            var finishReason: String?

            for decodeAttempt in 0 ..< maxDecodeAttempts {
                if decodeAttempt > 0 {
                    let nanos = UInt64(baseRetryDelaySeconds * 1_000_000_000)
                    try await Task.sleep(nanoseconds: nanos)
                }

                let data: Data
                do {
                    data = try await executeWithRetry(request: request)
                } catch IntegrationError.httpError(statusCode: 400, _)
                    where useThinkingParams && !didFallbackFromThinking400 {
                    useThinkingParams = false
                    didFallbackFromThinking400 = true
                    request = try makeRequest(includeThinking: false)
                    data = try await executeWithRetry(request: request)
                }
                let decoded: ChatCompletionResponse
                do {
                    decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
                } catch {
                    let decodeError = IntegrationError.decodingError("Chat completion decode failed: \(error.localizedDescription)")
                    if decodeAttempt + 1 < maxDecodeAttempts {
                        continue
                    }
                    throw decodeError
                }

                guard let rawContent = decoded.choices.first?.message.content,
                      !rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    let emptyError = IntegrationError.emptyResponse("Chat completion returned no content")
                    if decodeAttempt + 1 < maxDecodeAttempts {
                        continue
                    }
                    throw emptyError
                }

                content = rawContent
                finishReason = decoded.choices.first?.finishReason
                tokenUsage = decoded.usage.map { raw in
                    let cached = raw.promptCacheHitTokens ?? raw.promptTokensDetails?.cachedTokens
                    return LLMTokenUsage(
                        promptTokens: raw.promptTokens,
                        completionTokens: raw.completionTokens,
                        totalTokens: raw.totalTokens,
                        promptCacheHitTokens: cached
                    )
                }
                break
            }

            let elapsedMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
            await onExchange?(LLMDebugExchange(
                stage: stage,
                timestamp: startedAt,
                endpoint: endpoint.absoluteString,
                model: model,
                temperature: temperature,
                responseFormatName: formatName,
                messages: messages,
                responseContent: content,
                errorMessage: nil,
                durationMs: elapsedMs,
                usage: tokenUsage,
                finishReason: finishReason
            ))
            return content
        } catch {
            let elapsedMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
            await onExchange?(LLMDebugExchange(
                stage: stage,
                timestamp: startedAt,
                endpoint: endpoint.absoluteString,
                model: model,
                temperature: temperature,
                responseFormatName: formatName,
                messages: messages,
                responseContent: nil,
                errorMessage: error.localizedDescription,
                durationMs: elapsedMs
            ))
            throw error
        }
    }

    static func thinkingParameters(
        for mode: LLMThinkingMode,
        baseURL: URL,
        model: String
    ) -> (thinking: WireThinkingConfig?, reasoningEffort: String?, enableThinking: Bool?) {
        guard mode != .default else {
            return (nil, nil, nil)
        }
        let host = baseURL.host?.lowercased() ?? ""
        let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if host.contains("deepseek.com") || host.contains("volces.com") {
            switch mode {
            case .disabled:
                return (WireThinkingConfig(type: "disabled"), nil, nil)
            case .low:
                return (WireThinkingConfig(type: "enabled"), "low", nil)
            case .default:
                return (nil, nil, nil)
            }
        }

        if host.contains("dashscope") {
            switch mode {
            case .disabled:
                return (nil, nil, false)
            case .low, .default:
                return (nil, nil, nil)
            }
        }

        if host.contains("openai.com") {
            let isReasoningModel = lowerModel.hasPrefix("o1")
                || lowerModel.hasPrefix("o3")
                || lowerModel.hasPrefix("o4")
                || lowerModel.hasPrefix("gpt-5")
            if isReasoningModel {
                return (nil, "low", nil)
            }
        }

        return (nil, nil, nil)
    }

    public enum ResponseFormat: Sendable {
        case jsonObject
        case jsonSchema(JSONSchemaDefinition)

        var wireFormat: WireResponseFormat {
            switch self {
            case .jsonObject:
                return WireResponseFormat(type: "json_object", jsonSchema: nil)
            case let .jsonSchema(definition):
                return WireResponseFormat(
                    type: "json_schema",
                    jsonSchema: WireJSONSchema(
                        name: definition.name,
                        strict: definition.strict,
                        schema: definition.schema
                    )
                )
            }
        }
    }

    private func endpointURL(path: String) -> URL {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if baseURL.path.hasSuffix("/") {
            return baseURL.appendingPathComponent(cleanPath)
        }
        return baseURL.appendingPathComponent(cleanPath)
    }

    private func executeWithRetry(request: URLRequest) async throws -> Data {
        var lastError: Error?

        for attempt in 0 ... maxRetries {
            if attempt > 0 {
                let delay = baseRetryDelaySeconds * pow(2.0, Double(attempt - 1))
                let nanos = UInt64(delay * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanos)
            }

            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw IntegrationError.networkError("Non-HTTP response received")
                }

                if (200 ..< 300).contains(httpResponse.statusCode) {
                    return data
                }

                let bodyString = String(data: data, encoding: .utf8) ?? ""
                let error = IntegrationError.httpError(statusCode: httpResponse.statusCode, body: bodyString)
                if Self.isRetryableStatusCode(httpResponse.statusCode), attempt < maxRetries {
                    lastError = error
                    continue
                }
                throw error
            } catch let error as IntegrationError {
                throw error
            } catch let urlError as URLError {
                let wrapped = IntegrationError.networkError(urlError.localizedDescription)
                if Self.isRetryableURLError(urlError), attempt < maxRetries {
                    lastError = wrapped
                    continue
                }
                throw wrapped
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw IntegrationError.networkError(error.localizedDescription)
            }
        }

        throw lastError ?? IntegrationError.networkError("Request failed after retries")
    }

    private static func isRetryableStatusCode(_ statusCode: Int) -> Bool {
        statusCode == 429 || (500 ... 599).contains(statusCode)
    }

    private static func isRetryableURLError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private static func extractJSONPayload(from content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else {
            return trimmed
        }
        var lines = trimmed.components(separatedBy: .newlines)
        if !lines.isEmpty {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let temperature: Double
    let maxTokens: Int?
    let responseFormat: WireResponseFormat?
    let thinking: WireThinkingConfig?
    let reasoningEffort: String?
    let enableThinking: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
        case thinking
        case reasoningEffort = "reasoning_effort"
        case enableThinking = "enable_thinking"
    }
}

struct WireThinkingConfig: Encodable {
    let type: String
}

struct WireResponseFormat: Encodable {
    let type: String
    let jsonSchema: WireJSONSchema?

    enum CodingKeys: String, CodingKey {
        case type
        case jsonSchema = "json_schema"
    }
}

struct WireJSONSchema: Encodable {
    let name: String
    let strict: Bool
    let schema: [String: AnySendable]
}

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }
    struct Usage: Decodable {
        struct PromptTokensDetails: Decodable {
            let cachedTokens: Int?

            enum CodingKeys: String, CodingKey {
                case cachedTokens = "cached_tokens"
            }
        }

        let promptTokens: Int
        let completionTokens: Int
        let totalTokens: Int
        let promptCacheHitTokens: Int?
        let promptTokensDetails: PromptTokensDetails?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
            case promptCacheHitTokens = "prompt_cache_hit_tokens"
            case promptTokensDetails = "prompt_tokens_details"
        }
    }
    let choices: [Choice]
    let usage: Usage?
}
