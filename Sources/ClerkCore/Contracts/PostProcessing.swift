import Foundation

public enum RecordingCategory: String, Codable, Sendable, CaseIterable {
    case personalNote
    case oneOnOne
    case meeting
    case lecture
}

public struct ActionItem: Codable, Sendable, Equatable {
    public let description: String
    public let owner: String?
    public let due: String?

    public init(description: String, owner: String? = nil, due: String? = nil) {
        self.description = description
        self.owner = owner
        self.due = due
    }
}

public struct SpeakerProfile: Codable, Sendable, Equatable {
    public let id: String
    public let inferredName: String
    public let roleDescription: String

    public init(id: String, inferredName: String, roleDescription: String) {
        self.id = id
        self.inferredName = inferredName
        self.roleDescription = roleDescription
    }
}

public struct OrganizedTurn: Codable, Sendable, Equatable {
    public let speaker: String
    public let timeRange: String?
    public let content: String

    public init(speaker: String, timeRange: String? = nil, content: String) {
        self.speaker = speaker
        self.timeRange = timeRange
        self.content = content
    }
}

public struct OrganizedSection: Codable, Sendable, Equatable {
    public let title: String
    public let timeRange: String?
    public let turns: [OrganizedTurn]

    public init(title: String, timeRange: String? = nil, turns: [OrganizedTurn] = []) {
        self.title = title
        self.timeRange = timeRange
        self.turns = turns
    }
}

public enum RecordingTitleHelper {
    public static func isMachineGeneratedTitle(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return true
        }
        let isoPattern = #"^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?$"#
        if trimmed.range(of: isoPattern, options: .regularExpression) != nil {
            return true
        }
        let stemPattern = #"^\d{8}[ _]\d{6}(?:-[A-Fa-f0-9]{4,})?$"#
        return trimmed.range(of: stemPattern, options: .regularExpression) != nil
    }

    public static func preferredFileBaseName(sourceTitle: String?, fallbackTitle: String) -> String {
        if let sourceTitle = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty,
           !isMachineGeneratedTitle(sourceTitle) {
            return sourceTitle
        }
        let trimmedFallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedFallback.isEmpty ? "Untitled" : trimmedFallback
    }

    public static func preferredArchiveTitle(
        summaryTitle: String?,
        sourceTitle: String?,
        recordedAt: Date,
        timeZone: TimeZone = .current,
        maxBaseLength: Int = 68
    ) -> String {
        let base = pickArchiveBaseTitle(summaryTitle: summaryTitle, sourceTitle: sourceTitle)
        let sanitizedBase = LocalMarkdownArchive.sanitizeFilename(base, maxLength: maxBaseLength)
        let dateSuffix = "(\(formatArchiveDate(recordedAt, timeZone: timeZone)))"
        if sanitizedBase.hasSuffix(dateSuffix) {
            return sanitizedBase
        }
        return "\(sanitizedBase)\(dateSuffix)"
    }

    public static func preferredDocumentTitle(
        summaryTitle: String?,
        sourceTitle: String?,
        recordedAt: Date,
        timeZone: TimeZone = .current,
        maxBaseLength: Int = 68
    ) -> String {
        let rawBase = pickArchiveBaseTitle(summaryTitle: summaryTitle, sourceTitle: sourceTitle)
        let cleanBase = rawBase
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let truncated = String(cleanBase.prefix(maxBaseLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = truncated.isEmpty ? "Untitled" : truncated
        let dateSuffix = "(\(formatArchiveDate(recordedAt, timeZone: timeZone)))"
        if safeBase.hasSuffix(dateSuffix) {
            return safeBase
        }
        return "\(safeBase)\(dateSuffix)"
    }

    private static func pickArchiveBaseTitle(summaryTitle: String?, sourceTitle: String?) -> String {
        if let summary = summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        if let source = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !source.isEmpty {
            return source
        }
        return "Untitled"
    }

    private static func formatArchiveDate(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

public struct RecordingContext: Codable, Sendable, Equatable {
    public let recordingID: String
    public let sourceTitle: String?
    public let recordedAt: Date
    public let duration: Double
    public let sourceID: String
    public let debugOutputDirectory: String?

    enum CodingKeys: String, CodingKey {
        case recordingID
        case sourceTitle
        case recordedAt
        case duration
        case sourceID
        case debugOutputDirectory
    }

    public init(
        recordingID: String,
        sourceTitle: String? = nil,
        recordedAt: Date,
        duration: Double,
        sourceID: String,
        debugOutputDirectory: String? = nil
    ) {
        self.recordingID = recordingID
        self.sourceTitle = sourceTitle
        self.recordedAt = recordedAt
        self.duration = duration
        self.sourceID = sourceID
        self.debugOutputDirectory = debugOutputDirectory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.recordingID = try container.decode(String.self, forKey: .recordingID)
        self.sourceTitle = try container.decodeIfPresent(String.self, forKey: .sourceTitle)
        self.recordedAt = try container.decode(Date.self, forKey: .recordedAt)
        self.duration = try container.decode(Double.self, forKey: .duration)
        self.sourceID = try container.decode(String.self, forKey: .sourceID)
        self.debugOutputDirectory = try container.decodeIfPresent(String.self, forKey: .debugOutputDirectory)
    }
}

public struct MeetingArtifact: Codable, Sendable, Equatable {
    public let recordingID: String
    public let title: String
    public let sourceTitle: String?
    public let category: RecordingCategory
    public let recordedAt: Date
    public let duration: Double
    public let summary: String
    public let actionItems: [ActionItem]
    public let decisions: [String]
    public let keyTopics: [String]
    public let speakerProfiles: [SpeakerProfile]
    public let organizedSections: [OrganizedSection]
    public let summaryDiscussionMarkdown: String?
    public let correctionNotes: String?
    public let cleanedTranscript: [SpeakerSegment]
    public let rawTranscript: [SpeakerSegment]
    public let hasAISummary: Bool

    enum CodingKeys: String, CodingKey {
        case recordingID
        case title
        case sourceTitle
        case category
        case recordedAt
        case duration
        case summary
        case actionItems
        case decisions
        case keyTopics
        case speakerProfiles
        case organizedSections
        case summaryDiscussionMarkdown
        case correctionNotes
        case cleanedTranscript
        case rawTranscript
        case hasAISummary
    }

    public init(
        recordingID: String,
        title: String,
        sourceTitle: String? = nil,
        category: RecordingCategory,
        recordedAt: Date,
        duration: Double,
        summary: String,
        actionItems: [ActionItem] = [],
        decisions: [String] = [],
        keyTopics: [String] = [],
        speakerProfiles: [SpeakerProfile] = [],
        organizedSections: [OrganizedSection] = [],
        summaryDiscussionMarkdown: String? = nil,
        correctionNotes: String? = nil,
        cleanedTranscript: [SpeakerSegment],
        rawTranscript: [SpeakerSegment],
        hasAISummary: Bool = true
    ) {
        self.recordingID = recordingID
        self.title = title
        self.sourceTitle = sourceTitle
        self.category = category
        self.recordedAt = recordedAt
        self.duration = duration
        self.summary = summary
        self.actionItems = actionItems
        self.decisions = decisions
        self.keyTopics = keyTopics
        self.speakerProfiles = speakerProfiles
        self.organizedSections = organizedSections
        self.summaryDiscussionMarkdown = summaryDiscussionMarkdown
        self.correctionNotes = correctionNotes
        self.cleanedTranscript = cleanedTranscript
        self.rawTranscript = rawTranscript
        self.hasAISummary = hasAISummary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.recordingID = try container.decode(String.self, forKey: .recordingID)
        self.title = try container.decode(String.self, forKey: .title)
        self.sourceTitle = try container.decodeIfPresent(String.self, forKey: .sourceTitle)
        self.category = try container.decode(RecordingCategory.self, forKey: .category)
        self.recordedAt = try container.decode(Date.self, forKey: .recordedAt)
        self.duration = try container.decode(Double.self, forKey: .duration)
        self.summary = try container.decode(String.self, forKey: .summary)
        self.actionItems = try container.decodeIfPresent([ActionItem].self, forKey: .actionItems) ?? []
        self.decisions = try container.decodeIfPresent([String].self, forKey: .decisions) ?? []
        self.keyTopics = try container.decodeIfPresent([String].self, forKey: .keyTopics) ?? []
        self.speakerProfiles = try container.decodeIfPresent([SpeakerProfile].self, forKey: .speakerProfiles) ?? []
        self.organizedSections = try container.decodeIfPresent([OrganizedSection].self, forKey: .organizedSections) ?? []
        self.summaryDiscussionMarkdown = try container.decodeIfPresent(String.self, forKey: .summaryDiscussionMarkdown)
        self.correctionNotes = try container.decodeIfPresent(String.self, forKey: .correctionNotes)
        self.cleanedTranscript = try container.decodeIfPresent([SpeakerSegment].self, forKey: .cleanedTranscript) ?? []
        self.rawTranscript = try container.decodeIfPresent([SpeakerSegment].self, forKey: .rawTranscript) ?? []
        let decodedHasAISummary = try container.decodeIfPresent(Bool.self, forKey: .hasAISummary)
        self.hasAISummary = decodedHasAISummary ?? !self.summary.hasPrefix("仅本地转写模式")
    }
}

public protocol PostProcessor: Sendable {
    var id: String { get }
    func process(
        transcript: AlignedTranscript,
        context: RecordingContext
    ) async throws -> MeetingArtifact
}
