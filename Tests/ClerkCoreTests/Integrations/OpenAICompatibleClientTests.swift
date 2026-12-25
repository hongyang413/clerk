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
}
