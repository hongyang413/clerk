import Foundation

public enum IntegrationError: Error, Sendable, LocalizedError, Equatable {
    case invalidConfiguration(String)
    case invalidURL(String)
    case httpError(statusCode: Int, body: String)
    case decodingError(String)
    case emptyResponse(String)
    case apiError(code: Int, message: String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(message):
            return "Invalid configuration: \(message)"
        case let .invalidURL(url):
            return "Invalid URL: \(url)"
        case let .httpError(statusCode, body):
            let preview = body.prefix(300)
            return "HTTP \(statusCode): \(preview)"
        case let .decodingError(message):
            return "Failed to decode response: \(message)"
        case let .emptyResponse(message):
            return "Empty response: \(message)"
        case let .apiError(code, message):
            return "API error (\(code)): \(message)"
        case let .networkError(message):
            return "Network error: \(message)"
        }
    }
}
