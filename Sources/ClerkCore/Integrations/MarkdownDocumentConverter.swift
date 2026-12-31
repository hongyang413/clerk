import Foundation

// MARK: - Platform-Agnostic Push Document IR

public enum PushTextEmphasis: Sendable, Equatable {
    case normal
    case muted
    case accent
    case warning
}

public struct PushInlineSpan: Sendable, Equatable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var strikethrough: Bool
    public var inlineCode: Bool
    public var linkURL: String?
    public var emphasis: PushTextEmphasis

    public init(
        text: String,
        bold: Bool = false,
        italic: Bool = false,
        strikethrough: Bool = false,
        inlineCode: Bool = false,
        linkURL: String? = nil,
        emphasis: PushTextEmphasis = .normal
    ) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.strikethrough = strikethrough
        self.inlineCode = inlineCode
        self.linkURL = linkURL
        self.emphasis = emphasis
    }

    public func hasSameStyle(as other: PushInlineSpan) -> Bool {
        bold == other.bold
            && italic == other.italic
            && strikethrough == other.strikethrough
            && inlineCode == other.inlineCode
            && linkURL == other.linkURL
            && emphasis == other.emphasis
    }
}

public enum PushCalloutTone: Sendable, Equatable {
    case info
    case summary
    case note
}

public enum PushDocumentNode: Sendable, Equatable {
    case heading(level: Int, spans: [PushInlineSpan])
    case paragraph(spans: [PushInlineSpan])
    case bulletItem(spans: [PushInlineSpan], children: [PushDocumentNode])
    case orderedItem(spans: [PushInlineSpan], children: [PushDocumentNode])
    case todoItem(done: Bool, spans: [PushInlineSpan])
    case quote(children: [PushDocumentNode])
    case callout(tone: PushCalloutTone, emoji: String, children: [PushDocumentNode])
    case codeBlock(language: String?, code: String)
    case divider
    case table(headers: [[PushInlineSpan]], rows: [[[PushInlineSpan]]])
}

public struct PushDocument: Sendable, Equatable {
    public let title: String
    public let nodes: [PushDocumentNode]

    public init(title: String, nodes: [PushDocumentNode]) {
        self.title = title
        self.nodes = nodes
    }
}

public protocol PushDocumentRenderer: Sendable {
    associatedtype Output
    func render(_ document: PushDocument) -> Output
}

// MARK: - Markdown Parser

public enum MarkdownDocumentParser {
    // MARK: Inline Parsing

    public static func parseInline(_ raw: String, allowRelativeLinks: Bool = false) -> [PushInlineSpan] {
        guard !raw.isEmpty else { return [] }
        var spans: [PushInlineSpan] = []
        var buffer = ""
        let chars = Array(raw)
        var i = 0

        func flushBuffer() {
            if !buffer.isEmpty {
                appendSpan(PushInlineSpan(text: buffer), to: &spans)
                buffer = ""
            }
        }

        while i < chars.count {
            let ch = chars[i]

            // Backslash escape for Markdown punctuation
            if ch == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "*" || next == "`" || next == "[" || next == "]" || next == "~" || next == "_" || next == "\\" {
                    buffer.append(next)
                    i += 2
                    continue
                }
            }

            // Inline code: `...`
            if ch == "`", let close = findClosing(chars, from: i + 1, marker: "`") {
                let codeText = String(chars[(i + 1) ..< close])
                if !codeText.isEmpty {
                    flushBuffer()
                    appendSpan(PushInlineSpan(text: codeText, inlineCode: true), to: &spans)
                    i = close + 1
                    continue
                }
            }

            // Hyperlink: [label](http://...|https://...) or relative ./ when allowed
            if ch == "[", let parsedLink = parseLink(chars, from: i, allowRelativeLinks: allowRelativeLinks) {
                flushBuffer()
                for child in parseInline(parsedLink.label, allowRelativeLinks: allowRelativeLinks) {
                    var styled = child
                    styled.linkURL = parsedLink.url
                    appendSpan(styled, to: &spans)
                }
                i = parsedLink.nextIndex
                continue
            }

            // Bold: **...**
            if ch == "*", i + 1 < chars.count, chars[i + 1] == "*",
               let close = findClosingDouble(chars, from: i + 2, marker: "*") {
                let inner = String(chars[(i + 2) ..< close])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flushBuffer()
                    for child in parseInline(inner, allowRelativeLinks: allowRelativeLinks) {
                        var styled = child
                        styled.bold = true
                        appendSpan(styled, to: &spans)
                    }
                    i = close + 2
                    continue
                }
            }

            // Bold: __...__
            if ch == "_", i + 1 < chars.count, chars[i + 1] == "_",
               let close = findClosingDouble(chars, from: i + 2, marker: "_") {
                let inner = String(chars[(i + 2) ..< close])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flushBuffer()
                    for child in parseInline(inner, allowRelativeLinks: allowRelativeLinks) {
                        var styled = child
                        styled.bold = true
                        appendSpan(styled, to: &spans)
                    }
                    i = close + 2
                    continue
                }
            }

            // Strikethrough: ~~...~~
            if ch == "~", i + 1 < chars.count, chars[i + 1] == "~",
               let close = findClosingDouble(chars, from: i + 2, marker: "~") {
                let inner = String(chars[(i + 2) ..< close])
                if !inner.isEmpty {
                    flushBuffer()
                    for child in parseInline(inner, allowRelativeLinks: allowRelativeLinks) {
                        var styled = child
                        styled.strikethrough = true
                        appendSpan(styled, to: &spans)
                    }
                    i = close + 2
                    continue
                }
            }

            // Italic: *...*
            if ch == "*",
               i + 1 < chars.count,
               chars[i + 1] != " ",
               chars[i + 1] != "*",
               let close = findClosingSingleItalic(chars, from: i + 1) {
                let inner = String(chars[(i + 1) ..< close])
                if !inner.isEmpty, !inner.hasSuffix(" ") {
                    flushBuffer()
                    for child in parseInline(inner, allowRelativeLinks: allowRelativeLinks) {
                        var styled = child
                        styled.italic = true
                        appendSpan(styled, to: &spans)
                    }
                    i = close + 1
                    continue
                }
            }

            buffer.append(ch)
            i += 1
        }

        flushBuffer()
        return spans
    }

    public static func parseInlineWithLeadInHighlight(_ raw: String, allowRelativeLinks: Bool = false) -> [PushInlineSpan] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Do not override explicit bold markup already authored in text
        if trimmed.contains("**") || trimmed.contains("__") {
            return parseInline(trimmed, allowRelativeLinks: allowRelativeLinks)
        }

        if let range = matchLeadInPrefix(trimmed) {
            let prefix = String(trimmed[trimmed.startIndex ..< range.upperBound])
            let rest = String(trimmed[range.upperBound...])
            var spans: [PushInlineSpan] = [PushInlineSpan(text: prefix, bold: true)]
            for span in parseInline(rest, allowRelativeLinks: allowRelativeLinks) {
                appendSpan(span, to: &spans)
            }
            return spans
        }

        return parseInline(trimmed, allowRelativeLinks: allowRelativeLinks)
    }

    public static func parseHeadingInline(_ raw: String, allowRelativeLinks: Bool = false) -> [PushInlineSpan] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Match trailing timestamp like `[00:00 - 02:12]`, `[01:02:03 - 01:15:00]`, or `[00:00]`
        let pattern = #"\s*(?:`(\[\d{1,2}:\d{2}(?::\d{2})?(?:\s*-\s*\d{1,2}:\d{2}(?::\d{2})?)?\])`|(\[\d{1,2}:\d{2}(?::\d{2})?(?:\s*-\s*\d{1,2}:\d{2}(?::\d{2})?)?\]))\s*$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let fullRange = Range(match.range, in: trimmed) {
            let captureRange = Range(match.range(at: 1), in: trimmed) ?? Range(match.range(at: 2), in: trimmed)
            if let captureRange {
                let timestamp = String(trimmed[captureRange])
                let mainPart = String(trimmed[..<fullRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                var spans = parseInline(mainPart, allowRelativeLinks: allowRelativeLinks)
                if !spans.isEmpty {
                    appendSpan(PushInlineSpan(text: " "), to: &spans)
                }
                appendSpan(PushInlineSpan(text: timestamp, inlineCode: true, emphasis: .muted), to: &spans)
                return spans
            }
        }

        return parseInline(trimmed, allowRelativeLinks: allowRelativeLinks)
    }

    // MARK: Summary Splitting

    public static func splitSummaryItems(_ summary: String) -> [String] {
        let lines = summary
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return [] }
        if lines.count > 1 {
            return lines.map { stripLeadingNumericMarker($0) }
        }

        let single = lines[0]
        // Split inline numbered clauses like "1）...。2）...。", "1) ... 2) ...", "(1)... (2)...", "1、...。2、...", "1. ...。2. ..." (never splitting decimals like 3.5)
        let pattern = #"(?:^|\s+|(?<=[。；;！？!]))(?:\(\d{1,2}\)|（\d{1,2}）|\d{1,2}[）\)、]|\d{1,2}\.(?!\d))\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [single]
        }
        let matches = regex.matches(in: single, range: NSRange(single.startIndex..., in: single))
        guard matches.count >= 2 else {
            return [single]
        }

        var items: [String] = []
        for idx in 0 ..< matches.count {
            guard let markerRange = Range(matches[idx].range, in: single) else { continue }
            let start = markerRange.upperBound
            let end: String.Index
            if idx + 1 < matches.count, let nextRange = Range(matches[idx + 1].range, in: single) {
                end = nextRange.lowerBound
            } else {
                end = single.endIndex
            }
            let item = String(single[start ..< end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !item.isEmpty {
                items.append(item)
            }
        }

        return items.isEmpty ? [single] : items
    }

    // MARK: Block Parsing

    public static func parseMarkdownBlocks(_ markdown: String, headingLevelOffset: Int = 0, allowRelativeLinks: Bool = false) -> [PushDocumentNode] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var nodes: [PushDocumentNode] = []
        var i = 0

        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block: ```lang
            if trimmed.hasPrefix("```") {
                let langRaw = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let language = langRaw.isEmpty ? nil : langRaw
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let lineTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if lineTrimmed.hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                nodes.append(.codeBlock(language: language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Horizontal rule: ---, ***, ___
            if isHorizontalRule(trimmed) {
                nodes.append(.divider)
                i += 1
                continue
            }

            // ATX Heading: # ... ####
            if let heading = parseHeadingLine(trimmed, offset: headingLevelOffset, allowRelativeLinks: allowRelativeLinks) {
                nodes.append(heading)
                i += 1
                continue
            }

            // Markdown pipe table
            if i + 1 < lines.count, isTableRow(trimmed), isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let headerCells = splitTableRow(trimmed).map { parseInline($0, allowRelativeLinks: allowRelativeLinks) }
                var bodyRows: [[[PushInlineSpan]]] = []
                i += 2
                while i < lines.count {
                    let rowTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !isTableRow(rowTrimmed) {
                        break
                    }
                    bodyRows.append(splitTableRow(rowTrimmed).map { parseInline($0, allowRelativeLinks: allowRelativeLinks) })
                    i += 1
                }
                nodes.append(.table(headers: headerCells, rows: bodyRows))
                continue
            }

            // Blockquote: > ...
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var content = String(qTrimmed.dropFirst())
                    if content.hasPrefix(" ") {
                        content = String(content.dropFirst())
                    }
                    quoteLines.append(content)
                    i += 1
                }
                let children = parseMarkdownBlocks(quoteLines.joined(separator: "\n"), headingLevelOffset: 0, allowRelativeLinks: allowRelativeLinks)
                nodes.append(.quote(children: children))
                continue
            }

            // Task list item: - [ ] / - [x] / * [ ] / * [x]
            if let todo = parseTodoLine(trimmed, allowRelativeLinks: allowRelativeLinks) {
                nodes.append(todo)
                i += 1
                continue
            }

            // Unordered or ordered list block (with indentation-based nesting)
            if parseListItemLine(rawLine) != nil {
                var listLines: [String] = []
                while i < lines.count {
                    let lRaw = lines[i]
                    let lTrimmed = lRaw.trimmingCharacters(in: .whitespaces)
                    if lTrimmed.isEmpty { break }
                    if parseTodoLine(lTrimmed, allowRelativeLinks: allowRelativeLinks) != nil { break }
                    if parseListItemLine(lRaw) == nil { break }
                    listLines.append(lRaw)
                    i += 1
                }
                nodes.append(contentsOf: buildNestedListNodes(from: listLines, allowRelativeLinks: allowRelativeLinks))
                continue
            }

            // Standard paragraph
            nodes.append(.paragraph(spans: parseInline(trimmed, allowRelativeLinks: allowRelativeLinks)))
            i += 1
        }

        return nodes
    }

    // MARK: Private Helpers

    private static func appendSpan(_ span: PushInlineSpan, to spans: inout [PushInlineSpan]) {
        guard !span.text.isEmpty else { return }
        if var last = spans.last, last.hasSameStyle(as: span) {
            last.text += span.text
            spans[spans.count - 1] = last
        } else {
            spans.append(span)
        }
    }

    private static func findClosing(_ chars: [Character], from start: Int, marker: Character) -> Int? {
        var idx = start
        while idx < chars.count {
            if chars[idx] == marker {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func findClosingDouble(_ chars: [Character], from start: Int, marker: Character) -> Int? {
        var idx = start
        while idx + 1 < chars.count {
            if chars[idx] == marker, chars[idx + 1] == marker {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func findClosingSingleItalic(_ chars: [Character], from start: Int) -> Int? {
        var idx = start
        while idx < chars.count {
            if chars[idx] == "*",
               (idx + 1 >= chars.count || chars[idx + 1] != "*"),
               (idx == start || chars[idx - 1] != "*") {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func parseLink(_ chars: [Character], from start: Int, allowRelativeLinks: Bool = false) -> (label: String, url: String, nextIndex: Int)? {
        var idx = start + 1
        var labelEnd: Int?
        while idx < chars.count {
            if chars[idx] == "]" {
                labelEnd = idx
                break
            }
            idx += 1
        }
        guard let closeBracket = labelEnd,
              closeBracket + 1 < chars.count,
              chars[closeBracket + 1] == "(" else {
            return nil
        }
        let urlStart = closeBracket + 2
        var urlIdx = urlStart
        var urlEnd: Int?
        var rawDestination: String?

        if urlIdx < chars.count, chars[urlIdx] == "<" {
            var angleIdx = urlIdx + 1
            while angleIdx < chars.count {
                if chars[angleIdx] == ">" {
                    if angleIdx + 1 < chars.count, chars[angleIdx + 1] == ")" {
                        rawDestination = String(chars[(urlIdx + 1) ..< angleIdx])
                        urlEnd = angleIdx + 1
                    }
                    break
                }
                angleIdx += 1
            }
        } else {
            var parenDepth = 0
            while urlIdx < chars.count {
                let ch = chars[urlIdx]
                if ch == "\\", urlIdx + 1 < chars.count {
                    urlIdx += 2
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                } else if ch == ")" {
                    if parenDepth == 0 {
                        urlEnd = urlIdx
                        break
                    }
                    parenDepth -= 1
                }
                urlIdx += 1
            }
        }

        guard let closeParen = urlEnd else { return nil }
        let label = String(chars[(start + 1) ..< closeBracket])
        let url = (rawDestination ?? String(chars[urlStart ..< closeParen]))
            .replacingOccurrences(of: "\\)", with: ")")
            .replacingOccurrences(of: "\\(", with: "(")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isAllowedExternal = url.hasPrefix("https://") || url.hasPrefix("http://")
        let isAllowedRelative = allowRelativeLinks && url.hasPrefix("./")
        guard !label.isEmpty, isAllowedExternal || isAllowedRelative else {
            return nil
        }
        return (label: label, url: url, nextIndex: closeParen + 1)
    }

    private static func matchLeadInPrefix(_ text: String) -> Range<String.Index>? {
        let pattern = #"^([^：\n\r\[\]`*_]{2,16}(?:：|:\s))(?=\S)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return range
    }

    private static func stripLeadingNumericMarker(_ text: String) -> String {
        let pattern = #"^(?:\(\d{1,2}\)|（\d{1,2}）|\d{1,2}[）\)、]|\d{1,2}\.(?!\d))\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return text
        }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let pattern = #"^(?:-{3,}|\*{3,}|_{3,})$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private static func parseHeadingLine(_ trimmed: String, offset: Int, allowRelativeLinks: Bool = false) -> PushDocumentNode? {
        guard trimmed.hasPrefix("#") else { return nil }
        var hashes = 0
        for ch in trimmed {
            if ch == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard hashes >= 1, hashes <= 6 else { return nil }
        let afterHashes = trimmed.dropFirst(hashes)
        guard afterHashes.hasPrefix(" ") else { return nil }
        let content = String(afterHashes).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        let level = min(max(hashes + offset, 1), 4)
        return .heading(level: level, spans: parseHeadingInline(content, allowRelativeLinks: allowRelativeLinks))
    }

    private static func parseTodoLine(_ trimmed: String, allowRelativeLinks: Bool = false) -> PushDocumentNode? {
        let prefixes: [(prefix: String, done: Bool)] = [
            ("- [ ] ", false),
            ("* [ ] ", false),
            ("- [x] ", true),
            ("- [X] ", true),
            ("* [x] ", true),
            ("* [X] ", true),
        ]
        for entry in prefixes {
            if trimmed.hasPrefix(entry.prefix) {
                let text = String(trimmed.dropFirst(entry.prefix.count)).trimmingCharacters(in: .whitespaces)
                return .todoItem(done: entry.done, spans: parseInline(text, allowRelativeLinks: allowRelativeLinks))
            }
        }
        return nil
    }

    private struct ParsedListLine {
        let indent: Int
        let isOrdered: Bool
        let text: String
    }

    private static func parseListItemLine(_ rawLine: String) -> ParsedListLine? {
        var indent = 0
        var contentStart = rawLine.startIndex
        for idx in rawLine.indices {
            let ch = rawLine[idx]
            if ch == " " {
                indent += 1
            } else if ch == "\t" {
                indent += 2
            } else {
                contentStart = idx
                break
            }
        }
        let remainder = String(rawLine[contentStart...])
        if remainder.hasPrefix("- ") || remainder.hasPrefix("* ") || remainder.hasPrefix("+ ") {
            let text = String(remainder.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return ParsedListLine(indent: indent, isOrdered: false, text: text)
        }
        let orderedPattern = #"^\d{1,3}\.\s+"#
        if let regex = try? NSRegularExpression(pattern: orderedPattern),
           let match = regex.firstMatch(in: remainder, range: NSRange(remainder.startIndex..., in: remainder)),
           let range = Range(match.range, in: remainder) {
            let text = String(remainder[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return ParsedListLine(indent: indent, isOrdered: true, text: text)
        }
        return nil
    }

    private static func buildNestedListNodes(from rawLines: [String], allowRelativeLinks: Bool = false) -> [PushDocumentNode] {
        struct MutableItem {
            let indent: Int
            let isOrdered: Bool
            let spans: [PushInlineSpan]
            var children: [MutableItem] = []

            func freeze() -> PushDocumentNode {
                let frozenChildren = children.map { $0.freeze() }
                if isOrdered {
                    return .orderedItem(spans: spans, children: frozenChildren)
                } else {
                    return .bulletItem(spans: spans, children: frozenChildren)
                }
            }
        }

        let parsed = rawLines.compactMap(parseListItemLine)
        guard !parsed.isEmpty else { return [] }

        var roots: [MutableItem] = []
        // Index path into `roots` to the current ancestor stack
        var stack: [(indent: Int, path: [Int])] = []

        func appendChild(_ item: MutableItem, at path: [Int], in list: inout [MutableItem]) -> Int {
            let head = path[0]
            if path.count == 1 {
                list[head].children.append(item)
                return list[head].children.count - 1
            } else {
                return appendChild(item, at: Array(path.dropFirst()), in: &list[head].children)
            }
        }

        for entry in parsed {
            let item = MutableItem(
                indent: entry.indent,
                isOrdered: entry.isOrdered,
                spans: parseInlineWithLeadInHighlight(entry.text, allowRelativeLinks: allowRelativeLinks)
            )
            while let top = stack.last, entry.indent <= top.indent {
                stack.removeLast()
            }
            if let parent = stack.last {
                let newChildIndex = appendChild(item, at: parent.path, in: &roots)
                stack.append((indent: entry.indent, path: parent.path + [newChildIndex]))
            } else {
                roots.append(item)
                stack.append((indent: entry.indent, path: [roots.count - 1]))
            }
        }

        return roots.map { $0.freeze() }
    }

    private static func isTableRow(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("|") && trimmed.contains("|") && splitTableRow(trimmed).count >= 2
    }

    private static func isTableSeparator(_ trimmed: String) -> Bool {
        let cells = splitTableRow(trimmed)
        guard cells.count >= 2 else { return false }
        return cells.allSatisfy { cell in
            cell.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil
        }
    }

    private static func splitTableRow(_ trimmed: String) -> [String] {
        var line = trimmed
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|") { line.removeLast() }
        return line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - Meeting Summary Document Builder

/// Canonical section order defined by `LocalMarkdownArchive.renderMarkdown`.
/// All push-channel builders (Feishu, future integrations) must preserve this order
/// and only adapt presentation blocks (Callout, Checkbox, Code chips, Divider).
public enum SummaryTemplateSection: CaseIterable, Sendable, Equatable {
    case basicInfo
    case coreConclusions
    case discussionSummary
}

public enum MeetingSummaryDocumentBuilder {
    public static func build(artifact: MeetingArtifact, timeZone: TimeZone = .current) -> PushDocument {
        var nodes: [PushDocumentNode] = []

        // 1. Basic Info (matches LocalMarkdownArchive: 一、基本信息, including 参会角色说明)
        nodes.append(.heading(level: 2, spans: [PushInlineSpan(text: "一、基本信息")]))

        let recordedAtText = formatDate(artifact.recordedAt, format: "yyyy-MM-dd HH:mm", timeZone: timeZone)
        let durationText = LocalMarkdownArchive.formatDuration(artifact.duration)
        let categoryText = categoryDisplayName(artifact.category)

        var metaSpans: [PushInlineSpan] = [
            PushInlineSpan(text: "录制时间：", bold: true),
            PushInlineSpan(text: recordedAtText),
            PushInlineSpan(text: "  |  ", emphasis: .muted),
            PushInlineSpan(text: "音频时长：", bold: true),
            PushInlineSpan(text: durationText),
            PushInlineSpan(text: "  |  ", emphasis: .muted),
            PushInlineSpan(text: "分类：", bold: true),
            PushInlineSpan(text: categoryText),
        ]
        if let sourceTitle = artifact.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            metaSpans.append(PushInlineSpan(text: "  |  ", emphasis: .muted))
            metaSpans.append(PushInlineSpan(text: "原录音：", bold: true))
            metaSpans.append(PushInlineSpan(text: sourceTitle, inlineCode: true, emphasis: .muted))
        }

        var calloutChildren: [PushDocumentNode] = [.paragraph(spans: metaSpans)]
        let topics = artifact.keyTopics
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !topics.isEmpty {
            var topicSpans: [PushInlineSpan] = [PushInlineSpan(text: "关键词：", bold: true)]
            for (idx, topic) in topics.enumerated() {
                if idx > 0 {
                    topicSpans.append(PushInlineSpan(text: " "))
                }
                topicSpans.append(PushInlineSpan(text: topic, inlineCode: true, emphasis: .accent))
            }
            calloutChildren.append(.paragraph(spans: topicSpans))
        }
        nodes.append(.callout(tone: .info, emoji: "memo", children: calloutChildren))

        // Speaker Profiles inside Section 1 (grouped & deduplicated, preserving raw ID code chips)
        let groupedProfiles = LocalMarkdownArchive.groupedSpeakerProfiles(artifact.speakerProfiles)
        if !groupedProfiles.isEmpty {
            nodes.append(.heading(level: 3, spans: [PushInlineSpan(text: "参会角色说明")]))
            for profile in groupedProfiles {
                var spans: [PushInlineSpan] = []
                let joinedIDs = profile.ids.joined(separator: "/")
                if !profile.name.isEmpty {
                    spans.append(PushInlineSpan(text: profile.name, bold: true))
                    if !joinedIDs.isEmpty && profile.name != joinedIDs {
                        spans.append(PushInlineSpan(text: " "))
                        spans.append(PushInlineSpan(text: joinedIDs, inlineCode: true, emphasis: .muted))
                    }
                } else if !joinedIDs.isEmpty {
                    spans.append(PushInlineSpan(text: joinedIDs, bold: true, inlineCode: true))
                }
                if !profile.role.isEmpty {
                    spans.append(PushInlineSpan(text: "："))
                    spans.append(contentsOf: MarkdownDocumentParser.parseInline(profile.role))
                }
                if !spans.isEmpty {
                    nodes.append(.bulletItem(spans: spans, children: []))
                }
            }
        }

        // 2. Core Conclusions & Action Items
        nodes.append(.divider)
        nodes.append(.heading(level: 2, spans: [PushInlineSpan(text: "二、核心结论与待办摘要")]))

        // Summary
        nodes.append(.heading(level: 3, spans: [PushInlineSpan(text: "核心摘要")]))
        let summaryItems = MarkdownDocumentParser.splitSummaryItems(artifact.summary)
        if summaryItems.isEmpty {
            nodes.append(.paragraph(spans: [PushInlineSpan(text: "（无）", emphasis: .muted)]))
        } else if summaryItems.count == 1 {
            nodes.append(.callout(
                tone: .summary,
                emoji: "bulb",
                children: [.paragraph(spans: MarkdownDocumentParser.parseInline(summaryItems[0]))]
            ))
        } else {
            let summaryNodes = summaryItems.map { item -> PushDocumentNode in
                .orderedItem(spans: MarkdownDocumentParser.parseInlineWithLeadInHighlight(item), children: [])
            }
            nodes.append(.callout(tone: .summary, emoji: "bulb", children: summaryNodes))
        }

        // Action Items
        nodes.append(.heading(level: 3, spans: [PushInlineSpan(text: "待办事项")]))
        if artifact.actionItems.isEmpty {
            nodes.append(.paragraph(spans: [PushInlineSpan(text: "（无）", emphasis: .muted)]))
        } else {
            for item in artifact.actionItems {
                var spans = MarkdownDocumentParser.parseInline(item.description)
                if let owner = item.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty {
                    spans.append(PushInlineSpan(text: "  "))
                    spans.append(PushInlineSpan(text: "@\(owner)", bold: true, emphasis: .accent))
                }
                if let due = item.due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
                    spans.append(PushInlineSpan(text: "  "))
                    spans.append(PushInlineSpan(text: "截止: \(due)", inlineCode: true, emphasis: .warning))
                }
                nodes.append(.todoItem(done: false, spans: spans))
            }
        }

        // Key Decisions
        nodes.append(.heading(level: 3, spans: [PushInlineSpan(text: "关键决策")]))
        if artifact.decisions.isEmpty {
            nodes.append(.paragraph(spans: [PushInlineSpan(text: "（无）", emphasis: .muted)]))
        } else {
            for decision in artifact.decisions {
                nodes.append(.bulletItem(
                    spans: MarkdownDocumentParser.parseInlineWithLeadInHighlight(decision),
                    children: []
                ))
            }
        }

        // 3. Theme Discussion Summary (ONLY summary, NEVER raw/full dialogue transcript)
        if let discussion = artifact.summaryDiscussionMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines),
           !discussion.isEmpty {
            nodes.append(.divider)
            nodes.append(.heading(level: 2, spans: [PushInlineSpan(text: "三、主题讨论精要")]))
            let containsH2 = discussion
                .components(separatedBy: .newlines)
                .contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("## ") }
            let offset = containsH2 ? 1 : 0
            nodes.append(contentsOf: MarkdownDocumentParser.parseMarkdownBlocks(discussion, headingLevelOffset: offset))
        } else if !artifact.organizedSections.isEmpty {
            nodes.append(.divider)
            nodes.append(.heading(level: 2, spans: [PushInlineSpan(text: "三、主题讨论精要")]))
            for (index, section) in artifact.organizedSections.enumerated() {
                var headingSpans: [PushInlineSpan] = [
                    PushInlineSpan(text: "\(index + 1). \(section.title)"),
                ]
                if let time = section.timeRange?.trimmingCharacters(in: .whitespacesAndNewlines), !time.isEmpty {
                    headingSpans.append(PushInlineSpan(text: " "))
                    headingSpans.append(PushInlineSpan(text: "[\(time)]", inlineCode: true, emphasis: .muted))
                }
                nodes.append(.heading(level: 3, spans: headingSpans))

                for turn in section.turns {
                    var spans: [PushInlineSpan] = [PushInlineSpan(text: turn.speaker, bold: true)]
                    if let time = turn.timeRange?.trimmingCharacters(in: .whitespacesAndNewlines), !time.isEmpty {
                        spans.append(PushInlineSpan(text: " "))
                        spans.append(PushInlineSpan(text: "[\(time)]", inlineCode: true, emphasis: .muted))
                    }
                    spans.append(PushInlineSpan(text: "："))
                    spans.append(contentsOf: MarkdownDocumentParser.parseInline(turn.content))
                    nodes.append(.paragraph(spans: spans))
                }
            }
        }

        return PushDocument(title: artifact.title, nodes: nodes)
    }

    private static func formatDate(_ date: Date, format: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func categoryDisplayName(_ category: RecordingCategory) -> String {
        switch category {
        case .personalNote: return "个人速记"
        case .oneOnOne: return "1v1 沟通"
        case .meeting: return "多人会议"
        case .lecture: return "讲座学习"
        }
    }
}
