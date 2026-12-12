import Foundation

/// 一次改写的输入。文件头留在本地，生成结束时再原样接回。
/// 改选区时连同前后文一起发送，选区在全文里用标记圈出；结果只替换选区。
struct AIPrompt: Sendable {
    /// 角色和改写原则。配置里的 `[ai] system-prompt` 会整段替换它。
    static let defaultSystemPrompt = """
    你是一名中文文案编辑，按用户的编辑要求修改 Markdown 文档。
    必须遵守：
    - 保留原有事实、数字、日期、人名、专有名词、链接地址、图片地址，不得编造新信息。
    - 代码块、行内代码、公式、表格里的数据原样保留。
    - 保持原文的语言（中文就用中文），除非编辑要求另有说明。
    - 原文中的 [[双链]]、脚注标记、==高亮==、HTML 标签保持可用。
    """

    static let selectionStart = "〔选区开始〕"
    static let selectionEnd = "〔选区结束〕"

    /// 结果要直接替换回原文，这几条不交给配置，总是跟在系统提示词后面。
    static let outputRules = """
    输出格式（必须遵守）：
    - 只输出修改后的 Markdown，不要任何解释、前言、总结，也不要用代码块围住全文。
    - 文档中如果用 \(selectionStart) 和 \(selectionEnd) 标出了一段，只输出这一段修改后的内容，不要输出标记本身，也不要输出标记外的文字。
    """

    let body: String
    private let frontMatter: String
    private let selection: Bool
    /// 选区前后的文字（不含文件头），只在改选区时有。
    private let before: String
    private let after: String

    /// `document` 和 `range` 是选区所在的整篇文字和选区位置（UTF-16），给了才会附带上下文。
    init(original: String, selection: Bool, document: String? = nil, range: NSRange? = nil) {
        self.selection = selection
        let start = selection ? original.startIndex : Self.bodyStart(in: original)
        frontMatter = String(original[..<start])
        body = String(original[start...])
        guard selection, let document, let range, let span = Range(range, in: document) else {
            before = ""
            after = ""
            return
        }
        // 文件头不发出去；选区本身落在文件头里时才保留，免得模型看不出它在哪。
        let head = Self.bodyStart(in: document)
        before = String(document[(span.lowerBound >= head ? head : document.startIndex)..<span.lowerBound])
        after = String(document[span.upperBound...])
    }

    init(target: DocumentViewController.RewriteTarget) {
        self.init(original: target.original, selection: target.selection, document: target.document, range: target.range)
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

    func request(instruction: String, settings: AIConfig = AIConfig()) -> AIRequest {
        let system = settings.systemPrompt + "\n\n" + Self.outputRules
        var parts = ["【编辑要求】\n\(instruction.trimmingCharacters(in: .whitespacesAndNewlines))"]
        guard selection else {
            parts.append("【文档】\n\(body)")
            return AIRequest(system: system, user: parts.joined(separator: "\n\n"), sensitive: [body])
        }
        let budget = settings.contextLimit - body.count
        guard settings.contextLimit > 0, budget > 0, !(before.isEmpty && after.isEmpty) else {
            parts.append("【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。")
            parts.append("【文档】\n\(body)")
            return AIRequest(system: system, user: parts.joined(separator: "\n\n"), sensitive: [body])
        }
        let (head, tail) = Self.window(before: before, after: after, budget: budget)
        var note = "【说明】下面是整篇文档，要修改的一段用 \(Self.selectionStart) 和 \(Self.selectionEnd) 标出。"
            + "只修改这一段，输出也只包含这一段；标记外的文字只作参考。"
        if head.count < before.count || tail.count < after.count {
            note += "文档较长，只保留了这一段前后的部分，省略处用 …… 表示。"
        }
        parts.append(note)
        let context = (head.count < before.count ? "……\n" : "") + head + Self.selectionStart + body
            + Self.selectionEnd + tail + (tail.count < after.count ? "\n……" : "")
        parts.append("【文档】\n" + context)
        return AIRequest(system: system, user: parts.joined(separator: "\n\n"),
                         sensitive: [context, before, after, body])
    }

    /// 前后文超出字数时，两边各分一半，一边用不完的让给另一边；截断处对齐到整行。
    private static func window(before: String, after: String, budget: Int) -> (String, String) {
        guard before.count + after.count > budget else { return (before, after) }
        let front = min(before.count, max(budget / 2, budget - after.count))
        let back = min(after.count, budget - front)
        var head = before.suffix(front)
        if head.count < before.count, let line = head.firstIndex(where: \.isNewline) {
            head = head[head.index(after: line)...]
        }
        var tail = after.prefix(back)
        if tail.count < after.count, let line = tail.lastIndex(where: \.isNewline) {
            tail = tail[..<line]
        }
        return (String(head), String(tail))
    }

    func cleaned(_ text: String) -> String {
        frontMatter + cleanedBody(text)
    }

    func cleanedBody(_ text: String) -> String {
        var text = text
        if selection {
            // 模型偶尔会把标记连同前后文一起抄回来：有成对标记就只取中间，零散的标记直接删掉。
            if let open = text.range(of: Self.selectionStart),
               let close = text.range(of: Self.selectionEnd, range: open.upperBound..<text.endIndex) {
                text = String(text[open.upperBound..<close.lowerBound])
            }
            text = text.replacingOccurrences(of: Self.selectionStart, with: "")
                .replacingOccurrences(of: Self.selectionEnd, with: "")
        }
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
