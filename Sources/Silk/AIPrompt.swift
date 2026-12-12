import Foundation

/// 一次改写的输入。文件头留在本地，生成结束时再原样接回。
struct AIPrompt: Sendable {
    private static let system = """
    你是一名中文文案编辑。用户会给你一段 Markdown 文档和编辑要求，你只输出修改后的完整 Markdown，不要任何解释、前言、总结，也不要用代码块围住全文。
    必须遵守：
    - 保留原有事实、数字、日期、人名、专有名词、链接地址、图片地址，不得编造新信息。
    - 代码块、行内代码、公式、表格里的数据原样保留。
    - 保持原文的语言（中文就用中文），除非编辑要求另有说明。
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

    func request(instruction: String) -> AIRequest {
        var parts = ["【编辑要求】\n\(instruction.trimmingCharacters(in: .whitespacesAndNewlines))"]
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
}
