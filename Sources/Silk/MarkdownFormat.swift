import AppKit

struct MarkdownEdit: Equatable { var range: NSRange; var replacement: String; var selection: NSRange }

enum MarkdownFormat {
    enum LinePrefix { case quote, bullet, ordered, task }
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let headingPrefix = re(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#), listMarker = re(#"^([ \t]*)(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private static let quoteMarker = re(#"^ {0,3}>[ \t]?"#), taskMarker = re(#"^[ \t]*[-*+][ \t]+\[[ xX]\][ \t]+"#)
    private static let bulletMarker = re(#"^[ \t]*[-*+][ \t]+(?!\[[ xX]\][ \t])"#), orderedMarker = re(#"^[ \t]*\d{1,9}[.)][ \t]+"#)

    static func lineRange(_ text: NSString, _ sel: NSRange) -> NSRange {
        var end = NSMaxRange(sel)
        if sel.length > 0, end > sel.location, end <= text.length, text.character(at: end - 1) == 0x0A { end -= 1 }
        let first = text.lineRange(for: NSRange(location: sel.location, length: 0))
        var upper = NSMaxRange(text.lineRange(for: NSRange(location: max(sel.location, end), length: 0)))
        if upper > first.location, upper <= text.length, text.character(at: upper - 1) == 0x0A { upper -= 1 }
        if upper > first.location, text.character(at: upper - 1) == 0x0D { upper -= 1 }
        return NSRange(location: first.location, length: max(0, upper - first.location))
    }

    private static func mapLines(_ text: NSString, _ sel: NSRange, _ fn: ([String]) -> [String]) -> MarkdownEdit {
        let range = lineRange(text, sel), old = text.substring(with: range).components(separatedBy: "\n")
        let new = fn(old).joined(separator: "\n"), newLen = (new as NSString).length
        let outSel = old.count == 1 && sel.length == 0
            ? NSRange(location: max(range.location, range.location + newLen - (NSMaxRange(range) - sel.location)), length: 0)
            : NSRange(location: range.location, length: newLen)
        return MarkdownEdit(range: range, replacement: new, selection: outSel)
    }

    private static func match(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) }
    static func headingLevel(of line: String) -> Int { match(headingPrefix, line)?.range(at: 1).length ?? 0 }
    private static func withHeading(_ line: String, _ level: Int) -> String {
        let body = match(headingPrefix, line).map { (line as NSString).substring(from: NSMaxRange($0.range)) } ?? line
        return level == 0 ? body : String(repeating: "#", count: level) + " " + body
    }

    static func setHeading(_ text: NSString, _ sel: NSRange, level: Int) -> MarkdownEdit {
        let cur = text.substring(with: lineRange(text, sel)).components(separatedBy: "\n")
        let target = (level > 0 && cur.allSatisfy { headingLevel(of: $0) == level }) ? 0 : level
        return mapLines(text, sel) { $0.map { withHeading($0, target) } }
    }

    static func shiftHeading(_ text: NSString, _ sel: NSRange, promote: Bool) -> MarkdownEdit {
        mapLines(text, sel) { $0.map { let lv = headingLevel(of: $0); return withHeading($0, promote ? (lv == 0 ? 6 : max(1, lv - 1)) : (lv == 0 || lv == 6 ? 0 : lv + 1)) } }
    }

    static func toggleWrap(_ text: NSString, _ sel: NSRange, open: String, close: String) -> MarkdownEdit {
        let o = (open as NSString).length, c = (close as NSString).length, selected = text.substring(with: sel)
        func wrapped(_ s: String) -> Bool {
            guard s.hasPrefix(open), s.hasSuffix(close), (s as NSString).length >= o + c else { return false }
            if (open == "*" || open == "_"), s.hasPrefix(open + open), !s.hasPrefix(open + open + open) { return false }
            return true
        }
        if sel.length >= o + c, wrapped(selected) {
            let inner = (selected as NSString).substring(with: NSRange(location: o, length: (selected as NSString).length - o - c))
            return MarkdownEdit(range: sel, replacement: inner, selection: NSRange(location: sel.location, length: (inner as NSString).length))
        }
        if sel.location >= o, NSMaxRange(sel) + c <= text.length {
            let outer = NSRange(location: sel.location - o, length: sel.length + o + c)
            if wrapped(text.substring(with: outer)) { return MarkdownEdit(range: outer, replacement: selected, selection: NSRange(location: outer.location, length: sel.length)) }
        }
        return MarkdownEdit(range: sel, replacement: open + selected + close, selection: NSRange(location: sel.location + o, length: sel.length))
    }

    static func insertLink(_ text: NSString, _ sel: NSRange, image: Bool = false) -> MarkdownEdit {
        let s = text.substring(with: sel), bang = image ? "!" : "", lead = (bang as NSString).length + 1, t = s.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty && !t.contains(" ") && !t.contains("\n") && ["http://", "https://", "mailto:", "./", "/"].contains(where: t.hasPrefix) {
            return MarkdownEdit(range: sel, replacement: "\(bang)[](\(s))", selection: NSRange(location: sel.location + lead, length: 0))
        }
        return MarkdownEdit(range: sel, replacement: "\(bang)[\(s)]()", selection: NSRange(location: sel.location + lead + (s.isEmpty ? 0 : (s as NSString).length + 2), length: 0))
    }

    static func toggleLinePrefix(_ text: NSString, _ sel: NSRange, _ prefix: LinePrefix) -> MarkdownEdit {
        let re: NSRegularExpression = switch prefix { case .quote: quoteMarker; case .bullet: bulletMarker; case .ordered: orderedMarker; case .task: taskMarker }
        func strip(_ p: LinePrefix, _ line: String) -> String {
            guard let m = match(p == .quote ? quoteMarker : listMarker, line) else { return line }
            let ns = line as NSString; return (p == .quote ? "" : ns.substring(with: m.range(at: 1))) + ns.substring(from: NSMaxRange(m.range))
        }
        let cur = text.substring(with: lineRange(text, sel)).components(separatedBy: "\n"), nonEmpty = cur.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let remove = !nonEmpty.isEmpty && nonEmpty.allSatisfy { match(re, $0) != nil }
        return mapLines(text, sel) { lines in
            var n = 0
            return lines.map { line in
                if remove { return strip(prefix, line) }
                if lines.count > 1, line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                if prefix == .quote { return "> " + line }
                let base = strip(.bullet, line), indent = String(base.prefix { $0 == " " || $0 == "\t" }); n += 1
                return indent + (prefix == .bullet ? "- " : prefix == .task ? "- [ ] " : "\(n). ") + base.dropFirst(indent.count)
            }
        }
    }

    private static func insertBlock(_ text: NSString, _ sel: NSRange, _ block: String, select: NSRange) -> MarkdownEdit {
        let line = lineRange(text, NSRange(location: sel.location, length: 0))
        if text.substring(with: line).trimmingCharacters(in: .whitespaces).isEmpty {
            return MarkdownEdit(range: line, replacement: block, selection: NSRange(location: line.location + select.location, length: select.length))
        }
        let end = NSMaxRange(lineRange(text, sel))
        return MarkdownEdit(range: NSRange(location: end, length: 0), replacement: "\n\n" + block, selection: NSRange(location: end + 2 + select.location, length: select.length))
    }

    static func codeBlock(_ text: NSString, _ sel: NSRange) -> MarkdownEdit {
        if sel.length > 0 { let r = lineRange(text, sel); return MarkdownEdit(range: r, replacement: "```\n" + text.substring(with: r) + "\n```", selection: NSRange(location: r.location + 3, length: 0)) }
        return insertBlock(text, sel, "```\n\n```", select: NSRange(location: 3, length: 0))
    }
    static func table(_ text: NSString, _ sel: NSRange) -> MarkdownEdit { insertBlock(text, sel, "| 列 1 | 列 2 |\n| --- | --- |\n|  |  |", select: NSRange(location: 2, length: ("列 1" as NSString).length)) }
    static func horizontalRule(_ text: NSString, _ sel: NSRange) -> MarkdownEdit { insertBlock(text, sel, "---\n", select: NSRange(location: 4, length: 0)) }
}

@MainActor
final class MarkdownTextView: NSTextView {
    var baseAttributes: () -> [NSAttributedString.Key: Any] = { [:] }, willFinishChange: () -> Void = {}
    private(set) var isTrackingMouse = false
    override func didChangeText() { willFinishChange(); super.didChangeText() }
    private var canFormat: Bool { isEditable && !isHiddenOrHasHiddenAncestor }
    private func perform(_ name: String, _ make: (NSString, NSRange) -> MarkdownEdit) { guard canFormat else { return NSSound.beep() }; apply(make(string as NSString, selectedRange()), actionName: name) }

    @discardableResult
    func apply(_ edit: MarkdownEdit, actionName: String) -> Bool {
        guard let textStorage else { return false }; breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return false }
        textStorage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: baseAttributes()))
        didChangeText(); undoManager?.setActionName(actionName); setSelectedRange(edit.selection); scrollRangeToVisible(edit.selection); return true
    }

    @objc func formatHeading(_ s: NSMenuItem) { perform(s.tag == 0 ? "正文" : "标题 \(s.tag)") { MarkdownFormat.setHeading($0, $1, level: s.tag) } }
    @objc func formatPromoteHeading(_ s: Any?) { perform("提升标题级别") { MarkdownFormat.shiftHeading($0, $1, promote: true) } }
    @objc func formatDemoteHeading(_ s: Any?) { perform("降低标题级别") { MarkdownFormat.shiftHeading($0, $1, promote: false) } }
    @objc func formatBold(_ s: Any?) { perform("粗体") { MarkdownFormat.toggleWrap($0, $1, open: "**", close: "**") } }
    @objc func formatItalic(_ s: Any?) { perform("斜体") { MarkdownFormat.toggleWrap($0, $1, open: "*", close: "*") } }
    @objc func formatUnderline(_ s: Any?) { perform("下划线") { MarkdownFormat.toggleWrap($0, $1, open: "<u>", close: "</u>") } }
    @objc func formatStrikethrough(_ s: Any?) { perform("删除线") { MarkdownFormat.toggleWrap($0, $1, open: "~~", close: "~~") } }
    @objc func formatInlineCode(_ s: Any?) { perform("行内代码") { MarkdownFormat.toggleWrap($0, $1, open: "`", close: "`") } }
    @objc func formatLink(_ s: Any?) { perform("链接") { MarkdownFormat.insertLink($0, $1) } }
    @objc func formatImage(_ s: Any?) { perform("图片") { MarkdownFormat.insertLink($0, $1, image: true) } }
    @objc func formatQuote(_ s: Any?) { perform("引用") { MarkdownFormat.toggleLinePrefix($0, $1, .quote) } }
    @objc func formatBulletList(_ s: Any?) { perform("无序列表") { MarkdownFormat.toggleLinePrefix($0, $1, .bullet) } }
    @objc func formatOrderedList(_ s: Any?) { perform("有序列表") { MarkdownFormat.toggleLinePrefix($0, $1, .ordered) } }
    @objc func formatTaskList(_ s: Any?) { perform("任务列表") { MarkdownFormat.toggleLinePrefix($0, $1, .task) } }
    @objc func formatCodeBlock(_ s: Any?) { perform("代码块") { MarkdownFormat.codeBlock($0, $1) } }
    @objc func formatTable(_ s: Any?) { perform("表格") { MarkdownFormat.table($0, $1) } }
    @objc func formatHorizontalRule(_ s: Any?) { perform("分隔线") { MarkdownFormat.horizontalRule($0, $1) } }

    static let formatActions: Set<Selector> = [
        #selector(formatHeading(_:)), #selector(formatPromoteHeading(_:)), #selector(formatDemoteHeading(_:)), #selector(formatBold(_:)),
        #selector(formatItalic(_:)), #selector(formatUnderline(_:)), #selector(formatStrikethrough(_:)), #selector(formatInlineCode(_:)),
        #selector(formatLink(_:)), #selector(formatImage(_:)), #selector(formatQuote(_:)), #selector(formatBulletList(_:)),
        #selector(formatOrderedList(_:)), #selector(formatTaskList(_:)), #selector(formatCodeBlock(_:)), #selector(formatTable(_:)), #selector(formatHorizontalRule(_:)),
    ]

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action, Self.formatActions.contains(action) else { return super.validateUserInterfaceItem(item) }
        if action == #selector(formatHeading(_:)), let mi = item as? NSMenuItem {
            let ns = string as NSString
            mi.state = MarkdownFormat.headingLevel(of: ns.substring(with: MarkdownFormat.lineRange(ns, NSRange(location: selectedRange().location, length: 0)))) == mi.tag ? .on : .off
        }
        return canFormat
    }

    override func mouseMoved(with e: NSEvent) { if SelectionAIButton.covers(self, at: e.locationInWindow) { return NSCursor.arrow.set() }; super.mouseMoved(with: e) }
    override func cursorUpdate(with e: NSEvent) { if SelectionAIButton.covers(self, at: e.locationInWindow) { return NSCursor.arrow.set() }; super.cursorUpdate(with: e) }
    override func mouseDown(with e: NSEvent) { isTrackingMouse = true; super.mouseDown(with: e); isTrackingMouse = false; NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: self) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu(); guard isEditable else { return menu }
        let fmt = MainMenu.formatMenu(), item = NSMenuItem(title: fmt.title, action: nil, keyEquivalent: ""); item.submenu = fmt
        menu.insertItem(item, at: 0); menu.insertItem(MainMenu.aiRewriteItem(), at: 1); menu.insertItem(.separator(), at: 2); return menu
    }
}
