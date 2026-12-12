import Foundation

/// 一次改写的输入。文件头留在本地，生成结束时再原样接回。
struct AIPrompt: Sendable {
    private static let system = """
    你是一名中文文案编辑。用户会给你一段 Markdown 文档和编辑要求，你只输出修改后的完整 Markdown，不要任何解释、前言、总结，也不要用代码块围住全文。
    必须遵守：
    - 保留原有事实、数字、日期、人名、专有名词、链接地址、图片地址，不得编造新信息。
    - 代码块、行内代码、公式、表格里的数据原样保留。
    - 保持原文的语言（中文就用中文）。
    - 原文中的 [[双链]]、脚注标记、==高亮==、HTML 标签保持可用。
    """

    let body: String
    private let frontMatter: String
    private let selection: Bool

    init(original: String, selection: Bool) {
        self.selection = selection
        let start = selection ? original.startIndex : Self.bodyStart(in: original)
        frontMatter = String(original[..<start])
        body = String(original[start...])
    }

    private static func bodyStart(in text: String) -> String.Index {
        let input = text.first == "\u{FEFF}" ? text.dropFirst() : text[...]
        let marker = input.prefix(3)
        guard marker == "---" || marker == "+++" else { return text.startIndex }
        var lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).makeIterator()
        guard let first = lines.next(), first.dropFirst(3).allSatisfy(\.isWhitespace) else { return text.startIndex }
        while let line = lines.next() {
            // 预览也接受以 ... 结束的 YAML。
            let prefix = line.prefix(3)
            guard prefix == marker || (marker == "---" && prefix == "..."),
                  line.dropFirst(3).allSatisfy(\.isWhitespace) else { continue }
            return lines.next()?.startIndex ?? text.endIndex
        }
        return text.startIndex
    }

    func request(action: AIPreset?, style: AIPreset?, extra: String) -> AIRequest {
        var parts: [String] = []
        if let action {
            parts.append("【编辑要求：\(action.name)】\n\(action.prompt)")
        }
        if let style {
            parts.append("【目标风格：\(style.name)】\n\(style.prompt)\n按这个风格调整措辞和语气，但仍遵守上面的保留规则。")
        }
        if !extra.allSatisfy(\.isWhitespace) {
            parts.append("【补充要求】\n\(extra)")
        }
        if selection {
            parts.append("【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。")
        }
        parts.append("【文档】\n\(body)")
        return AIRequest(system: Self.system, user: parts.joined(separator: "\n\n"))
    }

    func cleaned(_ text: String) -> String {
        frontMatter + cleanedBody(text)
    }

    func cleanedBody(_ text: String) -> String {
        // 用首末行的范围截取，不重组行，保留缩进、行尾空格及正文内的原始换行。
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        func trimBlankLines() {
            while lines.first?.allSatisfy(\.isWhitespace) == true { lines.removeFirst() }
            while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        }
        trimBlankLines()
        if lines.count >= 2, let first = lines.first, ["```", "```md", "```markdown"].contains(String(first)),
           lines.last == "```",
           !lines.dropFirst().dropLast().contains(where: { $0.drop(while: \.isWhitespace).hasPrefix("```") }) {
            lines.removeFirst()
            lines.removeLast()
            trimBlankLines()
        }
        guard let first = lines.first, let last = lines.last else { return "" }
        var output = String(text[first.startIndex..<last.endIndex])
        if let end = body.last, end.isNewline { output.append(end) }
        return output
    }

    static func actionTOML(name: String, prompt: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        let value: String
        // 字面量不能包含三连单引号或控制字符。CRLF 也要转义，否则解析时会变成 LF。
        if prompt.range(of: "'''", options: .literal) != nil || prompt.unicodeScalars.contains(where: {
            ($0.value < 32 && $0 != "\t" && $0 != "\n") || $0.value == 127
        }) {
            value = "\"\"" + ConfigParser.quoted(prompt) + "\"\""
        } else {
            value = "'''\n" + prompt + "'''"
        }
        return """
        # 在 Silk 里「存为方向」添加于 \(formatter.string(from: date))
        [[ai.action]]
        name = \(ConfigParser.quoted(name))
        prompt = \(value)
        """
    }
}
