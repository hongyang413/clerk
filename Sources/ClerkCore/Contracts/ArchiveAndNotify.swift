import Foundation

public struct ArchiveRecord: Codable, Sendable, Equatable {
    public let targetID: String
    public let title: String
    public let location: String
    public let externalID: String?

    public init(
        targetID: String,
        title: String,
        location: String,
        externalID: String? = nil
    ) {
        self.targetID = targetID
        self.title = title
        self.location = location
        self.externalID = externalID
    }
}

public protocol ArchiveTarget: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// Whether this target requires an AI-generated summary (`artifact.hasAISummary == true`).
    var requiresAISummary: Bool { get }
    func validateConfig() async throws
    func archive(artifact: MeetingArtifact) async throws -> ArchiveRecord
}

public extension ArchiveTarget {
    var requiresAISummary: Bool { false }
}

public protocol Notifier: Sendable {
    var id: String { get }
    var displayName: String { get }
    func validateConfig() async throws
    func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws
    func sendTest() async throws
}
