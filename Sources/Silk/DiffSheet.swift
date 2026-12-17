import AppKit

@MainActor
final class DiffSheet: NSViewController {
    enum Choice { case close, keepMine, loadDisk }
    private enum Purpose {
        case disk((Choice) -> Void)
        case history(String, (Bool) -> Void)
    }
    private let fileName: String, content: RenderedComparison.Content, purpose: Purpose, scroll = NSScrollView()
    private var emptyDiff = "没有差异"
    private(set) var lines: [LineDiff.Line] = []
    let textView = NSTextView(), comparison = RenderedComparison(frame: .zero)
    let display = NSSegmentedControl(labels: ["排版对比", "源码差异"], trackingMode: .selectOne, target: nil, action: nil)

    init(fileName: String, disk: String?, mine: String, base: URL, onChoice: @escaping (Choice) -> Void) {
        self.fileName = fileName; purpose = .disk(onChoice)
        content = .init(before: disk, after: mine, base: base, titles: ["磁盘版本", "我的修改"])
        super.init(nibName: nil, bundle: nil)
    }

    init(fileName: String, historical: String, versionLabel: String, current: String, base: URL, onRestore: @escaping (Bool) -> Void) {
        self.fileName = fileName; purpose = .history(versionLabel, onRestore)
        content = .init(before: historical, after: current, base: base, titles: ["历史版本", "当前内容"])
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        lines = LineDiff.lines(old: content.before ?? "", new: content.after)
        let (added, removed) = LineDiff.stats(lines), changed = added + removed > 0
        let title = makeLabel(size: 15, weight: .semibold); title.lineBreakMode = .byTruncatingMiddle
        let sub = makeLabel(size: 12, color: .secondaryLabelColor)
        let close = NSButton(title: "关闭", target: self, action: #selector(closeTapped)); close.keyEquivalent = "\u{1b}"
        let load = NSButton(title: "载入磁盘版本", target: self, action: #selector(loadTapped))
        let buttons = makeStack([display, NSView(), close, load])
        switch purpose {
        case .disk:
            let missing = content.before == nil
            if missing { emptyDiff = "（空文档）" }
            title.stringValue = "「\(fileName)」与磁盘上的版本"
            sub.stringValue = missing ? "磁盘上的文件已被删除或移走，下面是编辑器里的全部内容" : changed ? "新增 \(added) 行，删除 \(removed) 行" : "编辑器里的内容和磁盘上的文件一致"
            load.isEnabled = !missing && changed; load.toolTip = "放弃编辑器里的修改，换成磁盘上的内容"
            let keep = NSButton(title: missing ? "重新存储" : "存储我的修改", target: self, action: #selector(keepTapped))
            keep.isEnabled = missing || changed; keep.keyEquivalent = "\r"; keep.toolTip = "用编辑器里的内容覆盖磁盘上的文件"
            buttons.addArrangedSubview(keep)
        case .history(let label, _):
            title.stringValue = "「\(fileName)」编辑历史 · \(label)"
            close.title = "取消"; load.title = "恢复此版本"; load.keyEquivalent = "\r"
            // 按行比较会忽略换行符差异，历史仍应允许恢复原文。
            load.isEnabled = changed || content.before?.utf8.elementsEqual(content.after.utf8) == false
            if !changed && load.isEnabled { emptyDiff = "仅换行符或字符表示不同" }
            let summary = changed ? "与历史版本相比，当前内容新增 \(added) 行，删除 \(removed) 行" : emptyDiff
            sub.stringValue = load.isEnabled ? "\(summary)。恢复后可撤销。" : "当前内容与历史版本一致"
        }

        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = true; textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor; textView.textContainerInset = NSSize(width: 0, height: 8)
        textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false; textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true; textView.setAccessibilityLabel("差异")
        scroll.documentView = textView; scroll.hasVerticalScroller = true; scroll.borderType = .lineBorder; scroll.isHidden = true
        comparison.show(content)
        display.selectedSegment = 0; display.target = self; display.action = #selector(displayChanged)

        let header = makeStack([title, sub], .vertical, alignment: .leading, spacing: 2)
        let root = NSView(frame: NSRect(origin: .zero, size: RenderedComparison.sheetSize))
        for v in [header, scroll, comparison, buttons] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        comparison.pin(to: scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 18), header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), header.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 14), buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20), buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 520), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        view = root; preferredContentSize = root.frame.size
    }

    @objc private func displayChanged() {
        let src = display.selectedSegment == 1; comparison.isHidden = src; scroll.isHidden = !src
        if src && textView.string.isEmpty { textView.textStorage?.setAttributedString(Self.render(lines, empty: emptyDiff)) }
    }

    static func render(_ lines: [LineDiff.Line], empty: String = "没有差异") -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), out = NSMutableAttributedString(), hunks = LineDiff.hunks(lines)
        if hunks.isEmpty {
            let s = NSMutableParagraphStyle(); s.alignment = .center; s.paragraphSpacingBefore = 40
            return NSAttributedString(string: empty, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: s])
        }
        let digits = max(3, String(lines.count).count), gutterW = ("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(digits * 2 + 4)
        for (idx, hunk) in hunks.enumerated() {
            if idx > 0 || (hunk.lines.first?.old ?? hunk.lines.first?.new ?? 1) > 1 {
                let s = NSMutableParagraphStyle(); s.paragraphSpacingBefore = 4; s.paragraphSpacing = 4; s.firstLineHeadIndent = gutterW
                out.append(NSAttributedString(string: "⋯ 第 \(hunk.lines.first?.new ?? hunk.lines.first?.old ?? 1) 行\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: s]))
            }
            var runKind: LineDiff.Kind?, runBlock = NSTextBlock()
            for line in hunk.lines {
                if line.kind != runKind {
                    runKind = line.kind; runBlock = NSTextBlock(); runBlock.setContentWidth(100, type: .percentageValueType)
                    runBlock.backgroundColor = line.kind == .added ? NSColor.systemGreen.withAlphaComponent(0.16) : line.kind == .removed ? NSColor.systemRed.withAlphaComponent(0.16) : nil
                }
                let s = NSMutableParagraphStyle(); s.headIndent = gutterW; s.lineBreakMode = .byCharWrapping; s.textBlocks = [runBlock]
                let pad: (Int?) -> String = { let t = $0.map(String.init) ?? ""; return String(repeating: " ", count: max(0, digits - t.count)) + t }
                out.append(NSAttributedString(string: "\(pad(line.old)) \(pad(line.new)) \(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")  ", attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: s]))
                out.append(NSAttributedString(string: line.text + "\n", attributes: [.font: font, .foregroundColor: line.kind == .same ? NSColor.secondaryLabelColor : NSColor.labelColor, .paragraphStyle: s]))
            }
        }
        return out
    }

    @objc private func closeTapped() {
        dismiss(nil)
        switch purpose { case .disk(let choose): choose(.close); case .history(_, let restore): restore(false) }
    }
    @objc private func loadTapped() {
        dismiss(nil)
        switch purpose { case .disk(let choose): choose(.loadDisk); case .history(_, let restore): restore(true) }
    }
    @objc private func keepTapped() {
        guard case .disk(let choose) = purpose else { return }
        dismiss(nil); choose(.keepMine)
    }
}
