import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct MarkdownHighlighterTests {
    @Test func 默认标题减重且不改变正文和加粗() {
        let storage = NSTextStorage(string: "# 标题 Title\n正文 Body **强调 Bold**")
        MarkdownHighlighter(fontSize: 17).highlightAll(storage)
        func font(_ word: String) -> NSFont? {
            storage.attribute(.font, at: (storage.string as NSString).range(of: word).location, effectiveRange: nil) as? NSFont
        }
        #expect(font("Title") == NSFont.monospacedSystemFont(ofSize: 17, weight: .medium))
        #expect(font("Body") == NSFont.monospacedSystemFont(ofSize: 17, weight: .regular))
        #expect(font("Bold") == NSFont.monospacedSystemFont(ofSize: 17, weight: .bold))
        // 中文由 AppKit 自动匹配系统中文字体。
        #expect(font("标题") != font("正文"))
        #expect(font("标题") != font("强调"))
    }

    @Test func 表格分隔符弱化并保留转义和代码样式() {
        let storage = NSTextStorage(string: #"""
        | 甲 | 乙 |
        | :--- | ---: |
        | a\|b | `x|y` |
        正文 | 文字
        ```
        | `代码` | 表格 |
        ```
        """#)
        let highlighter = MarkdownHighlighter(fontSize: 15)
        highlighter.highlightAll(storage)
        let body = highlighter.baseAttributes[.foregroundColor] as? NSColor
        func color(_ text: String, _ offset: Int = 0) -> NSColor? {
            storage.attribute(.foregroundColor, at: (storage.string as NSString).range(of: text).location + offset, effectiveRange: nil) as? NSColor
        }
        #expect(color("| 甲") == .secondaryLabelColor)
        #expect(color("| 乙") == .secondaryLabelColor)
        #expect(color(":---", 1) == .secondaryLabelColor)
        #expect(color("甲") == body)
        #expect(color(#"\|b"#, 1) == body)
        #expect(color("x|y", 1) == .systemPink)
        #expect(color("| 文字") == body)
        #expect(color("代码") == .secondaryLabelColor)
    }
}
