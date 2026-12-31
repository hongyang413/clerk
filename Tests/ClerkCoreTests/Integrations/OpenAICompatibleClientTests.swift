import Foundation
import os
import Testing
@testable import ClerkCore

@Suite("Integrations: OpenAICompatibleClient")
struct IntegrationsOpenAIClientTests {
    @Test func testConnectionUsesCustomBaseURLAndBearerToken() async throws {
        let captured = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
        let session = MockURLProtocol.makeSession { request in
            captured.withLock { $0 = request }
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: ["data": [["id": "gpt-4o-mini"]]]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://custom.example.com/v1/",
            apiKey: "sk-test-123",
            model: "gpt-4o-mini",
            session: session,
            maxRetries: 1,
            baseRetryDelaySeconds: 0.01
        )

        try await client.testConnection()

        let request = try #require(captured.withLock { $0 })
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://custom.example.com/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-123")
    }

    @Test func structuredOutputRetriesOn429AndDecodesJSON() async throws {
        struct SampleOutput: Decodable, Equatable, Sendable {
            let answer: String
            let count: Int
        }

        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let session = MockURLProtocol.makeSession { request in
            let currentAttempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }

            if currentAttempt < 3 {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    statusCode: 429,
                    jsonObject: ["error": ["message": "rate limited"]]
                )
            }

            let bodyData = MockURLProtocol.requestBodyData(from: request)!
            let bodyJSON = try JSONSerialization.jsonObject(with: bodyData) as! [String: Any]
            #expect(bodyJSON["model"] as? String == "deepseek-chat")
            let responseFormat = bodyJSON["response_format"] as? [String: Any]
            #expect(responseFormat?["type"] as? String == "json_schema")

            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                statusCode: 200,
                jsonObject: [
                    "choices": [
                        [
                            "message": [
                                "content": "```json\n{\"answer\":\"ok\",\"count\":42}\n```"
                            ]
                        ]
                    ]
                ]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.deepseek.com/v1",
            apiKey: "sk-deepseek",
            model: "deepseek-chat",
            session: session,
            maxRetries: 3,
            baseRetryDelaySeconds: 0.01
        )

        let schema = JSONSchemaDefinition(
            name: "sample_output",
            schema: [
                "type": .string("object"),
                "properties": .object([
                    "answer": .object(["type": .string("string")]),
                    "count": .object(["type": .string("integer")]),
                ]),
                "required": .array([.string("answer"), .string("count")]),
            ]
        )

        let result: SampleOutput = try await client.completeStructured(
            messages: [ChatMessage(role: "user", content: "hello")],
            schema: schema
        )

        #expect(attempts.withLock { $0 } == 3)
        #expect(result == SampleOutput(answer: "ok", count: 42))
    }

    @Test func nonRetryable401FailsImmediately() async throws {
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let session = MockURLProtocol.makeSession { request in
            attempts.withLock { $0 += 1 }
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                statusCode: 401,
                jsonObject: ["error": "unauthorized"]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.openai.com/v1",
            apiKey: "bad-key",
            model: "gpt-4o-mini",
            session: session,
            maxRetries: 3,
            baseRetryDelaySeconds: 0.01
        )

        await #expect(throws: IntegrationError.self) {
            try await client.testConnection()
        }
        #expect(attempts.withLock { $0 } == 1)
    }

    @Test func thinkingParametersMapPerProviderAndFinishReasonIsRecorded() async throws {
        let deepSeekURL = URL(string: "https://api.deepseek.com/v1")!
        let dsDisabled = OpenAICompatibleClient.thinkingParameters(for: .disabled, baseURL: deepSeekURL, model: "deepseek-flash")
        #expect(dsDisabled.thinking?.type == "disabled")
        #expect(dsDisabled.reasoningEffort == nil)
        #expect(dsDisabled.enableThinking == nil)

        let dsLow = OpenAICompatibleClient.thinkingParameters(for: .low, baseURL: deepSeekURL, model: "deepseek-flash")
        #expect(dsLow.thinking?.type == "enabled")
        #expect(dsLow.reasoningEffort == "low")
        #expect(dsLow.enableThinking == nil)

        let dsDefault = OpenAICompatibleClient.thinkingParameters(for: .default, baseURL: deepSeekURL, model: "deepseek-flash")
        #expect(dsDefault.thinking == nil && dsDefault.reasoningEffort == nil && dsDefault.enableThinking == nil)

        let volcURL = URL(string: "https://ark.cn-beijing.volces.com/api/v3")!
        #expect(OpenAICompatibleClient.thinkingParameters(for: .disabled, baseURL: volcURL, model: "ep-1").thinking?.type == "disabled")
        #expect(OpenAICompatibleClient.thinkingParameters(for: .low, baseURL: volcURL, model: "ep-1").reasoningEffort == "low")

        let dashURL = URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1")!
        #expect(OpenAICompatibleClient.thinkingParameters(for: .disabled, baseURL: dashURL, model: "qwen-plus").enableThinking == false)
        #expect(OpenAICompatibleClient.thinkingParameters(for: .low, baseURL: dashURL, model: "qwen-plus").enableThinking == nil)

        let openAIURL = URL(string: "https://api.openai.com/v1")!
        #expect(OpenAICompatibleClient.thinkingParameters(for: .disabled, baseURL: openAIURL, model: "o3-mini").reasoningEffort == "low")
        #expect(OpenAICompatibleClient.thinkingParameters(for: .low, baseURL: openAIURL, model: "gpt-4o-mini").reasoningEffort == nil)

        let customURL = URL(string: "https://my-proxy.internal/v1")!
        let customParams = OpenAICompatibleClient.thinkingParameters(for: .disabled, baseURL: customURL, model: "deepseek-flash")
        #expect(customParams.thinking == nil && customParams.reasoningEffort == nil && customParams.enableThinking == nil)

        let recordedFinishReason = OSAllocatedUnfairLock<String?>(initialState: nil)
        let session = MockURLProtocol.makeSession { request in
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "choices": [
                        [
                            "message": ["content": "truncated-reply"],
                            "finish_reason": "length",
                        ]
                    ]
                ]
            )
        }
        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.deepseek.com/v1",
            apiKey: "sk-test",
            model: "deepseek-flash",
            session: session,
            maxRetries: 0,
            onExchange: { ex in recordedFinishReason.withLock { $0 = ex.finishReason } }
        )
        _ = try await client.completeChat(messages: [ChatMessage(role: "user", content: "hi")], thinkingMode: .disabled)
        #expect(recordedFinishReason.withLock { $0 } == "length")
    }

    @Test func thinkingModeFallsBackAutomaticallyOnHTTP400() async throws {
        let capturedBodies = OSAllocatedUnfairLock<[String]>(initialState: [])
        let session = MockURLProtocol.makeSession { request in
            let body = MockURLProtocol.requestBodyData(from: request).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let attempt = capturedBodies.withLock { arr -> Int in
                arr.append(body)
                return arr.count
            }
            if attempt == 1 {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    statusCode: 400,
                    jsonObject: ["error": ["message": "unknown field: thinking"]]
                )
            }
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "choices": [
                        [
                            "message": ["content": "ok-after-400-fallback"],
                            "finish_reason": "stop",
                        ]
                    ]
                ]
            )
        }
        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.deepseek.com/v1",
            apiKey: "sk-test",
            model: "deepseek-flash",
            session: session,
            maxRetries: 0
        )
        let reply = try await client.completeChat(
            messages: [ChatMessage(role: "user", content: "hi")],
            thinkingMode: .disabled
        )
        #expect(reply == "ok-after-400-fallback")
        let bodies = capturedBodies.withLock { $0 }
        #expect(bodies.count == 2)
        #expect(bodies[0].contains("\"thinking\""))
        #expect(!bodies[1].contains("\"thinking\""))
    }
}
