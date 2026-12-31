import Foundation

public enum SummarySpeakerSanitizer: Sendable {
    private static let trailingSuspectedRegex = try? NSRegularExpression(
        pattern: #"\s*[（(]\s*疑似\s*[）)]\s*$"#
    )
    private static let parentheticalIDRegex = try? NSRegularExpression(
        pattern: #"\s*[（(]\s*(?:原\s*)?`?(S\d+(?:\s*[/、,，\s]\s*S\d+)*)`?\s*等?\s*[）)]"#
    )
    private static let bareSpeakerIDRegex = try? NSRegularExpression(
        pattern: #"S\d+"#
    )
    private static let storagePrefixRegex = try? NSRegularExpression(
        pattern: #"(?:aws|amazon|oss)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let storageSuffixRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:桶|存储|bucket|协议)"#,
        options: [.caseInsensitive]
    )
    private static let metaParentheticalRegex = try? NSRegularExpression(
        pattern: #"[（(][^）()]*[）)]"#
    )
    private static let metaMarkerRegex = try? NSRegularExpression(
        pattern: #"对照参考词表|参考词表确认|在第\s*\d+\s*段|在\s*\d+\s*段|原\s*ASR|声纹漂移|声纹误拆|多次称呼|直接称呼"#
    )
    private static let repeatedPunctRegex = try? NSRegularExpression(
        pattern: #"([。；，、：])\1+"#
    )

    public static func canonicalNameMap(
        from profiles: [SpeakerProfile],
        knownCompactIDs: Set<String>
    ) -> [String: String] {
        var map: [String: String] = [:]
        for profile in profiles {
            let sid = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty, knownCompactIDs.isEmpty || knownCompactIDs.contains(sid) else { continue }
            var clean = profile.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
            clean = stripTrailingSuspected(from: clean)
            if !knownCompactIDs.isEmpty {
                clean = stripParentheticalSpeakerIDs(in: clean, knownCompactIDs: knownCompactIDs)
            }
            clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && clean != sid {
                map[sid] = clean
            }
        }
        return map
    }

    public static func stripParentheticalSpeakerIDs(
        in text: String,
        knownCompactIDs: Set<String>
    ) -> String {
        guard !text.isEmpty,
              !knownCompactIDs.isEmpty,
              let regex = parentheticalIDRegex else {
            return text
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let idGroup = nsText.substring(with: match.range(at: 1))
            let tokens = extractSpeakerTokens(from: idGroup)
            guard !tokens.isEmpty, tokens.allSatisfy({ knownCompactIDs.contains($0) }) else {
                continue
            }
            var replacementRange = match.range
            let beforeEnd = replacementRange.location
            var afterStart = replacementRange.location + replacementRange.length
            while afterStart < mutable.length {
                let ch = mutable.character(at: afterStart)
                if ch == 0x20 || ch == 0x09 {
                    afterStart += 1
                } else {
                    break
                }
            }
            let hasLeftASCIIWord = beforeEnd > 0 && isASCIIWord(mutable.character(at: beforeEnd - 1))
            let hasRightASCIIWord = afterStart < mutable.length && isASCIIWord(mutable.character(at: afterStart))
            if hasLeftASCIIWord && hasRightASCIIWord {
                replacementRange.length = afterStart - replacementRange.location
                mutable.replaceCharacters(in: replacementRange, with: " ")
            } else {
                replacementRange.length = afterStart - replacementRange.location
                mutable.replaceCharacters(in: replacementRange, with: "")
            }
        }
        return mutable as String
    }

    public static func replaceBareSpeakerIDs(
        in text: String,
        idToName: [String: String]
    ) -> String {
        guard !text.isEmpty,
              !idToName.isEmpty,
              let regex = bareSpeakerIDRegex else {
            return text
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        var replacedNames = Set<String>()

        for match in matches.reversed() {
            let range = match.range
            let token = nsText.substring(with: range)
            guard let replacement = idToName[token], !replacement.isEmpty else {
                continue
            }
            if isBoundaryBlocked(in: nsText, range: range) {
                continue
            }
            if isStorageTermContext(in: nsText, range: range) {
                continue
            }
            mutable.replaceCharacters(in: range, with: replacement)
            replacedNames.insert(replacement)
        }

        var result = mutable as String
        if !replacedNames.isEmpty {
            result = collapseAdjacentDuplicateNames(in: result, names: replacedNames)
        }
        return result
    }

    public static func sanitizeOwner(
        _ rawOwner: String?,
        idToName: [String: String],
        knownCompactIDs: Set<String>
    ) -> String? {
        guard let rawOwner else { return nil }
        let trimmed = rawOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = stripParentheticalSpeakerIDs(in: trimmed, knownCompactIDs: knownCompactIDs)
        let replaced = replaceBareSpeakerIDs(in: stripped, idToName: idToName)
        let final = replaced.trimmingCharacters(in: .whitespacesAndNewlines)
        return final.isEmpty ? nil : final
    }

    public static func sanitizeBodyText(
        _ text: String,
        idToName: [String: String],
        knownCompactIDs: Set<String>
    ) -> String {
        guard !text.isEmpty else { return text }
        let stripped = stripParentheticalSpeakerIDs(in: text, knownCompactIDs: knownCompactIDs)
        return replaceBareSpeakerIDs(in: stripped, idToName: idToName)
    }

    public static func sanitizeRoleDescription(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let parenRegex = metaParentheticalRegex,
              let markerRegex = metaMarkerRegex else {
            return trimmed
        }

        let nsText = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = parenRegex.matches(in: trimmed, options: [], range: fullRange)
        guard !matches.isEmpty else { return trimmed }

        let mutable = NSMutableString(string: trimmed)
        var modified = false
        for match in matches.reversed() {
            let content = nsText.substring(with: match.range)
            let contentRange = NSRange(location: 0, length: (content as NSString).length)
            if markerRegex.firstMatch(in: content, options: [], range: contentRange) != nil {
                mutable.replaceCharacters(in: match.range, with: "")
                modified = true
            }
        }

        guard modified else { return trimmed }

        var cleaned = mutable as String
        cleaned = cleaned.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        if let repeatedPunctRegex {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = repeatedPunctRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "$1")
        }
        cleaned = cleaned.replacingOccurrences(of: #"\s+([。；，、：])"#, with: "$1", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "；，、：")))
        return cleaned
    }

    // MARK: - Private Helpers

    private static func stripTrailingSuspected(from name: String) -> String {
        guard let regex = trailingSuspectedRegex else { return name }
        let range = NSRange(location: 0, length: (name as NSString).length)
        return regex.stringByReplacingMatches(in: name, options: [], range: range, withTemplate: "")
    }

    private static func extractSpeakerTokens(from raw: String) -> [String] {
        guard let regex = bareSpeakerIDRegex else { return [] }
        let nsRaw = raw as NSString
        let range = NSRange(location: 0, length: nsRaw.length)
        return regex.matches(in: raw, options: [], range: range).map { nsRaw.substring(with: $0.range) }
    }

    private static func isBoundaryBlocked(in text: NSString, range: NSRange) -> Bool {
        if range.location > 0 {
            let prev = text.character(at: range.location - 1)
            if isASCIIWordOrDotOrHyphen(prev) {
                return true
            }
        }
        let end = range.location + range.length
        if end < text.length {
            let next = text.character(at: end)
            if isASCIIWord(next) {
                return true
            }
        }
        return false
    }

    private static func isStorageTermContext(in text: NSString, range: NSRange) -> Bool {
        let prefixStart = max(0, range.location - 16)
        let prefixRange = NSRange(location: prefixStart, length: range.location - prefixStart)
        if prefixRange.length > 0, let storagePrefixRegex {
            let prefix = text.substring(with: prefixRange)
            let pRange = NSRange(location: 0, length: (prefix as NSString).length)
            if storagePrefixRegex.firstMatch(in: prefix, options: [], range: pRange) != nil {
                return true
            }
        }

        let end = range.location + range.length
        let suffixLen = min(16, text.length - end)
        if suffixLen > 0, let storageSuffixRegex {
            let suffix = text.substring(with: NSRange(location: end, length: suffixLen))
            let sRange = NSRange(location: 0, length: (suffix as NSString).length)
            if storageSuffixRegex.firstMatch(in: suffix, options: [], range: sRange) != nil {
                return true
            }
        }

        return false
    }

    private static func collapseAdjacentDuplicateNames(in text: String, names: Set<String>) -> String {
        var result = text
        for name in names.sorted(by: { $0.count > $1.count }) {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let pattern = "\(escaped)(?:\\s*[/、]\\s*\(escaped))+"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let nsResult = result as NSString
                let range = NSRange(location: 0, length: nsResult.length)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: name)
            }
        }
        return result
    }

    private static func isASCIIWord(_ codeUnit: unichar) -> Bool {
        (codeUnit >= 0x30 && codeUnit <= 0x39) // 0-9
            || (codeUnit >= 0x41 && codeUnit <= 0x5A) // A-Z
            || (codeUnit >= 0x61 && codeUnit <= 0x7A) // a-z
            || codeUnit == 0x5F // _
    }

    private static func isASCIIWordOrDotOrHyphen(_ codeUnit: unichar) -> Bool {
        isASCIIWord(codeUnit) || codeUnit == 0x2E || codeUnit == 0x2D // . or -
    }
}
