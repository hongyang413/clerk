import Foundation

public enum MarkdownHTMLRenderer {
    // MARK: - Timestamp Parsing

    private static let bareTimestampRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[(\s*\d{1,2}:\d{2}(?::\d{2})?(?:\s*-\s*\d{1,2}:\d{2}(?::\d{2})?)?\s*)\]"#
    )

    private static let exactTimestampRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\[\s*(\d{1,2}:\d{2}(?::\d{2})?)(?:\s*-\s*\d{1,2}:\d{2}(?::\d{2})?)?\s*\]$"#
    )

    /// Parses `[mm:ss]`, `[hh:mm:ss]`, `[mm:ss - mm:ss]`, or `[hh:mm:ss - hh:mm:ss]`
    /// and returns the start time in seconds.
    public static func parseTimestampStartSeconds(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = exactTimestampRegex,
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let startRange = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return parseClockSeconds(String(trimmed[startRange]))
    }

    private static func parseClockSeconds(_ clock: String) -> TimeInterval? {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            let minutes = parts[0]
            let seconds = parts[1]
            guard minutes >= 0, seconds >= 0, seconds < 60 else { return nil }
            return TimeInterval(minutes * 60 + seconds)
        }
        let hours = parts[0]
        let minutes = parts[1]
        let seconds = parts[2]
        guard hours >= 0, minutes >= 0, minutes < 60, seconds >= 0, seconds < 60 else { return nil }
        return TimeInterval(hours * 3600 + minutes * 60 + seconds)
    }

    // MARK: - Preview HTML Document

    public static func renderPreviewHTML(markdown: String, fontScale: Double = 1.0) -> String {
        let clampedScale = min(max(fontScale, 0.85), 1.40)
        let scaleLiteral = String(format: "%.2f", clampedScale)
        let nodes = MarkdownDocumentParser.parseMarkdownBlocks(
            markdown,
            headingLevelOffset: 0,
            allowRelativeLinks: true
        )
        let bodyHTML = renderNodes(nodes, mode: .preview)

        return """
        <!DOCTYPE html>
        <html lang="zh-CN" style="--font-scale: \(scaleLiteral);">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline';">
        <title>Markdown Preview</title>
        <style>
        :root {
            color-scheme: light dark;
            --font-scale: \(scaleLiteral);
            --bg: transparent;
            --fg: rgba(29, 29, 31, 0.94);
            --fg-secondary: rgba(60, 60, 67, 0.72);
            --fg-muted: rgba(60, 60, 67, 0.56);
            --border: rgba(0, 0, 0, 0.10);
            --border-strong: rgba(0, 0, 0, 0.16);
            --surface: rgba(0, 0, 0, 0.035);
            --surface-hover: rgba(0, 122, 255, 0.12);
            --accent: #0066cc;
            --accent-bg: rgba(0, 122, 255, 0.08);
            --accent-border: rgba(0, 122, 255, 0.35);
            --code-bg: rgba(0, 0, 0, 0.055);
            --quote-border: rgba(0, 122, 255, 0.42);
            --quote-bg: rgba(0, 122, 255, 0.045);
            --table-stripe: rgba(0, 0, 0, 0.025);
            --table-header: rgba(0, 0, 0, 0.045);
            --find-bg: rgba(255, 214, 10, 0.48);
            --find-active-bg: rgba(255, 149, 0, 0.85);
            --find-active-fg: #1d1d1f;
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --fg: rgba(245, 245, 247, 0.92);
                --fg-secondary: rgba(235, 235, 245, 0.68);
                --fg-muted: rgba(235, 235, 245, 0.50);
                --border: rgba(255, 255, 255, 0.11);
                --border-strong: rgba(255, 255, 255, 0.18);
                --surface: rgba(255, 255, 255, 0.05);
                --surface-hover: rgba(10, 132, 255, 0.24);
                --accent: #4aa3ff;
                --accent-bg: rgba(10, 132, 255, 0.14);
                --accent-border: rgba(74, 163, 255, 0.42);
                --code-bg: rgba(255, 255, 255, 0.09);
                --quote-border: rgba(74, 163, 255, 0.52);
                --quote-bg: rgba(10, 132, 255, 0.08);
                --table-stripe: rgba(255, 255, 255, 0.03);
                --table-header: rgba(255, 255, 255, 0.065);
                --find-bg: rgba(255, 214, 10, 0.34);
                --find-active-bg: rgba(255, 159, 10, 0.90);
                --find-active-fg: #111111;
            }
        }
        * {
            box-sizing: border-box;
        }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
            font-size: calc(15px * var(--font-scale, 1));
            line-height: 1.72;
            -webkit-font-smoothing: antialiased;
            word-wrap: break-word;
            overflow-wrap: break-word;
        }
        #doc-root {
            max-width: 740px;
            margin: 0 auto;
            padding: 28px 36px 44px;
        }
        #doc-root > :first-child {
            margin-top: 0;
        }
        h1, h2, h3, h4 {
            color: var(--fg);
            font-weight: 650;
            line-height: 1.38;
            letter-spacing: -0.01em;
        }
        h1 {
            font-size: 1.6em;
            margin: 0 0 0.7em;
            padding-bottom: 0.38em;
            border-bottom: 1px solid var(--border);
        }
        h2 {
            font-size: 1.24em;
            margin: 1.6em 0 0.55em;
            padding-bottom: 0.25em;
            border-bottom: 1px solid var(--border);
        }
        h3 {
            font-size: 1.06em;
            margin: 1.3em 0 0.45em;
        }
        h4 {
            font-size: 0.98em;
            margin: 1.1em 0 0.35em;
            color: var(--fg-secondary);
        }
        p {
            margin: 0 0 0.85em;
        }
        ul, ol {
            margin: 0 0 0.9em;
            padding-left: 1.55em;
        }
        li {
            margin: 0.28em 0;
        }
        li > ul, li > ol {
            margin-top: 0.25em;
            margin-bottom: 0.25em;
        }
        ul.todo-list {
            list-style: none;
            padding-left: 0.15em;
        }
        li.todo-item {
            display: flex;
            align-items: flex-start;
            gap: 0.55em;
            margin: 0.38em 0;
        }
        li.todo-item .todo-box {
            flex: 0 0 auto;
            font-size: 1.02em;
            line-height: 1.58;
            color: var(--accent);
            user-select: none;
        }
        li.todo-item.done .todo-text {
            text-decoration: line-through;
            color: var(--fg-muted);
        }
        blockquote {
            margin: 0.9em 0 1.05em;
            padding: 10px 14px;
            border-left: 3px solid var(--quote-border);
            background: var(--quote-bg);
            border-radius: 0 8px 8px 0;
            color: var(--fg-secondary);
        }
        blockquote > :first-child {
            margin-top: 0;
        }
        blockquote > :last-child {
            margin-bottom: 0;
        }
        .callout {
            margin: 0.9em 0 1.05em;
            padding: 11px 14px;
            background: var(--surface);
            border: 1px solid var(--border);
            border-radius: 9px;
        }
        .callout > :first-child {
            margin-top: 0;
        }
        .callout > :last-child {
            margin-bottom: 0;
        }
        code {
            font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, monospace;
            font-size: 0.88em;
            padding: 0.14em 0.4em;
            border-radius: 5px;
            background: var(--code-bg);
        }
        pre {
            margin: 0.95em 0 1.1em;
            padding: 12px 14px;
            border-radius: 8px;
            background: var(--surface);
            border: 1px solid var(--border);
            overflow-x: auto;
            line-height: 1.55;
        }
        pre code {
            padding: 0;
            background: transparent;
            font-size: 0.86em;
        }
        hr {
            border: none;
            border-top: 1px solid var(--border);
            margin: 1.45em 0;
        }
        a {
            color: var(--accent);
            text-decoration: none;
            cursor: pointer;
        }
        a:hover {
            text-decoration: underline;
        }
        a.doc-link {
            font-weight: 550;
            padding: 0.06em 0.32em;
            border-radius: 5px;
            background: var(--accent-bg);
        }
        a.doc-link:hover {
            background: var(--surface-hover);
            text-decoration: none;
        }
        a.ts-badge {
            display: inline-block;
            font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, monospace;
            font-size: 0.82em;
            font-weight: 550;
            line-height: 1.35;
            padding: 0.12em 0.48em;
            margin: 0 0.15em;
            border-radius: 999px;
            color: var(--accent);
            background: var(--accent-bg);
            border: 1px solid var(--accent-border);
            vertical-align: baseline;
            transition: background-color 0.12s ease;
        }
        a.ts-badge:hover {
            background: var(--surface-hover);
            text-decoration: none;
        }
        .table-wrap {
            margin: 1em 0 1.15em;
            overflow-x: auto;
            border: 1px solid var(--border);
            border-radius: 8px;
        }
        table {
            width: 100%;
            border-collapse: collapse;
            font-size: 0.92em;
        }
        th, td {
            text-align: left;
            padding: 8px 12px;
            border-bottom: 1px solid var(--border);
            vertical-align: top;
        }
        th {
            background: var(--table-header);
            font-weight: 600;
        }
        tr:last-child td {
            border-bottom: none;
        }
        tbody tr:nth-child(even) {
            background: var(--table-stripe);
        }
        mark.clerk-find {
            background: var(--find-bg);
            color: inherit;
            border-radius: 3px;
            padding: 0 1px;
        }
        mark.clerk-find.active {
            background: var(--find-active-bg);
            color: var(--find-active-fg);
            box-shadow: 0 0 0 1px rgba(255, 149, 0, 0.5);
        }
        .empty-state {
            color: var(--fg-muted);
            text-align: center;
            padding: 48px 0;
        }
        </style>
        </head>
        <body>
        <article id="doc-root">
        \(bodyHTML.isEmpty ? "<p class=\"empty-state\">（文档内容为空）</p>" : bodyHTML)
        </article>
        <script>
        (function() {
            var findMarks = [];
            var findIndex = -1;

            window.clerkSetFontScale = function(scale) {
                var clamped = Math.max(0.85, Math.min(1.40, Number(scale) || 1.0));
                document.documentElement.style.setProperty('--font-scale', clamped.toFixed(2));
            };

            window.clerkClearFind = function() {
                var root = document.getElementById('doc-root');
                if (!root) {
                    findMarks = [];
                    findIndex = -1;
                    return { total: 0, current: 0 };
                }
                for (var i = 0; i < findMarks.length; i++) {
                    var mark = findMarks[i];
                    if (mark && mark.parentNode) {
                        var parent = mark.parentNode;
                        parent.replaceChild(document.createTextNode(mark.textContent || ''), mark);
                        parent.normalize();
                    }
                }
                findMarks = [];
                findIndex = -1;
                return { total: 0, current: 0 };
            };

            function activateCurrent() {
                for (var i = 0; i < findMarks.length; i++) {
                    findMarks[i].classList.remove('active');
                }
                if (findMarks.length === 0 || findIndex < 0) {
                    return { total: 0, current: 0 };
                }
                var active = findMarks[findIndex];
                active.classList.add('active');
                active.scrollIntoView({ behavior: 'smooth', block: 'center' });
                return { total: findMarks.length, current: findIndex + 1 };
            }

            window.clerkFind = function(query) {
                window.clerkClearFind();
                var q = (query || '').trim();
                if (!q) {
                    return { total: 0, current: 0 };
                }
                var root = document.getElementById('doc-root');
                if (!root) {
                    return { total: 0, current: 0 };
                }
                var needle = q.toLowerCase();
                var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
                var textNodes = [];
                var node;
                while ((node = walker.nextNode())) {
                    if (!node.nodeValue || !node.nodeValue.toLowerCase().includes(needle)) {
                        continue;
                    }
                    var parentTag = node.parentNode && node.parentNode.nodeName;
                    if (parentTag === 'SCRIPT' || parentTag === 'STYLE') {
                        continue;
                    }
                    textNodes.push(node);
                }

                for (var i = 0; i < textNodes.length; i++) {
                    var textNode = textNodes[i];
                    var value = textNode.nodeValue || '';
                    var lower = value.toLowerCase();
                    var start = 0;
                    var pos = lower.indexOf(needle, start);
                    if (pos === -1) continue;

                    var frag = document.createDocumentFragment();
                    while (pos !== -1) {
                        if (pos > start) {
                            frag.appendChild(document.createTextNode(value.slice(start, pos)));
                        }
                        var mark = document.createElement('mark');
                        mark.className = 'clerk-find';
                        mark.textContent = value.slice(pos, pos + q.length);
                        frag.appendChild(mark);
                        findMarks.push(mark);
                        start = pos + q.length;
                        pos = lower.indexOf(needle, start);
                    }
                    if (start < value.length) {
                        frag.appendChild(document.createTextNode(value.slice(start)));
                    }
                    if (textNode.parentNode) {
                        textNode.parentNode.replaceChild(frag, textNode);
                    }
                }

                if (findMarks.length > 0) {
                    findIndex = 0;
                    return activateCurrent();
                }
                return { total: 0, current: 0 };
            };

            window.clerkFindStep = function(delta) {
                if (findMarks.length === 0) {
                    return { total: 0, current: 0 };
                }
                var step = Number(delta) || 0;
                findIndex = (findIndex + step + findMarks.length) % findMarks.length;
                return activateCurrent();
            };
        })();
        </script>
        </body>
        </html>
        """
    }

    // MARK: - Clean Clipboard HTML Fragment (No Scripts / No Pseudo-Links / No Theme Overrides)

    public static func renderClipboardHTMLFragment(markdown: String) -> String {
        let nodes = MarkdownDocumentParser.parseMarkdownBlocks(
            markdown,
            headingLevelOffset: 0,
            allowRelativeLinks: true
        )
        return renderNodes(nodes, mode: .clipboard)
    }

    // MARK: - Clean Plain Text

    public static func renderPlainText(markdown: String) -> String {
        let nodes = MarkdownDocumentParser.parseMarkdownBlocks(
            markdown,
            headingLevelOffset: 0,
            allowRelativeLinks: true
        )
        return renderPlainTextNodes(nodes, indentLevel: 0)
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    // MARK: - HTML Node Rendering

    private enum HTMLRenderMode {
        case preview
        case clipboard
    }

    private static func renderNodes(_ nodes: [PushDocumentNode], mode: HTMLRenderMode) -> String {
        var html: [String] = []
        var i = 0

        while i < nodes.count {
            switch nodes[i] {
            case .bulletItem:
                var items: [String] = []
                while i < nodes.count, case let .bulletItem(spans, children) = nodes[i] {
                    items.append(renderListItem(spans: spans, children: children, mode: mode))
                    i += 1
                }
                html.append("<ul>\n\(items.joined(separator: "\n"))\n</ul>")

            case .orderedItem:
                var items: [String] = []
                while i < nodes.count, case let .orderedItem(spans, children) = nodes[i] {
                    items.append(renderListItem(spans: spans, children: children, mode: mode))
                    i += 1
                }
                html.append("<ol>\n\(items.joined(separator: "\n"))\n</ol>")

            case .todoItem:
                var items: [String] = []
                while i < nodes.count, case let .todoItem(done, spans) = nodes[i] {
                    let box = done ? "☑" : "☐"
                    let inlineHTML = renderSpans(spans, mode: mode)
                    switch mode {
                    case .preview:
                        let doneClass = done ? " done" : ""
                        items.append("<li class=\"todo-item\(doneClass)\"><span class=\"todo-box\">\(box)</span><span class=\"todo-text\">\(inlineHTML)</span></li>")
                    case .clipboard:
                        if done {
                            items.append("<li>\(box) <s>\(inlineHTML)</s></li>")
                        } else {
                            items.append("<li>\(box) \(inlineHTML)</li>")
                        }
                    }
                    i += 1
                }
                switch mode {
                case .preview:
                    html.append("<ul class=\"todo-list\">\n\(items.joined(separator: "\n"))\n</ul>")
                case .clipboard:
                    html.append("<ul>\n\(items.joined(separator: "\n"))\n</ul>")
                }

            case let .heading(level, spans):
                let tag = "h\(min(max(level, 1), 4))"
                html.append("<\(tag)>\(renderSpans(spans, mode: mode))</\(tag)>")
                i += 1

            case let .paragraph(spans):
                html.append("<p>\(renderSpans(spans, mode: mode))</p>")
                i += 1

            case let .quote(children):
                html.append("<blockquote>\n\(renderNodes(children, mode: mode))\n</blockquote>")
                i += 1

            case let .callout(_, _, children):
                switch mode {
                case .preview:
                    html.append("<div class=\"callout\">\n\(renderNodes(children, mode: mode))\n</div>")
                case .clipboard:
                    html.append("<blockquote>\n\(renderNodes(children, mode: mode))\n</blockquote>")
                }
                i += 1

            case let .codeBlock(language, code):
                let escapedCode = escapeHTML(code)
                if let language, !language.isEmpty {
                    html.append("<pre><code class=\"language-\(escapeHTML(language))\">\(escapedCode)</code></pre>")
                } else {
                    html.append("<pre><code>\(escapedCode)</code></pre>")
                }
                i += 1

            case .divider:
                html.append("<hr>")
                i += 1

            case let .table(headers, rows):
                var tableParts: [String] = []
                let headerCells = headers.map { "<th>\(renderSpans($0, mode: mode))</th>" }.joined()
                tableParts.append("<thead><tr>\(headerCells)</tr></thead>")
                if !rows.isEmpty {
                    let bodyRows = rows.map { row in
                        let cells = row.map { "<td>\(renderSpans($0, mode: mode))</td>" }.joined()
                        return "<tr>\(cells)</tr>"
                    }.joined(separator: "\n")
                    tableParts.append("<tbody>\n\(bodyRows)\n</tbody>")
                }
                let tableHTML = "<table>\n\(tableParts.joined(separator: "\n"))\n</table>"
                switch mode {
                case .preview:
                    html.append("<div class=\"table-wrap\">\n\(tableHTML)\n</div>")
                case .clipboard:
                    html.append(tableHTML)
                }
                i += 1
            }
        }

        return html.joined(separator: "\n")
    }

    private static func renderListItem(spans: [PushInlineSpan], children: [PushDocumentNode], mode: HTMLRenderMode) -> String {
        let content = renderSpans(spans, mode: mode)
        if children.isEmpty {
            return "<li>\(content)</li>"
        }
        return "<li>\(content)\n\(renderNodes(children, mode: mode))\n</li>"
    }

    private static func renderSpans(_ spans: [PushInlineSpan], mode: HTMLRenderMode) -> String {
        spans.map { renderSpan($0, mode: mode) }.joined()
    }

    private static func renderSpan(_ span: PushInlineSpan, mode: HTMLRenderMode) -> String {
        var content: String

        if span.inlineCode {
            if mode == .preview, span.linkURL == nil, let seconds = parseTimestampStartSeconds(span.text) {
                content = "<a class=\"ts-badge\" href=\"clerk-seek://\(Int(seconds))\" title=\"点击跳转到此处播放\">\(escapeHTML(span.text))</a>"
            } else {
                content = "<code>\(escapeHTML(span.text))</code>"
            }
        } else if mode == .preview, span.linkURL == nil {
            content = renderTextWithTimestampLinks(span.text)
        } else {
            content = escapeHTML(span.text)
        }

        if span.bold {
            content = "<strong>\(content)</strong>"
        }
        if span.italic {
            content = "<em>\(content)</em>"
        }
        if span.strikethrough {
            content = "<s>\(content)</s>"
        }

        if let rawURL = span.linkURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            if let linkHTML = wrapLink(content: content, rawURL: rawURL, mode: mode) {
                return linkHTML
            }
        }

        return content
    }

    private static func wrapLink(content: String, rawURL: String, mode: HTMLRenderMode) -> String? {
        let lower = rawURL.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") {
            return "<a href=\"\(escapeHTML(rawURL))\">\(content)</a>"
        }
        if mode == .preview, rawURL.hasPrefix("./") {
            let decoded = rawURL.removingPercentEncoding ?? rawURL
            if decoded.hasSuffix("_对话实录.md") {
                return "<a class=\"doc-link\" href=\"clerk-tab://dialogue\">\(content)</a>"
            }
            if decoded.lowercased().hasSuffix(".md") {
                return "<a class=\"doc-link\" href=\"clerk-tab://summary\">\(content)</a>"
            }
        }
        return nil
    }

    private static func renderTextWithTimestampLinks(_ text: String) -> String {
        guard let regex = bareTimestampRegex else {
            return escapeHTML(text)
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return escapeHTML(text)
        }

        var output = ""
        var location = 0
        for match in matches {
            if match.range.location > location {
                let prefix = nsText.substring(with: NSRange(location: location, length: match.range.location - location))
                output += escapeHTML(prefix)
            }
            let fullMatch = nsText.substring(with: match.range)
            if let seconds = parseTimestampStartSeconds(fullMatch) {
                output += "<a class=\"ts-badge\" href=\"clerk-seek://\(Int(seconds))\" title=\"点击跳转到此处播放\">\(escapeHTML(fullMatch))</a>"
            } else {
                output += escapeHTML(fullMatch)
            }
            location = match.range.location + match.range.length
        }
        if location < nsText.length {
            output += escapeHTML(nsText.substring(from: location))
        }
        return output
    }

    // MARK: - Plain Text Node Rendering

    private static func renderPlainTextNodes(_ nodes: [PushDocumentNode], indentLevel: Int) -> [String] {
        var lines: [String] = []
        let indent = String(repeating: "  ", count: indentLevel)
        var i = 0

        while i < nodes.count {
            let node = nodes[i]
            switch node {
            case let .heading(_, spans):
                if !lines.isEmpty, lines.last != "" {
                    lines.append("")
                }
                lines.append(plainText(from: spans))
                lines.append("")
                i += 1

            case let .paragraph(spans):
                lines.append("\(indent)\(plainText(from: spans))")
                if indentLevel == 0 {
                    lines.append("")
                }
                i += 1

            case .bulletItem:
                while i < nodes.count, case let .bulletItem(spans, children) = nodes[i] {
                    lines.append("\(indent)• \(plainText(from: spans))")
                    if !children.isEmpty {
                        lines.append(contentsOf: renderPlainTextNodes(children, indentLevel: indentLevel + 1))
                    }
                    i += 1
                }
                if indentLevel == 0 {
                    lines.append("")
                }

            case .orderedItem:
                var order = 1
                while i < nodes.count, case let .orderedItem(spans, children) = nodes[i] {
                    lines.append("\(indent)\(order). \(plainText(from: spans))")
                    if !children.isEmpty {
                        lines.append(contentsOf: renderPlainTextNodes(children, indentLevel: indentLevel + 1))
                    }
                    order += 1
                    i += 1
                }
                if indentLevel == 0 {
                    lines.append("")
                }

            case let .todoItem(done, spans):
                let box = done ? "☑" : "☐"
                lines.append("\(indent)\(box) \(plainText(from: spans))")
                i += 1
                if indentLevel == 0, i < nodes.count {
                    if case .todoItem = nodes[i] {
                        // Keep consecutive todo items compact
                    } else {
                        lines.append("")
                    }
                }

            case let .quote(children):
                let childLines = renderPlainTextNodes(children, indentLevel: 0)
                    .drop(while: { $0.isEmpty })
                    .reversed()
                    .drop(while: { $0.isEmpty })
                    .reversed()
                for line in childLines {
                    lines.append("\(indent)│ \(line)")
                }
                if indentLevel == 0 {
                    lines.append("")
                }
                i += 1

            case let .callout(_, _, children):
                let childLines = renderPlainTextNodes(children, indentLevel: indentLevel)
                lines.append(contentsOf: childLines)
                i += 1

            case let .codeBlock(_, code):
                lines.append(code)
                if indentLevel == 0 {
                    lines.append("")
                }
                i += 1

            case .divider:
                lines.append("────────")
                lines.append("")
                i += 1

            case let .table(headers, rows):
                lines.append(headers.map { plainText(from: $0) }.joined(separator: " | "))
                for row in rows {
                    lines.append(row.map { plainText(from: $0) }.joined(separator: " | "))
                }
                if indentLevel == 0 {
                    lines.append("")
                }
                i += 1
            }
        }

        // Collapse duplicate trailing blank lines
        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty && collapsed.last == "" {
                continue
            }
            collapsed.append(line)
        }
        return collapsed
    }

    private static func plainText(from spans: [PushInlineSpan]) -> String {
        spans.map(\.text).joined()
    }

    // MARK: - Escaping

    public static func escapeHTML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            case "'": result.append("&#39;")
            default: result.append(ch)
            }
        }
        return result
    }
}
