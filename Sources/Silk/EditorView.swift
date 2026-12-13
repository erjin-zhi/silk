import AppKit

@MainActor
final class EditorView: NSScrollView, @preconcurrency NSTextStorageDelegate {
    let textView: MarkdownTextView, highlighter: MarkdownHighlighter
    var onScroll: ((Double) -> Void)?
    private var lineIndex = LineIndex(), lineIndexValid = false, programmaticScroll = false, suppressHighlight = false, pendingHighlight: NSRange?

    init(fontSize: CGFloat, fontName: String = "") {
        highlighter = MarkdownHighlighter(fontSize: fontSize, fontName: fontName)
        textView = MarkdownTextView(usingTextLayoutManager: false)
        super.init(frame: .zero)
        textView.baseAttributes = { [highlighter] in highlighter.baseAttributes }
        textView.willFinishChange = { [unowned self] in flushHighlight() }
        hasVerticalScroller = true; hasHorizontalScroller = false; autohidesScrollers = true
        drawsBackground = true; backgroundColor = .textBackgroundColor; borderType = .noBorder
        let tv = textView
        tv.isRichText = false; tv.importsGraphics = false; tv.allowsUndo = true; tv.usesFindBar = true; tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false; tv.isAutomaticDashSubstitutionEnabled = false; tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false; tv.isContinuousSpellCheckingEnabled = false; tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false; tv.isAutomaticLinkDetectionEnabled = false; tv.drawsBackground = true; tv.backgroundColor = .textBackgroundColor
        tv.insertionPointColor = .controlAccentColor; tv.textContainerInset = NSSize(width: 18, height: 22)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]
        tv.minSize = .zero; tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true; tv.textContainer?.lineFragmentPadding = 4
        tv.typingAttributes = highlighter.baseAttributes; tv.defaultParagraphStyle = highlighter.paragraphStyle
        tv.textStorage?.delegate = self; tv.setAccessibilityLabel("Markdown 源码"); documentView = tv
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsDidChange), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    var string: String { textView.string }

    func setText(_ text: String) {
        lineIndexValid = false; let storage = textView.textStorage!
        // 小/中文档保持连续布局以保证滚动对照精确，超大文档启用非连续布局避免阻塞打开。
        textView.layoutManager?.allowsNonContiguousLayout = text.utf8.count > 120_000
        suppressHighlight = true; storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        storage.setAttributes(highlighter.baseAttributes, range: NSRange(location: 0, length: storage.length))
        highlighter.highlightAll(storage, insideEdit: true)
        storage.endEditing(); suppressHighlight = false; pendingHighlight = nil
        textView.undoManager?.removeAllActions(); textView.setSelectedRange(NSRange(location: 0, length: 0)); textView.scroll(.zero)
    }

    func replaceKeepingPosition(with text: String) {
        let old = (textView.textStorage?.mutableString as NSString?) ?? (textView.string as NSString), new = text as NSString
        guard let diff = PreviewController.difference(old, new) else { return }
        let range = NSRange(location: diff.start, length: diff.removed), sel = textView.selectedRange(), origin = contentView.bounds.origin
        lineIndexValid = false; textView.textStorage?.replaceCharacters(in: range, with: new.substring(with: diff.inserted))
        flushHighlight(); textView.undoManager?.removeAllActions()
        var loc = sel.location; if loc >= NSMaxRange(range) { loc += new.length - old.length } else if loc > range.location { loc = range.location }
        textView.setSelectedRange(NSRange(location: min(loc, new.length), length: 0)); scrollContent(to: origin)
    }

    func setFont(size: CGFloat, name: String) {
        guard size != highlighter.fontSize || name != highlighter.fontName else { return }
        highlighter.setFont(size: size, name: name); textView.typingAttributes = highlighter.baseAttributes
        if let storage = textView.textStorage { highlighter.highlightAll(storage) }
    }

    // 不在 willProcessEditing 内直接改属性（避免 TextKit/IME 光标跳到段尾），推迟到下一轮事件循环或 didChangeText 前刷新。
    func textStorage(_ ts: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range edited: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        if lineIndexValid { lineIndex.update(editedRange: edited, delta: delta, in: ts.mutableString as NSString) }
        guard !suppressHighlight else { return }
        let range = highlighter.textDidEdit(ts, editedRange: edited, delta: delta)
        if let p = pendingHighlight {
            let oldEnd = NSMaxRange(edited) - delta, map: (Int) -> Int = { $0 >= oldEnd ? $0 + delta : min($0, NSMaxRange(edited)) }, s = map(p.location)
            pendingHighlight = NSUnionRange(NSRange(location: s, length: max(0, map(NSMaxRange(p)) - s)), range)
        } else {
            pendingHighlight = range; DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flushHighlight() } }
        }
    }

    func flushHighlight() { guard let range = pendingHighlight, let storage = textView.textStorage else { return }; pendingHighlight = nil; highlighter.restyle(storage, in: range) }
    private var lines: LineIndex { if !lineIndexValid { lineIndex = LineIndex((textView.textStorage?.mutableString as NSString?) ?? (textView.string as NSString)); lineIndexValid = true }; return lineIndex }
    var caretLine: Int { lines.line(at: textView.selectedRange().location) }

    private func fragmentRect(at index: Int) -> NSRect {
        guard let lm = textView.layoutManager else { return .zero }
        let len = textView.textStorage?.length ?? 0
        if len == 0 { return NSRect(x: 0, y: 0, width: 1, height: highlighter.fontSize * 1.4) }
        if index >= len { let ex = lm.extraLineFragmentRect; return ex.height > 0 ? ex : lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: len - 1), effectiveRange: nil) }
        let g = lm.glyphIndexForCharacter(at: index); lm.ensureLayout(forGlyphRange: NSRange(location: g, length: 1))
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
    }
    private func lineBounds(_ line: Int) -> (CGFloat, CGFloat) { let r = lines.range(ofLine: line); return (fragmentRect(at: r.location).minY, fragmentRect(at: max(r.location, NSMaxRange(r) - 1)).maxY) }

    var topLine: Double {
        guard let lm = textView.layoutManager, let tc = textView.textContainer, (textView.textStorage?.length ?? 0) > 0 else { return 0 }
        let y = contentView.bounds.minY + contentInsets.top - textView.textContainerInset.height; if y <= 0 { return 0 }
        let n = lines.line(at: lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: 0, y: y), in: tc))), (top, bottom) = lineBounds(n)
        return Double(n) + max(0, min(0.999, bottom > top ? Double((y - top) / (bottom - top)) : 0))
    }

    func scrollToLine(_ line: Double) {
        let n = max(0, min(Int(line), lines.lineCount - 1)), (top, bottom) = lineBounds(n)
        let y = top + CGFloat(max(0, min(1, line - Double(n)))) * (bottom - top) + textView.textContainerInset.height
        scrollContent(to: NSPoint(x: 0, y: max(-contentInsets.top, min(y - contentInsets.top, max(0, textView.frame.height - contentView.bounds.height + contentInsets.bottom)))))
    }
    private func scrollContent(to origin: NSPoint) { programmaticScroll = true; contentView.scroll(to: origin); reflectScrolledClipView(contentView); programmaticScroll = false }

    func moveCaret(toLine line: Int) {
        let range = lines.range(ofLine: line); textView.setSelectedRange(NSRange(location: range.location, length: 0))
        let rect = fragmentRect(at: range.location).offsetBy(dx: 0, dy: textView.textContainerInset.height), vis = contentView.bounds
        if rect.minY < vis.minY + contentInsets.top || rect.maxY > vis.maxY - 40 { programmaticScroll = true; textView.scrollToVisible(rect.insetBy(dx: 0, dy: -vis.height / 3)); programmaticScroll = false }
    }

    func select(_ range: NSRange) {
        guard NSMaxRange(range) <= (textView.textStorage?.length ?? 0) else { return }; textView.setSelectedRange(range)
        let rect = fragmentRect(at: range.location).offsetBy(dx: 0, dy: textView.textContainerInset.height)
        programmaticScroll = true; textView.scrollToVisible(rect.insetBy(dx: 0, dy: -contentView.bounds.height / 3)); programmaticScroll = false
        if range.length > 0 { textView.showFindIndicator(for: range) }
    }
    @objc private func boundsDidChange() { if !programmaticScroll { onScroll?(topLine) } }
}
