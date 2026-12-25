import ClerkCore
import Foundation

public struct NullDiarizationProvider: DiarizationProvider, Sendable {
    public let id: String = "null"

    public init() {}

    public func load() async throws {}

    public func unload() async {}

    public func diarize(wavURL: URL, options: DiarizationOptions) async throws -> [SpeakerTurn] {
        []
    }
}
