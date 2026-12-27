@testable import ClerkCore
import Testing

@Suite("MarkdownHTMLRenderer")
struct MarkdownHTMLRendererTests {
    @Test("Parses valid timestamps into start seconds")
    func parsesTimestamps() {
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("[00:15]") == 15)
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("[02:15 - 03:40]") == 135)
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("[1:02:05]") == 3725)
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("[01:02:05 - 01:05:00]") == 3725)
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("not a timestamp") == nil)
        #expect(MarkdownHTMLRenderer.parseTimestampStartSeconds("[00:65]") == nil)
    }

    @Test("Preview HTML includes CSP, escapes XSS, converts timestamps and relative links")
    func rendersPreviewHTMLSafely() {
        let markdown = """
        # 周会纪要 <script>alert(1)</script>

        > 完整精校对话实录：[周会_对话实录.md](./%E5%91%A8%E4%BC%9A_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)

        查看 [外部链接](https://example.com?a=1&b=2) 和 [危险链接](javascript:alert(1))。

        **张三** `[02:15 - 03:40]` 补充了 [00:30] 的结论。

        - [ ] 未完成任务
        - [x] 已完成任务

        | 角色 | 职责 |
        | --- | --- |
        | 产品 | 方案确认 |

        ```swift
        let x = 1 < 2 && 3 > 2
        ```
        """

        let html = MarkdownHTMLRenderer.renderPreviewHTML(markdown: markdown, fontScale: 1.1)

        #expect(html.contains("Content-Security-Policy"))
        #expect(html.contains("default-src 'none'"))
        #expect(html.contains("--font-scale: 1.10"))

        // XSS escaped
        #expect(!html.contains("<script>alert(1)</script>"))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))

        // Relative dialogue link -> internal tab URI
        #expect(html.contains("href=\"clerk-tab://dialogue\""))

        // External link preserved & escaped, javascript: never becomes an anchor href
        #expect(html.contains("href=\"https://example.com?a=1&amp;b=2\""))
        #expect(!html.contains("href=\"javascript:"))
        #expect(!html.contains(">危险链接</a>"))

        // Timestamp badges clickable
        #expect(html.contains("href=\"clerk-seek://135\""))
        #expect(html.contains("href=\"clerk-seek://30\""))

        // Todo items, tables, code blocks
        #expect(html.contains("todo-item"))
        #expect(html.contains("☑"))
        #expect(html.contains("☐"))
        #expect(html.contains("<table>"))
        #expect(html.contains("let x = 1 &lt; 2 &amp;&amp; 3 &gt; 2"))
    }

    @Test("Clipboard HTML fragment is clean and free of scripts or internal pseudo-links")
    func rendersCleanClipboardHTMLFragment() {
        let markdown = """
        ## 核心结论

        **负责人** `[02:15 - 03:40]` 推进上线，详见 [对话](./foo_对话实录.md)。

        - [ ] 发送会议纪要
        - [x] 确认排期

        | 事项 | 状态 |
        | --- | --- |
        | 预览 | 完成 |
        """

        let fragment = MarkdownHTMLRenderer.renderClipboardHTMLFragment(markdown: markdown)

        #expect(!fragment.contains("<script"))
        #expect(!fragment.contains("clerk-seek://"))
        #expect(!fragment.contains("clerk-tab://"))
        #expect(fragment.contains("<h2>核心结论</h2>"))
        #expect(fragment.contains("<strong>负责人</strong>"))
        #expect(fragment.contains("<code>[02:15 - 03:40]</code>"))
        #expect(fragment.contains("☐ 发送会议纪要"))
        #expect(fragment.contains("☑ <s>确认排期</s>"))
        #expect(fragment.contains("<table>"))
    }

    @Test("Plain text strips markdown syntax cleanly")
    func rendersCleanPlainText() {
        let markdown = """
        # 标题

        > 引用内容

        1. 第一条 **重点**
        - 项目符号
          - 子项

        - [ ] 待办 A
        - [x] 待办 B

        ---

        | 列一 | 列二 |
        | --- | --- |
        | 值一 | 值二 |
        """

        let text = MarkdownHTMLRenderer.renderPlainText(markdown: markdown)

        #expect(!text.contains("# "))
        #expect(!text.contains("**"))
        #expect(!text.contains("- [ ]"))
        #expect(text.contains("标题"))
        #expect(text.contains("│ 引用内容"))
        #expect(text.contains("1. 第一条 重点"))
        #expect(text.contains("• 项目符号"))
        #expect(text.contains("  • 子项"))
        #expect(text.contains("☐ 待办 A"))
        #expect(text.contains("☑ 待办 B"))
        #expect(text.contains("────────"))
        #expect(text.contains("列一 | 列二"))
        #expect(text.contains("值一 | 值二"))
    }

    @Test("Relative dialogue links with unencoded or encoded parentheses render cleanly")
    func rendersDialogueLinksWithParenthesesCleanly() {
        let legacyMarkdown = """
        > 完整精校对话实录：[录音 3(2026-12-23)_对话实录.md](./%E5%BD%95%E9%9F%B3%203(2026-12-23)_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)
        """
        let encodedMarkdown = """
        > 完整精校对话实录：[录音 3(2026-12-23)_对话实录.md](./%E5%BD%95%E9%9F%B3%203%282026-12-23%29_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)
        """

        for md in [legacyMarkdown, encodedMarkdown] {
            let preview = MarkdownHTMLRenderer.renderPreviewHTML(markdown: md)
            #expect(preview.contains("href=\"clerk-tab://dialogue\""))
            #expect(!preview.contains("%E5%AF%B9"))

            let clipboardHTML = MarkdownHTMLRenderer.renderClipboardHTMLFragment(markdown: md)
            #expect(clipboardHTML.contains("录音 3(2026-12-23)_对话实录.md"))
            #expect(!clipboardHTML.contains("%E5%"))
            #expect(!clipboardHTML.contains("clerk-tab://"))

            let plain = MarkdownHTMLRenderer.renderPlainText(markdown: md)
            #expect(plain.contains("完整精校对话实录：录音 3(2026-12-23)_对话实录.md"))
            #expect(!plain.contains("%E5%"))
            #expect(!plain.contains("](./"))
        }

        let wikiSpans = MarkdownDocumentParser.parseInline("参考 [Swift](https://en.wikipedia.org/wiki/Swift_(programming_language))")
        let linkSpan = wikiSpans.first(where: { $0.linkURL != nil })
        #expect(linkSpan?.text == "Swift")
        #expect(linkSpan?.linkURL == "https://en.wikipedia.org/wiki/Swift_(programming_language)")
    }
}
