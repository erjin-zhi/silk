import Foundation

struct AIPrompt: Sendable {
    static let defaultSystemPrompt = """
    你是一名中文文案编辑，按用户的编辑要求修改 Markdown 文档。
    必须遵守：
    - 保留原有事实、数字、日期、人名、专有名词、链接地址、图片地址，不得编造新信息。
    - 代码块、行内代码、公式、表格里的数据原样保留。
    - 保持原文的语言（中文就用中文），除非编辑要求另有说明。
    - 原文中的 [[双链]]、脚注标记、==高亮==、HTML 标签保持可用。
    """
    static let selectionStart = "〔选区开始〕", selectionEnd = "〔选区结束〕"
    static let outputRules = """
    输出格式（必须遵守）：
    - 只输出修改后的 Markdown，不要任何解释、前言、总结，也不要用代码块围住全文。
    - 文档中如果用 \(selectionStart) 和 \(selectionEnd) 标出了一段，只输出这一段修改后的内容，不要输出标记本身，也不要输出标记外的文字。
    """

    let body: String
    private let frontMatter: String, selection: Bool, before: String, after: String

    init(original: String, selection: Bool, document: String? = nil, range: NSRange? = nil) {
        self.selection = selection
        let start = selection ? original.startIndex : Self.bodyStart(in: original)
        frontMatter = String(original[..<start]); body = String(original[start...])
        guard selection, let document, let range, let span = Range(range, in: document) else { before = ""; after = ""; return }
        let head = Self.bodyStart(in: document)
        before = String(document[(span.lowerBound >= head ? head : document.startIndex)..<span.lowerBound])
        after = String(document[span.upperBound...])
    }
    init(target: DocumentViewController.RewriteTarget) { self.init(original: target.original, selection: target.selection, document: target.document, range: target.range) }
    static func hasBody(in text: String) -> Bool { text[bodyStart(in: text)...].contains { !$0.isWhitespace } }

    private static func bodyStart(in text: String) -> String.Index {
        var idx = text.startIndex
        if idx < text.endIndex, text[idx] == "\u{FEFF}" { idx = text.index(after: idx) }
        guard text[idx...].hasPrefix("---") || text[idx...].hasPrefix("+++") else { return text.startIndex }
        let marker = text[idx..<text.index(idx, offsetBy: 3)]
        func nextLine(_ from: String.Index) -> (line: Substring, next: String.Index)? {
            guard from < text.endIndex else { return nil }
            let end = text[from...].firstIndex(where: \.isNewline) ?? text.endIndex
            return (text[from..<end], end < text.endIndex ? text.index(after: end) : text.endIndex)
        }
        guard let first = nextLine(idx), first.line.dropFirst(3).allSatisfy(\.isWhitespace) else { return text.startIndex }
        var cur = first.next
        while let step = nextLine(cur) {
            let p = step.line.prefix(3)
            if (p == marker || (marker == "---" && p == "...")) && step.line.dropFirst(3).allSatisfy(\.isWhitespace) { return step.next }
            cur = step.next
        }
        return text.startIndex
    }

    func request(instruction: String, settings: AIConfig = AIConfig()) -> AIRequest {
        let system = settings.systemPrompt + "\n\n" + Self.outputRules
        var parts = ["【编辑要求】\n\(instruction.trimmingCharacters(in: .whitespacesAndNewlines))"]
        guard selection else { return AIRequest(system: system, user: (parts + ["【文档】\n\(body)"]).joined(separator: "\n\n"), sensitive: [body]) }
        let budget = settings.contextLimit - body.count
        guard settings.contextLimit > 0, budget > 0, !(before.isEmpty && after.isEmpty) else {
            parts += ["【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。", "【文档】\n\(body)"]
            return AIRequest(system: system, user: parts.joined(separator: "\n\n"), sensitive: [body])
        }
        let (head, tail) = Self.window(before: before, after: after, budget: budget)
        var note = "【说明】下面是整篇文档，要修改的一段用 \(Self.selectionStart) 和 \(Self.selectionEnd) 标出。只修改这一段，输出也只包含这一段；标记外的文字只作参考。"
        if head.count < before.count || tail.count < after.count { note += "文档较长，只保留了这一段前后的部分，省略处用 …… 表示。" }
        let ctx = (head.count < before.count ? "……\n" : "") + head + Self.selectionStart + body + Self.selectionEnd + tail + (tail.count < after.count ? "\n……" : "")
        parts += [note, "【文档】\n" + ctx]
        return AIRequest(system: system, user: parts.joined(separator: "\n\n"), sensitive: [ctx, before, after, body])
    }

    private static func window(before: String, after: String, budget: Int) -> (String, String) {
        guard before.count + after.count > budget else { return (before, after) }
        let front = min(before.count, max(budget / 2, budget - after.count)), back = min(after.count, budget - front)
        var head = before.suffix(front), tail = after.prefix(back)
        if head.count < before.count, let nl = head.firstIndex(where: \.isNewline) { head = head[head.index(after: nl)...] }
        if tail.count < after.count, let nl = tail.lastIndex(where: \.isNewline) { tail = tail[..<nl] }
        return (String(head), String(tail))
    }

    func cleaned(_ text: String) -> String { frontMatter + cleanedBody(text) }

    func cleanedBody(_ text: String) -> String {
        var text = text
        if selection {
            if let open = text.range(of: Self.selectionStart), let close = text.range(of: Self.selectionEnd, range: open.upperBound..<text.endIndex) { text = String(text[open.upperBound..<close.lowerBound]) }
            text = text.replacingOccurrences(of: Self.selectionStart, with: "").replacingOccurrences(of: Self.selectionEnd, with: "")
        }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        func trimBlanks() { while lines.first?.allSatisfy(\.isWhitespace) == true { lines.removeFirst() }; while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() } }
        trimBlanks()
        if lines.count >= 2, let first = lines.first, ["```", "```md", "```markdown"].contains(String(first)), lines.last == "```",
           !lines.dropFirst().dropLast().contains(where: { $0.drop(while: \.isWhitespace).hasPrefix("```") }) { lines.removeFirst(); lines.removeLast(); trimBlanks() }
        guard let first = lines.first, let last = lines.last else { return "" }
        var out = String(text[first.startIndex..<last.endIndex])
        if let end = body.last, end.isNewline { out.append(end) }
        return out
    }
}
