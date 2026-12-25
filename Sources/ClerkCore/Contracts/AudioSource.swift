import Foundation

public struct DiscoveredAudio: Codable, Sendable, Equatable {
    public let sourceID: String
    public let fileURL: URL
    public let title: String?
    public let recordedAt: Date
    public let contentHash: String
    public let isDeleted: Bool
    public let durationSeconds: Double?

    public init(
        sourceID: String,
        fileURL: URL,
        title: String? = nil,
        recordedAt: Date,
        contentHash: String,
        isDeleted: Bool = false,
        durationSeconds: Double? = nil
    ) {
        self.sourceID = sourceID
        self.fileURL = fileURL
        self.title = title
        self.recordedAt = recordedAt
        self.contentHash = contentHash
        self.isDeleted = isDeleted
        self.durationSeconds = durationSeconds
    }
}

public enum AudioSourceEvent: Sendable, Equatable {
    case discovered(DiscoveredAudio)
    case modified(DiscoveredAudio)
    case removed(sourceID: String)
}

public protocol AudioSource: Sendable {
    var id: String { get }
    func startWatching(onEvent: @escaping @Sendable (AudioSourceEvent) -> Void) async throws
    func stopWatching() async
    func scanSnapshot() async throws -> [DiscoveredAudio]
}

public protocol AudioNormalizer: Sendable {
    /// Converts source audio into 16kHz mono 16-bit PCM WAV at `outputURL` and returns duration in seconds.
    func normalize(sourceURL: URL, outputURL: URL) async throws -> Double
}
