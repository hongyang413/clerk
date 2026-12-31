import Foundation

// MARK: - Shared Knowledge Context (Invariants across all AI execution modes)

public struct PostProcessingKnowledgeContext: Sendable, Equatable {
    public let domainGlossary: [String]
    public let archiveContextMarkdown: String?

    public init(
        domainGlossary: [String] = [],
        archiveContextMarkdown: String? = nil
    ) {
        var seen = Set<String>()
        self.domainGlossary = domainGlossary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let trimmedArchive = archiveContextMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.archiveContextMarkdown = (trimmedArchive?.isEmpty == false) ? trimmedArchive : nil
    }

    /// Builds a bounded, read-only Markdown summary snapshot from recent archive summaries.
    /// Shared by both `LocalAgentPostProcessor` (written as `archive_context.md`) and
    /// `WorkflowPostProcessor` (inlined into Stage 2 speaker-role inference).
    public static func buildArchiveSnapshotMarkdown(
        from archiveDirectoryURL: URL,
        maxFiles: Int = 12,
        maxTotalChars: Int = 9_000,
        perFileLimit: Int = 700,
        excludingSourceTitle: String? = nil,
        excludingRecordedAt: Date? = nil
    ) -> String? {
        let fileManager = FileManager.default
        guard maxFiles > 0, maxTotalChars > 0, perFileLimit > 0,
              fileManager.fileExists(atPath: archiveDirectoryURL.path) else {
            return nil
        }

        var mdFiles: [(url: URL, modified: Date)] = []
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .contentModificationDateKey,
            .isHiddenKey,
        ]

        func collect(in dir: URL, depth: Int) {
            guard depth <= 2,
                  let entries = try? fileManager.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: Array(keys),
                      options: [.skipsHiddenFiles]
                  ) else {
                return
            }
            for entry in entries {
                guard let values = try? entry.resourceValues(forKeys: keys) else { continue }
                if values.isDirectory == true {
                    if entry.lastPathComponent == "_debug" {
                        continue
                    }
                    collect(in: entry, depth: depth + 1)
                } else if values.isRegularFile == true,
                          entry.pathExtension.lowercased() == "md" {
                    let filename = entry.lastPathComponent
                    if filename.contains("_对话实录") {
                        continue
                    }
                    mdFiles.append((url: entry, modified: values.contentModificationDate ?? .distantPast))
                }
            }
        }

        collect(in: archiveDirectoryURL, depth: 0)
        guard !mdFiles.isEmpty else { return nil }

        mdFiles.sort { $0.modified > $1.modified }

        let excludedSource = excludingSourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excludedRecordedAtText: String? = excludingRecordedAt.map { date in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }

        var sections: [String] = []
        var totalChars = 0
        var includedCount = 0
        var seenRecordKeys = Set<String>()

        for item in mdFiles {
            guard includedCount < maxFiles, totalChars < maxTotalChars else { break }
            guard let content = try? String(contentsOf: item.url, encoding: .utf8) else { continue }
            var trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let meta = parseArchiveMetadata(from: trimmed)
            if let excludedRecordedAtText,
               let docRecordedAt = meta.recordedAt,
               docRecordedAt == excludedRecordedAtText {
                if let excludedSource, !excludedSource.isEmpty {
                    if meta.sourceTitle == excludedSource {
                        continue
                    }
                } else {
                    continue
                }
            }

            if let docRecordedAt = meta.recordedAt, !docRecordedAt.isEmpty {
                let dedupKey = "\(meta.sourceTitle ?? "")|\(docRecordedAt)"
                if !seenRecordKeys.insert(dedupKey).inserted {
                    continue
                }
            }

            if let discussionRange = trimmed.range(of: "## 三、主题讨论精要") {
                trimmed = String(trimmed[..<discussionRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
            }

            let cleaned = cleanArchiveExcerpt(trimmed)
            guard !cleaned.isEmpty else { continue }

            let title = item.url.deletingPathExtension().lastPathComponent
            let remaining = maxTotalChars - totalChars
            let excerptLimit = min(perFileLimit, max(0, remaining - 32))
            guard excerptLimit > 0 else { break }
            let excerpt = String(cleaned.prefix(excerptLimit))
            let section = "## \(title)\n\(excerpt)"
            sections.append(section)
            totalChars += section.count
            includedCount += 1
        }

        guard !sections.isEmpty else { return nil }
        return "# 历史纪要只读摘要副本\n\n" + sections.joined(separator: "\n\n---\n\n") + "\n"
    }

    private static let archiveOriginalSpeakerIDRegex = try? NSRegularExpression(
        pattern: #"\s*[（(]\s*原\s*`?S\d+(?:\s*[/、,，\s]\s*S\d+)*`?\s*[）)]"#
    )

    private static func parseArchiveMetadata(from markdown: String) -> (sourceTitle: String?, recordedAt: String?) {
        var sourceTitle: String?
        var recordedAt: String?

        for rawLine in markdown.components(separatedBy: .newlines).prefix(40) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- **原始录音**：") {
                let value = String(line.dropFirst("- **原始录音**：".count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`")))
                if !value.isEmpty {
                    sourceTitle = value
                }
            } else if line.hasPrefix("- **录制时间**：") {
                let value = String(line.dropFirst("- **录制时间**：".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    recordedAt = value
                }
            }
            if sourceTitle != nil && recordedAt != nil {
                break
            }
        }
        return (sourceTitle, recordedAt)
    }

    private static func cleanArchiveExcerpt(_ markdown: String) -> String {
        var lines: [String] = []
        var lastWasBlank = false

        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("> 完整精校对话实录：") {
                continue
            }
            if trimmed.isEmpty {
                if !lastWasBlank && !lines.isEmpty {
                    lines.append("")
                    lastWasBlank = true
                }
                continue
            }
            var processed = rawLine
            if let regex = archiveOriginalSpeakerIDRegex {
                let range = NSRange(location: 0, length: (processed as NSString).length)
                processed = regex.stringByReplacingMatches(in: processed, options: [], range: range, withTemplate: "")
            }
            lines.append(processed)
            lastWasBlank = false
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Unified Speaker Role Inference Specification

public struct SpeakerMappingDraft: Sendable, Equatable {
    public let speakerId: String
    public let canonicalGroup: String
    public let evidence: String?
    public let inferredName: String
    public let roleDescription: String

    public init(
        speakerId: String,
        canonicalGroup: String,
        evidence: String? = nil,
        inferredName: String,
        roleDescription: String
    ) {
        self.speakerId = speakerId
        self.canonicalGroup = canonicalGroup
        self.evidence = evidence
        self.inferredName = inferredName
        self.roleDescription = roleDescription
    }
}

public enum SpeakerRoleInferenceSpec: Sendable {
    public enum GlossaryPurpose: Sendable {
        case correction
        case speakerInference
    }

    public static func formatGlossaryPromptBlock(
        _ glossary: [String],
        purpose: GlossaryPurpose
    ) -> String {
        guard !glossary.isEmpty else { return "" }
        let joined = glossary.joined(separator: "、")
        switch purpose {
        case .correction:
            return """

            参考词表（仅用于确认已知专有名词的标准写法；禁止将词表词作为待替换源词，禁止把原文中语义成立的其他实体强行改写为词表词）：
            \(joined)
            """
        case .speakerInference:
            return """

            参考人名与职务词表（仅用于统一标准写法与结合对话线索交叉核验，不得脱离对话证据直接套用）：
            \(joined)
            """
        }
    }

    public static func formatInlineArchiveContextBlock(_ markdown: String?) -> String {
        guard let trimmed = markdown?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return ""
        }
        return """

        近期历史纪要参会人参考索引（仅作背景辅助，严禁在当前会议无对应线索时强行套用历史人名）：
        \(trimmed)
        """
    }

    public static func speakerMappingPromptRules(
        knownCompactIDs: [String],
        usesArchiveFile: Bool
    ) -> String {
        let coverage = knownCompactIDs.isEmpty ? "S0、S1..." : knownCompactIDs.joined(separator: "、")
        let archiveRef = usesArchiveFile
            ? "及 `archive_context.md`（若存在）"
            : "及近期历史纪要参会人参考索引（若有）"
        return """
        `speakerMappings`：必须覆盖全部短编号（\(coverage)）。判定为同一人的多个编号，赋予相同的 `canonicalGroup`（如 `G1`、`G2`）和相同的 `inferredName`。
          - `evidence`（仅内部核验，不展示在总结中）：简要记录该说话人的称呼交互线索、发言职责定位，以及与参考词表\(archiveRef)的核验结论。
          - `inferredName`（≤12 字，正文复用）：
            - 仅当对话交互能明确将姓名/称谓绑定到该发言人本身（如自称、直接呼唤并由其回应、或上下文明确指认其发言归属）时，才赋予具体姓名或称谓；若命中词表则优先采用词表标准写法。
            - 严格区分「发言人」与「对话中被提及的对象」：仅作为讨论对象被提及的人名，不得仅凭词表存在、话题关联或发言语气归属给任何说话人。
            - 证据不足时宁缺毋滥，使用简短且互不冲突的职能或角色代称，不无据猜测，不加“疑似”，不含 `S0`/`S1` 编号。
          - `roleDescription`：仅用 1 句话客观概括该参会人在本场会议中的职责与定位，不写入推断依据、段落编号或归并过程。
        """
    }
}

// MARK: - Whole-Term Glossary Phonetic Index & Replacement Guardrail

public struct GlossaryPhoneticIndex: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let term: String
        public let syllables: [String]

        public init(term: String, syllables: [String]) {
            self.term = term
            self.syllables = syllables
        }
    }

    public let protectedTerms: Set<String>
    public let entries: [Entry]

    public init(glossary: [String], extraProtectedTerms: Set<String> = []) {
        let protected = GlobalReplacementGuardrail.protectedTerms(from: glossary).union(extraProtectedTerms)
        self.init(protectedTerms: protected)
    }

    public init(protectedTerms: Set<String>) {
        self.protectedTerms = protectedTerms
        var built: [Entry] = []
        for term in protectedTerms {
            guard term.count >= 2,
                  !term.contains(where: { $0 == "（" || $0 == "(" || $0 == "/" }),
                  GlobalReplacementGuardrail.isPureCJK(term) else {
                continue
            }
            let syllables = GlobalReplacementGuardrail.toPinyinSyllables(term)
            guard syllables.count == term.count, !syllables.isEmpty else {
                continue
            }
            built.append(Entry(term: term, syllables: syllables))
        }
        built.sort { lhs, rhs in
            if lhs.term.count != rhs.term.count {
                return lhs.term.count > rhs.term.count
            }
            return lhs.term < rhs.term
        }
        self.entries = built
    }
}

public enum GlobalReplacementGuardrail: Sendable {
    public enum RejectionReason: String, Sendable, Equatable {
        case invalid
        case protectedTerm
        case phoneticallyImplausible
    }

    private static let initialGroups: [Set<String>] = [
        ["z", "zh"],
        ["c", "ch"],
        ["s", "sh"],
        ["n", "l"],
        ["r", "l"],
        ["f", "h"],
        ["j", "q", "x"],
        ["z", "c", "s"],
    ]

    private static let finalGroups: [Set<String>] = [
        ["an", "ang"],
        ["en", "eng"],
        ["in", "ing"],
        ["ian", "iang"],
        ["uan", "uang"],
        ["un", "uen"],
    ]

    private static let twoCharInitials = ["zh", "ch", "sh"]

    public static func protectedTerms(from glossary: [String]) -> Set<String> {
        let separators = CharacterSet(charactersIn: "/、,，")
        var result = Set<String>()
        for rawEntry in glossary {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            result.insert(entry)

            let mainPart: String
            if let parenIndex = entry.firstIndex(where: { $0 == "（" || $0 == "(" }) {
                mainPart = String(entry[..<parenIndex])
            } else {
                mainPart = entry
            }

            for token in mainPart.components(separatedBy: separators) {
                let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.count >= 2 {
                    result.insert(clean)
                }
            }
        }
        return result
    }

    public static func validate(
        from: String,
        to: String,
        protectedTerms: Set<String>
    ) -> RejectionReason? {
        validate(from: from, to: to, index: GlossaryPhoneticIndex(protectedTerms: protectedTerms))
    }

    public static func validate(
        from: String,
        to: String,
        index: GlossaryPhoneticIndex
    ) -> RejectionReason? {
        let cleanFrom = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTo = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanFrom.count >= 2, !cleanTo.isEmpty, cleanFrom != cleanTo else {
            return .invalid
        }
        if index.protectedTerms.contains(cleanFrom) {
            return .protectedTerm
        }
        return validateGlossaryMagnetism(from: cleanFrom, to: cleanTo, index: index)
    }

    public static func validateSegmentReplace(
        target: String,
        replacement: String,
        protectedTerms: Set<String>
    ) -> RejectionReason? {
        validateSegmentReplace(
            target: target,
            replacement: replacement,
            index: GlossaryPhoneticIndex(protectedTerms: protectedTerms)
        )
    }

    public static func validateSegmentReplace(
        target: String,
        replacement: String,
        index: GlossaryPhoneticIndex
    ) -> RejectionReason? {
        guard !target.isEmpty, target != replacement else {
            return .invalid
        }
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        let atomicTerms = index.protectedTerms.filter { term in
            term.count >= 2 && !term.contains(where: { $0 == "（" || $0 == "(" || $0 == "/" })
        }
        if atomicTerms.contains(cleanTarget) && cleanTarget != cleanReplacement {
            return .protectedTerm
        }
        if cleanReplacement.isEmpty {
            return nil
        }
        return validateGlossaryMagnetism(from: cleanTarget, to: cleanReplacement, index: index)
    }

    private static func occurrences(of substring: String, in text: String) -> Int {
        guard !substring.isEmpty else { return 0 }
        return text.components(separatedBy: substring).count - 1
    }

    private static func findRanges(of pattern: [Character], in text: [Character]) -> [Range<Int>] {
        guard !pattern.isEmpty, pattern.count <= text.count else { return [] }
        var ranges: [Range<Int>] = []
        let lastStart = text.count - pattern.count
        var i = 0
        while i <= lastStart {
            if text[i] == pattern[0] {
                var matched = true
                for j in 1 ..< pattern.count where text[i + j] != pattern[j] {
                    matched = false
                    break
                }
                if matched {
                    ranges.append(i ..< (i + pattern.count))
                    i += pattern.count
                    continue
                }
            }
            i += 1
        }
        return ranges
    }

    static func stripCommonPrefixAndSuffix(_ lhs: String, _ rhs: String) -> (fromDiff: String, toDiff: String) {
        let a = Array(lhs)
        let b = Array(rhs)
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (a.count - prefix) && suffix < (b.count - prefix)
            && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let fromDiff = String(a[prefix ..< (a.count - suffix)])
        let toDiff = String(b[prefix ..< (b.count - suffix)])
        return (fromDiff, toDiff)
    }

    /// Whole-term phonetic guardrail scoped strictly to replacements that introduce a glossary term.
    /// Aligns the full glossary term against its corresponding source span without stripping internal shared characters,
    /// enforcing a single unified similarity threshold (`matched / max(|S|, |T|) >= 2/3`).
    private static func validateGlossaryMagnetism(
        from cleanFrom: String,
        to cleanTo: String,
        index: GlossaryPhoneticIndex
    ) -> RejectionReason? {
        guard !index.entries.isEmpty else { return nil }

        let fromChars = Array(cleanFrom)
        let toChars = Array(cleanTo)
        let minLen = min(fromChars.count, toChars.count)

        var rawPrefix = 0
        while rawPrefix < minLen && fromChars[rawPrefix] == toChars[rawPrefix] {
            rawPrefix += 1
        }
        var rawSuffix = 0
        while rawSuffix < (minLen - rawPrefix)
            && fromChars[fromChars.count - 1 - rawSuffix] == toChars[toChars.count - 1 - rawSuffix] {
            rawSuffix += 1
        }

        let editStart = rawPrefix
        let editEnd = toChars.count - rawSuffix
        var coveredToRanges: [Range<Int>] = []

        for entry in index.entries {
            let toCount = occurrences(of: entry.term, in: cleanTo)
            guard toCount > 0, toCount > occurrences(of: entry.term, in: cleanFrom) else {
                continue
            }

            let termChars = Array(entry.term)
            let overlappingRanges = findRanges(of: termChars, in: toChars).filter { tRange in
                if editStart == editEnd {
                    return tRange.lowerBound <= editStart && tRange.upperBound >= editStart
                }
                return tRange.lowerBound < editEnd && tRange.upperBound > editStart
            }

            for tRange in overlappingRanges {
                if coveredToRanges.contains(where: { $0.lowerBound <= tRange.lowerBound && $0.upperBound >= tRange.upperBound }) {
                    continue
                }

                let outerPrefix = min(rawPrefix, tRange.lowerBound)
                let outerSuffix = min(rawSuffix, toChars.count - tRange.upperBound)
                guard outerPrefix + outerSuffix <= fromChars.count else {
                    continue
                }

                let sourceSlice = String(fromChars[outerPrefix ..< (fromChars.count - outerSuffix)])
                let targetSlice = String(toChars[outerPrefix ..< (toChars.count - outerSuffix)])
                if sourceSlice.isEmpty {
                    return .phoneticallyImplausible
                }

                let alignedSource: String
                let targetSyllables: [String]
                if targetSlice == entry.term {
                    alignedSource = sourceSlice
                    targetSyllables = entry.syllables
                } else if sourceSlice.count == targetSlice.count {
                    let srcChars = Array(sourceSlice)
                    let relStart = tRange.lowerBound - outerPrefix
                    let relEnd = tRange.upperBound - outerPrefix
                    alignedSource = String(srcChars[relStart ..< relEnd])
                    targetSyllables = entry.syllables
                } else {
                    guard isPureCJK(sourceSlice), isPureCJK(targetSlice) else {
                        continue
                    }
                    let sliceTargetSyllables = toPinyinSyllables(targetSlice)
                    guard sliceTargetSyllables.count == targetSlice.count, !sliceTargetSyllables.isEmpty else {
                        continue
                    }
                    alignedSource = sourceSlice
                    targetSyllables = sliceTargetSyllables
                }

                guard isPureCJK(alignedSource) else {
                    continue
                }
                let sourceSyllables = toPinyinSyllables(alignedSource)
                guard sourceSyllables.count == alignedSource.count, !sourceSyllables.isEmpty else {
                    continue
                }

                let matched = matchedPhoneticSyllableCount(sourceSyllables, targetSyllables)
                let maxLen = max(sourceSyllables.count, targetSyllables.count)
                if matched * 3 < maxLen * 2 {
                    return .phoneticallyImplausible
                }

                coveredToRanges.append(tRange)
            }
        }

        return nil
    }

    private static func matchedPhoneticSyllableCount(_ lhs: [String], _ rhs: [String]) -> Int {
        if lhs.count == rhs.count {
            return zip(lhs, rhs).reduce(0) { count, pair in
                count + (areSyllablesPhoneticallyClose(pair.0, pair.1) ? 1 : 0)
            }
        }
        // Order-preserving LCS using phonetic closeness as equality
        var prev = Array(repeating: 0, count: rhs.count + 1)
        var curr = Array(repeating: 0, count: rhs.count + 1)
        for i in 1 ... lhs.count {
            curr[0] = 0
            for j in 1 ... rhs.count {
                if areSyllablesPhoneticallyClose(lhs[i - 1], rhs[j - 1]) {
                    curr[j] = prev[j - 1] + 1
                } else {
                    curr[j] = max(prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[rhs.count]
    }

    static func toPinyinSyllables(_ text: String) -> [String] {
        let mutable = NSMutableString(string: text)
        guard CFStringTransform(mutable, nil, kCFStringTransformToLatin, false) else {
            return []
        }
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()
        return latin
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func areSyllablesPhoneticallyClose(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs {
            return true
        }
        if editDistance(lhs, rhs) <= 1 {
            return true
        }
        let (li, lf) = splitInitialFinal(lhs)
        let (ri, rf) = splitInitialFinal(rhs)
        if !li.isEmpty && !ri.isEmpty {
            if li == ri || initialGroups.contains(where: { $0.contains(li) && $0.contains(ri) }) {
                return true
            }
        }
        if !lf.isEmpty && !rf.isEmpty {
            if lf == rf || finalGroups.contains(where: { $0.contains(lf) && $0.contains(rf) }) {
                return true
            }
        }
        return false
    }

    private static func splitInitialFinal(_ syllable: String) -> (String, String) {
        for initStr in twoCharInitials where syllable.hasPrefix(initStr) {
            return (initStr, String(syllable.dropFirst(initStr.count)))
        }
        guard let first = syllable.first else {
            return ("", "")
        }
        if "aeiou".contains(first) {
            return ("", syllable)
        }
        return (String(first), String(syllable.dropFirst()))
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let ac = Array(a)
        let bc = Array(b)
        if ac.isEmpty { return bc.count }
        if bc.isEmpty { return ac.count }
        var prev = Array(0 ... bc.count)
        var curr = Array(repeating: 0, count: bc.count + 1)
        for i in 1 ... ac.count {
            curr[0] = i
            for j in 1 ... bc.count {
                let cost = ac[i - 1] == bc[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        return prev[bc.count]
    }

    static func isPureCJK(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00 ... 0x9FFF, 0x3400 ... 0x4DBF:
                continue
            default:
                return false
            }
        }
        return true
    }
}

// MARK: - Unified Artifact Finalizer

public enum MeetingArtifactFinalizer: Sendable {
    public struct ResolvedSpeakers: Sendable, Equatable {
        public let speakerProfiles: [SpeakerProfile]
        public let groupCanonicalName: [String: String]
        public let groupMemberIDs: [String: [String]]
        public let speakerToGroup: [String: String]
        public let groupDisplayName: [String: String]
        public let canonicalNameMap: [String: String]
        public let evidenceNotes: [String]
    }

    public struct SanitizedSummaryContent: Sendable, Equatable {
        public let summary: String
        public let actionItems: [ActionItem]
        public let decisions: [String]
        public let discussionMarkdown: String?
    }

    public static func resolveSpeakers(
        drafts: [SpeakerMappingDraft],
        knownCompactIDs: [String]
    ) -> ResolvedSpeakers {
        var groupCanonicalName: [String: String] = [:]
        var groupMemberIDs: [String: [String]] = [:]
        var resolvedBySpeaker: [String: SpeakerMappingDraft] = [:]

        for draft in drafts {
            let sid = draft.speakerId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else { continue }
            let rawGroup = draft.canonicalGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            let group = rawGroup.isEmpty ? sid : rawGroup
            if groupCanonicalName[group] == nil {
                let rawName = draft.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
                groupCanonicalName[group] = rawName.isEmpty ? group : rawName
            }
            groupMemberIDs[group, default: []].append(sid)
            let trimmedEvidence = draft.evidence?.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedBySpeaker[sid] = SpeakerMappingDraft(
                speakerId: sid,
                canonicalGroup: group,
                evidence: (trimmedEvidence?.isEmpty == false) ? trimmedEvidence : nil,
                inferredName: groupCanonicalName[group] ?? sid,
                roleDescription: SummarySpeakerSanitizer.sanitizeRoleDescription(draft.roleDescription)
            )
        }

        var speakerProfiles: [SpeakerProfile] = []
        var speakerToGroup: [String: String] = [:]
        var evidenceNotes: [String] = []

        for sid in knownCompactIDs {
            if let mapped = resolvedBySpeaker[sid] {
                let resolvedName = groupCanonicalName[mapped.canonicalGroup] ?? mapped.inferredName
                speakerToGroup[sid] = mapped.canonicalGroup
                speakerProfiles.append(SpeakerProfile(
                    id: sid,
                    inferredName: resolvedName,
                    roleDescription: mapped.roleDescription
                ))
                if let ev = mapped.evidence, !ev.isEmpty {
                    evidenceNotes.append("\(sid) -> \(resolvedName): \(ev)")
                }
            } else {
                speakerToGroup[sid] = sid
                groupCanonicalName[sid] = sid
                groupMemberIDs[sid, default: []].append(sid)
                speakerProfiles.append(SpeakerProfile(id: sid, inferredName: sid, roleDescription: ""))
            }
        }

        var groupDisplayName: [String: String] = [:]
        for (group, members) in groupMemberIDs {
            var seen = Set<String>()
            let uniqueMembers = members
                .filter { seen.insert($0).inserted }
                .sorted(by: TranscriptCompressor.compactSpeakerSort)
            let name = groupCanonicalName[group] ?? group
            if name == uniqueMembers.joined(separator: "/") {
                groupDisplayName[group] = name
            } else {
                groupDisplayName[group] = "\(name)（\(uniqueMembers.joined(separator: "/"))）"
            }
        }

        let canonicalNameMap = SummarySpeakerSanitizer.canonicalNameMap(
            from: speakerProfiles,
            knownCompactIDs: Set(knownCompactIDs)
        )

        return ResolvedSpeakers(
            speakerProfiles: speakerProfiles,
            groupCanonicalName: groupCanonicalName,
            groupMemberIDs: groupMemberIDs,
            speakerToGroup: speakerToGroup,
            groupDisplayName: groupDisplayName,
            canonicalNameMap: canonicalNameMap,
            evidenceNotes: evidenceNotes
        )
    }

    public static func sanitizeSummaryContent(
        summary: String,
        actionItems: [ActionItem],
        decisions: [String],
        discussionMarkdown: String?,
        idToName: [String: String],
        knownCompactIDs: Set<String>
    ) -> SanitizedSummaryContent {
        let sanitizedSummary = SummarySpeakerSanitizer.sanitizeBodyText(
            summary.trimmingCharacters(in: .whitespacesAndNewlines),
            idToName: idToName,
            knownCompactIDs: knownCompactIDs
        )
        let sanitizedActionItems = actionItems.compactMap { item -> ActionItem? in
            let rawDesc = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawDesc.isEmpty else { return nil }
            let desc = SummarySpeakerSanitizer.sanitizeBodyText(
                rawDesc,
                idToName: idToName,
                knownCompactIDs: knownCompactIDs
            )
            let owner = SummarySpeakerSanitizer.sanitizeOwner(
                item.owner,
                idToName: idToName,
                knownCompactIDs: knownCompactIDs
            )
            let due = item.due?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ActionItem(
                description: desc,
                owner: owner,
                due: (due?.isEmpty == false) ? due : nil
            )
        }
        let sanitizedDecisions = decisions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map {
                SummarySpeakerSanitizer.sanitizeBodyText(
                    $0,
                    idToName: idToName,
                    knownCompactIDs: knownCompactIDs
                )
            }
        let trimmedDiscussion = discussionMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitizedDiscussion: String?
        if let trimmedDiscussion, !trimmedDiscussion.isEmpty {
            let cleaned = SummarySpeakerSanitizer.sanitizeBodyText(
                trimmedDiscussion,
                idToName: idToName,
                knownCompactIDs: knownCompactIDs
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            sanitizedDiscussion = cleaned.isEmpty ? nil : cleaned
        } else {
            sanitizedDiscussion = nil
        }

        return SanitizedSummaryContent(
            summary: sanitizedSummary,
            actionItems: sanitizedActionItems,
            decisions: sanitizedDecisions,
            discussionMarkdown: sanitizedDiscussion
        )
    }
}
