import AppKit

@MainActor
final class AIRewritePopover: NSViewController, NSComboBoxDelegate, NSWindowDelegate {
    static let width: CGFloat = 340, resultSize = NSSize(width: 660, height: 360), expandedSize = NSSize(width: 1080, height: 680), recentKey = "aiRecentInstructions", recentLimit = 12
    static let exampleConfig = """
    # 将下面的 sk-... 换成你的 DeepSeek API Key，保存后即可使用。
    [[ai.provider]]
    name = "DeepSeek"
    protocol = "openai"
    base-url = "https://api.deepseek.com/v1"
    api-key = "sk-..."
    model = "deepseek-chat"

    """

    private let document: DocumentViewController, store: ConfigStore, client: AIClient
    private var target: DocumentViewController.RewriteTarget, prompt: AIPrompt
    private var task: Task<Void, Never>?, result: String?, resultInstruction: String?
    private var truncated = false, stale = false, models: [AIProvider] = [], selectionAvailable: Bool, closed = false
    /// 出过结果后小窗变宽（重新生成时保持宽度，避免忽宽忽窄）；换了要改的内容才缩回去。
    private var wide = false
    private(set) var expanded = false
    typealias Anchor = (view: NSView, rect: NSRect)
    private(set) var anchor: Anchor?
    var onClose: (() -> Void)?
    /// 承载小窗的面板：可拖动、可拖边角缩放，作为文档窗口的子窗口跟着它走。
    private(set) weak var panel: NSPanel?
    private enum Side { case below, above, right, left }
    /// 放在选区哪一侧、横向起点：第一次弹出时按出结果后的大小定好，之后不再换边，避免跳来跳去。
    private var side: Side?, originX: CGFloat?
    /// 用户拖过或缩放过小窗后，就以用户的为准，不再自动挪位置、改尺寸。
    private(set) var userMoved = false, userResized = false
    private var settingFrame = false
    private(set) weak var glow: SiriGlowView?
    var glowStartAngle: CGFloat = .pi / 2 { didSet { glow?.startAngle = glowStartAngle } }

    let quote = makeLabel(color: .secondaryLabelColor), scope = NSSegmentedControl(labels: ["选中", "全文"], trackingMode: .selectOne, target: nil, action: nil)
    let instruction = NSComboBox(), provider = NSPopUpButton(), host = makeLabel(color: .tertiaryLabelColor)
    let status = makeLabel(color: .secondaryLabelColor, wrapping: true), output = NSTextView()
    /// 0 结果（默认，改动处标绿，悬停看原文）、1 排版对比、2 源码差异。
    let display = NSSegmentedControl(labels: ["结果", "排版对比", "源码差异"], trackingMode: .selectOne, target: nil, action: nil)
    let nextHint = makeLabel("满意就点「替换」写入文档", color: .secondaryLabelColor)
    private(set) var comparison: RenderedComparison?
    private let scroll = NSScrollView(), resultBox = NSView(), empty = NSStackView(), longText = "文档较长，可能超出模型上下文或被截断，建议选中一部分再处理"
    private var showLengthWarning: Bool { prompt.body.count > 60_000 }
    private(set) lazy var copyExampleButton = NSButton(title: "拷贝示例配置", target: self, action: #selector(copyExample))
    private(set) lazy var primary = NSButton(title: "开始", target: self, action: #selector(primaryTapped))
    private(set) lazy var regenerate = Self.iconButton("arrow.clockwise", "重新生成", self, #selector(start))
    private(set) lazy var copyButton = Self.iconButton("doc.on.doc", "拷贝结果", self, #selector(copyResult))
    private(set) lazy var expandButton = Self.iconButton("arrow.up.left.and.arrow.down.right", "放大对比", self, #selector(toggleExpanded))
    // 优先级低于窗口尺寸：面板大小由我们或用户设定，这两条只给出“想要”的大小。
    private lazy var widthConstraint: NSLayoutConstraint = { let c = view.widthAnchor.constraint(equalToConstant: Self.width); c.priority = .init(300); return c }()
    private lazy var resultHeight: NSLayoutConstraint = { let c = resultBox.heightAnchor.constraint(equalToConstant: 220); c.priority = .init(300); return c }()
    private(set) lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))

    init(document: DocumentViewController, target: DocumentViewController.RewriteTarget, store: ConfigStore = .shared, instruction text: String = "", client: AIClient? = nil) {
        self.document = document; self.target = target; prompt = AIPrompt(target: target); self.store = store
        self.client = client ?? AIClient(environment: store.environment); selectionAvailable = target.selection
        super.init(nibName: nil, bundle: nil); instruction.stringValue = text
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func iconButton(_ sym: String, _ label: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let b = NSButton(image: sfSymbol(sym, label) ?? NSImage(), target: target, action: action); b.toolTip = label; b.setAccessibilityLabel(label); return b
    }
    var recentInstructions: [String] { store.defaults.stringArray(forKey: Self.recentKey) ?? [] }

    override func loadView() {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        quote.lineBreakMode = .byTruncatingTail; quote.maximumNumberOfLines = 1; quote.usesSingleLineMode = true; quote.cell?.truncatesLastVisibleLine = true
        quote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); quote.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for c in [scope, provider, display, expandButton, copyButton, regenerate, copyExampleButton] as [NSControl] { c.controlSize = .small; c.font = small }
        // 取消、替换是出结果后的下一步，做成常规大小，替换用强调色。
        for b in [cancelButton, primary] { b.controlSize = .regular; b.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium) }
        primary.keyEquivalent = "\r"
        primary.bezelColor = .controlAccentColor; primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true; cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        nextHint.font = small; nextHint.lineBreakMode = .byTruncatingTail; nextHint.alignment = .right
        nextHint.setContentCompressionResistancePriority(.init(100), for: .horizontal); nextHint.setContentHuggingPriority(.init(1), for: .horizontal)
        scope.target = self; scope.action = #selector(changeScope); scope.setAccessibilityLabel("范围"); scope.setEnabled(selectionAvailable, forSegment: 0)
        scope.setContentHuggingPriority(.required, for: .horizontal); scope.setContentCompressionResistancePriority(.required, for: .horizontal)
        instruction.placeholderString = "想怎么改？例如：口语化一点"; instruction.setAccessibilityLabel("要求")
        instruction.completes = true; instruction.numberOfVisibleItems = 8; instruction.delegate = self; instruction.addItems(withObjectValues: recentInstructions)
        provider.target = self; provider.action = #selector(parametersChanged); provider.setAccessibilityLabel("模型"); provider.cell?.lineBreakMode = .byTruncatingTail
        provider.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        host.font = small; host.lineBreakMode = .byTruncatingMiddle; host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.font = small; status.maximumNumberOfLines = 3; status.preferredMaxLayoutWidth = Self.width - 28
        display.target = self; display.action = #selector(displayChanged); cancelButton.keyEquivalent = "\u{1b}"

        output.isEditable = false; output.isSelectable = true; output.isVerticallyResizable = true; output.isHorizontallyResizable = false
        output.autoresizingMask = [.width]; output.textContainer?.widthTracksTextView = true; output.textContainerInset = NSSize(width: 6, height: 6)
        output.drawsBackground = false; output.setAccessibilityLabel("改写预览")
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder; scroll.drawsBackground = false
        scroll.documentView = output; resultBox.addSubview(scroll); scroll.pin(to: resultBox)

        let note = makeLabel("还没有配置 AI 模型。拷贝示例，粘进配置文件、填上 Key 保存即可。", color: .secondaryLabelColor, wrapping: true)
        note.font = small; note.preferredMaxLayoutWidth = Self.width - 28
        let open = NSButton(title: "打开配置文件", target: self, action: #selector(openConfig)); open.controlSize = .small; open.font = small
        empty.orientation = .vertical; empty.alignment = .leading; empty.spacing = 8; empty.addArrangedSubview(note); empty.addArrangedSubview(makeStack([copyExampleButton, open]))

        let header = makeStack([quote, scope], alignment: .centerY, spacing: 8); header.distribution = .fill
        let root = makeStack([header, instruction, makeStack([provider, host], spacing: 6), status, empty, resultBox,
                              makeStack([display, nextHint, expandButton, copyButton, regenerate, cancelButton, primary], alignment: .centerY, spacing: 4)],
                             .vertical, alignment: .leading, spacing: 8, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        root.setCustomSpacing(10, after: instruction)
        // 小窗实际高度和测出来的不一致时，多出来/少掉的空间都由结果区吸收，底部不留白。
        root.distribution = .fill; resultBox.setContentHuggingPriority(.init(1), for: .vertical); resultBox.setContentCompressionResistancePriority(.init(1), for: .vertical)
        for row in root.arrangedSubviews { row.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true }
        let bg = NSVisualEffectView(); bg.material = .popover; bg.blendingMode = .behindWindow; bg.state = .active
        root.addSubview(bg, positioned: .below, relativeTo: nil); bg.pin(to: root)
        view = root; widthConstraint.isActive = true; resultHeight.isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged), name: .silkConfigDidChange, object: store)
        updateScope(); configChanged(); resetOutput()
    }

    override func viewDidAppear() {
        super.viewDidAppear(); view.window?.makeFirstResponder(instruction); guard glow == nil else { return }
        let g = SiriGlowView(frame: view.bounds); g.startAngle = glowStartAngle; view.addSubview(g, positioned: .above, relativeTo: nil); g.pin(to: view); glow = g; g.play()
    }
    override func viewWillDisappear() { closeSession(); super.viewWillDisappear() }
    private func closeSession() { guard !closed else { return }; closed = true; task?.cancel(); task = nil; document.endRewrite(); NotificationCenter.default.removeObserver(self); onClose?() }
    func windowWillClose(_ notification: Notification) { closeSession() }
    func windowWillStartLiveResize(_ notification: Notification) { if !settingFrame { userResized = true } }
    func windowDidMove(_ notification: Notification) { if !settingFrame, let panel, NSApp.currentEvent?.window === panel { userMoved = true } }

    private var model: AIProvider? { let i = provider.indexOfSelectedItem; return models.indices.contains(i) ? models[i] : nil }
    private var currentInstruction: String { instruction.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canStart: Bool { !stale && model != nil && !currentInstruction.isEmpty && !prompt.body.allSatisfy(\.isWhitespace) }
    private var replaceable: Bool { result != nil && resultInstruction == currentInstruction }

    @objc private func configChanged() {
        guard task == nil, !closed else { return }
        let ai = store.config.ai, name = model?.name ?? store.defaults.string(forKey: "aiProvider")
        models = ai.providers; provider.removeAllItems(); provider.addItems(withTitles: models.map(\.name))
        if let idx = ai.providerIndex(preferred: name) { provider.selectItem(at: idx) }
        refresh()
    }
    @objc private func parametersChanged() { if let n = model?.name { store.defaults.set(n, forKey: "aiProvider") }; refresh() }

    private func rememberInstruction(_ text: String) {
        var r = recentInstructions.filter { $0 != text }; r.insert(text, at: 0); r = Array(r.prefix(Self.recentLimit))
        store.defaults.set(r, forKey: Self.recentKey); instruction.removeAllItems(); instruction.addItems(withObjectValues: r)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }
    func comboBoxSelectionDidChange(_ n: Notification) { DispatchQueue.main.async { [weak self] in self?.refresh() } }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { if primary.isEnabled { primaryTapped() }; return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { cancelTapped(); return true }
        return false
    }

    private func refresh() {
        let running = task != nil, ready = result != nil, needsModel = model == nil && !ready, rendered = ready && display.selectedSegment != 2
        empty.isHidden = !needsModel; resultBox.isHidden = needsModel || (!running && !ready && output.string.isEmpty)
        scroll.isHidden = rendered; comparison?.isHidden = !rendered
        provider.superview?.isHidden = model == nil; provider.isEnabled = !running
        host.stringValue = model.map { "发送到 \($0.host)" } ?? ""; host.toolTip = host.stringValue
        status.isHidden = status.stringValue.isEmpty; scope.isEnabled = !running; instruction.isEnabled = !running
        primary.title = running ? "停止" : replaceable ? "替换" : "开始"; primary.bezelColor = running ? nil : .controlAccentColor
        primary.isEnabled = running || (replaceable ? !truncated && !stale : canStart)
        regenerate.isHidden = !ready; regenerate.isEnabled = !running && canStart; copyButton.isHidden = !ready; display.isHidden = !ready; expandButton.isHidden = !ready
        nextHint.stringValue = replaceable && !truncated && !stale ? "满意就点「替换」写入文档" : ""
        let width = currentWidth; widthConstraint.constant = width; status.preferredMaxLayoutWidth = (userResized ? view.bounds.width : width) - 28
        view.layoutSubtreeIfNeeded(); let chrome = chromeHeight
        let box: CGFloat = resultBox.isHidden ? 0 : wide ? (expanded ? Self.expandedSize : Self.resultSize).height : 220
        resultHeight.constant = box; preferredContentSize = NSSize(width: width, height: chrome + box)
        panel?.contentMinSize = NSSize(width: Self.width, height: chrome + (resultBox.isHidden ? 0 : 120))
        applyFrame()
    }

    /// 除结果区以外各行的高度之和（含间距和边距）。小窗挂上 popover 后整体 fittingSize 会被窗口尺寸带偏，所以逐行量。
    private var chromeHeight: CGFloat {
        guard let root = view as? NSStackView else { return view.fittingSize.height }
        let shown = root.arrangedSubviews.filter { !$0.isHidden }
        return shown.enumerated().reduce(root.edgeInsets.top + root.edgeInsets.bottom) { h, item in
            let (i, v) = item, custom = root.customSpacing(after: v)
            let gap = i < shown.count - 1 ? (custom == NSStackView.useDefaultSpacing ? root.spacing : custom) : 0
            return h + (v === resultBox ? 0 : v.fittingSize.height) + gap
        }
    }

    // MARK: 尺寸与位置：小窗放在选区旁边，不压住选中的文字；第一次定好哪一侧后不再换边。
    private var screenFrame: NSRect? { (anchor?.view.window?.screen ?? NSScreen.main)?.visibleFrame }
    private var currentWidth: CGFloat {
        guard wide else { return Self.width }
        return max(Self.width, min((expanded ? Self.expandedSize : Self.resultSize).width, (screenFrame?.width ?? 1280) - 40))
    }
    private var selectionOnScreen: NSRect? {
        guard let anchor, let win = anchor.view.window else { return nil }
        return win.convertToScreen(anchor.view.convert(anchor.rect, to: nil))
    }

    /// 在文档窗口上弹出面板。
    @discardableResult
    func present(in parent: NSWindow, anchor: Anchor) -> NSPanel {
        let p = RewritePanel(content: self); p.delegate = self; panel = p; self.anchor = anchor
        refresh(); placeGlow()
        parent.addChildWindow(p, ordered: .above); p.makeKeyAndOrderFront(nil); return p
    }

    /// 换了选区时跟过去；用户已经拖过小窗就留在原处。
    func place(_ next: Anchor? = nil) {
        if let next { anchor = next; if !userMoved && !userResized { side = nil; originX = nil } }
        _ = view; refresh()
    }

    /// 按出结果后的尺寸挑一侧：优先下方，其次上方，再次右侧、左侧；都不够时选空间大的一侧。
    private func chooseSide(_ sel: NSRect, _ v: NSRect) -> Side {
        let needH = Self.resultSize.height + 160, needW = Self.resultSize.width
        let below = sel.minY - v.minY, above = v.maxY - sel.maxY, right = v.maxX - sel.maxX, left = sel.minX - v.minX
        if below >= needH { return .below }; if above >= needH { return .above }
        if right >= needW { return .right }; if left >= needW { return .left }
        if max(below, above) >= 300 { return below >= above ? .below : .above }
        return right >= left ? .right : .left
    }

    /// 选区外侧、贴着选区的位置。尺寸放不下时裁掉高度（结果区跟着变矮），不压到选区上。
    private func anchoredFrame(_ size: NSSize) -> NSRect? {
        guard let sel = selectionOnScreen, let v = screenFrame?.insetBy(dx: 8, dy: 8) else { return nil }
        let side = self.side ?? chooseSide(sel, v), gap: CGFloat = 6; self.side = side
        var w = min(size.width, v.width), h = min(size.height, v.height)
        switch side {
        case .below, .above:
            let x0 = originX ?? max(v.minX, min(sel.minX, v.maxX - Self.resultSize.width)); originX = x0
            let x = max(v.minX, min(x0, v.maxX - w))
            if side == .below { let top = min(sel.minY - gap, v.maxY); h = min(h, max(0, top - v.minY)); return NSRect(x: x, y: top - h, width: w, height: h) }
            let bottom = max(sel.maxY + gap, v.minY); h = min(h, max(0, v.maxY - bottom)); return NSRect(x: x, y: bottom, width: w, height: h)
        case .right, .left:
            let x: CGFloat
            if side == .right { x = max(sel.maxX + gap, v.minX); w = min(w, max(0, v.maxX - x)) } else { let r = min(sel.minX - gap, v.maxX); w = min(w, max(0, r - v.minX)); x = r - w }
            let top = min(max(sel.maxY, v.minY + h), v.maxY); return NSRect(x: x, y: top - h, width: w, height: h)
        }
    }

    private func applyFrame() {
        guard let panel else { return }
        let want = panel.frameRect(forContentRect: NSRect(origin: .zero, size: preferredContentSize)).size, min = panel.frameRect(forContentRect: NSRect(origin: .zero, size: panel.contentMinSize)).size
        var frame: NSRect
        if userMoved || userResized {
            // 用户调过：左上角不动；缩放过的保留用户尺寸，只在放不下内容时撑大。
            let cur = panel.frame, size = userResized ? NSSize(width: max(cur.width, min.width), height: max(cur.height, min.height)) : want
            frame = NSRect(x: cur.minX, y: cur.maxY - size.height, width: size.width, height: size.height)
            if let v = screenFrame { frame.origin.x = max(v.minX, Swift.min(frame.minX, v.maxX - frame.width)); frame.origin.y = max(v.minY, Swift.min(frame.minY, v.maxY - frame.height)) }
        } else {
            guard let f = anchoredFrame(want) else { return }; frame = f
        }
        guard frame != panel.frame else { return }
        settingFrame = true; panel.setFrame(frame, display: true); settingFrame = false
    }

    /// 彩色光从选区那一侧扫过来。
    private func placeGlow() {
        guard let panel, let sel = selectionOnScreen else { return }
        let dx = sel.midX - panel.frame.midX, dy = sel.midY - panel.frame.midY, angle = atan2(dy, dx), tilt = CGFloat.pi * 25 / 180
        glowStartAngle = abs(abs(angle) - .pi / 2) >= tilt ? angle : (dy >= 0 ? .pi / 2 : -.pi / 2) + (dx >= 0 ? -1 : 1) * (dy >= 0 ? 1 : -1) * tilt
    }
    @objc private func toggleExpanded() {
        expanded.toggle(); let label = expanded ? "缩小" : "放大对比"
        expandButton.image = sfSymbol(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label); expandButton.toolTip = label; expandButton.setAccessibilityLabel(label)
        userResized = false; refresh()
    }

    private func updateScope() {
        if target.selection { quote.stringValue = "「\(Self.plainQuote(target.original))」"; quote.toolTip = target.original }
        else { quote.stringValue = "全文 · \(prompt.body.count.formatted()) 字"; quote.toolTip = selectionAvailable ? nil : "在编辑器里选中一段，可以只改那一段" }
        scope.selectedSegment = target.selection ? 0 : 1
    }

    /// 引用行按读起来的样子显示：去掉列表、标题、引用前缀和加粗、代码等符号，链接只留文字。
    static func plainQuote(_ markdown: String) -> String {
        let lines = markdown.split(whereSeparator: \.isNewline).map { line in
            String(line).replacingOccurrences(of: #"^\s*(?:>\s*)*(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+)?"#, with: "", options: .regularExpression)
        }
        return lines.joined(separator: " ")
            .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|__|~~|==|`"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @discardableResult
    func followSelection(previewContext: PreviewContext?) -> Bool {
        guard !closed, task == nil, let next = document.followRewriteSelection(previewContext: previewContext) else { return false }
        target = next; prompt = AIPrompt(target: next); selectionAvailable = true; scope.setEnabled(true, forSegment: 0); wide = false; updateScope(); resetOutput(); return true
    }

    @objc private func changeScope() {
        let sel = selectionAvailable && scope.selectedSegment == 0; guard sel != target.selection else { return }
        guard let next = document.rewriteTarget(selection: sel) else { updateScope(); status.stringValue = "选区已变化，请重新选择后再试。"; refresh(); return }
        target = next; prompt = AIPrompt(target: next); wide = false; updateScope(); resetOutput()
    }

    private func text(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]) }
    private func resetOutput() { result = nil; resultInstruction = nil; truncated = false; stale = false; output.string = ""; status.stringValue = showLengthWarning ? longText : ""; refresh() }

    @objc private func primaryTapped() {
        if let task { task.cancel(); self.task = nil; configChanged(); resetOutput(); status.stringValue = "已停止"; refresh() }
        else if replaceable, let result {
            guard document.applyRewrite(result, to: target, truncated: truncated) else { stale = true; status.stringValue = "文档在生成期间被修改了，结果没有写入。可以拷贝结果后手动处理。"; refresh(); return }
            cancelTapped()
        } else { start() }
    }

    @objc private func start() {
        guard !closed, task == nil, canStart, let model else { return }
        guard document.isCurrent(target) else { stale = true; status.stringValue = "文档已变化，请关掉小窗后重新选择要改写的内容。"; refresh(); return }
        store.defaults.set(model.name, forKey: "aiProvider"); let inst = currentInstruction; rememberInstruction(inst); resetOutput()
        let prompt = self.prompt, req = prompt.request(instruction: inst, settings: store.config.ai), warn = showLengthWarning ? longText + "。 " : ""
        status.stringValue = warn + (model.apiKey.hasPrefix("env:") ? "正在读取环境变量…" : "正在生成…")
        task = Task { [weak self, client] in
            var raw = "", trunc = false
            do {
                try Task.checkCancellation()
                for try await ev in client.stream(req, provider: model) {
                    guard let self, !Task.isCancelled else { return }
                    switch ev {
                    case .thinking: status.stringValue = warn + "模型思考中…"
                    case .text(let c): status.stringValue = warn + "正在生成…"; raw += c; output.textStorage?.append(text(c)); output.scrollToEndOfDocument(nil)
                    case .truncated: trunc = true
                    }
                    refresh()
                }
                guard let self, !Task.isCancelled else { return }; self.task = nil
                if prompt.cleanedBody(raw).isEmpty { showError("模型没有返回内容") }
                else {
                    truncated = trunc; result = prompt.cleaned(raw); resultInstruction = inst
                    status.stringValue = trunc ? "输出被截断，结果不完整。可以调大配置里的 max-tokens，或选中一部分再处理" : ""
                    wide = true; display.selectedSegment = 0; showResult(); configChanged(); view.window?.makeFirstResponder(instruction)
                }
            } catch { guard let self, !Task.isCancelled else { return }; self.task = nil; showError(error.localizedDescription) }
        }
        refresh()
    }

    private func showError(_ msg: String) { status.stringValue = ""; output.textStorage?.setAttributedString(text(msg)); output.scrollToBeginningOfDocument(nil); configChanged() }
    /// 默认按最终排版并排对比改写前后；「源码差异」才显示带 Markdown 符号的逐行差异。
    private func showResult() {
        guard let result else { return }
        if display.selectedSegment == 2 {
            output.textStorage?.setAttributedString(DiffSheet.render(LineDiff.lines(old: target.original, new: result))); output.scrollToBeginningOfDocument(nil); return
        }
        let view = comparison ?? makeComparison(), base = document.fileURL?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory
        let content = RenderedComparison.Content.rewrite(target.document, range: target.range, result: result, base: base)
        view.resultOnly = display.selectedSegment == 0
        if view.content?.after != content.after || view.content?.before != content.before { view.show(content) }
    }
    private func makeComparison() -> RenderedComparison {
        let c = RenderedComparison(frame: resultBox.bounds); resultBox.addSubview(c); c.pin(to: resultBox); comparison = c; return c
    }
    @objc private func displayChanged() { showResult(); refresh() }
    @objc private func copyResult() { if let r = result { copyToPasteboard(r) } }
    @objc private func cancelTapped() { closeSession(); panel?.close() }
    @objc private func openConfig() { store.openConfig() }
    @objc private func copyExample() { copyToPasteboard(Self.exampleConfig) }
}

/// AI 改写小窗的面板：无标题栏外观，可拖动背景移动，可拖四边四角缩放。
@MainActor
final class RewritePanel: NSPanel {
    init(content: NSViewController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: AIRewritePopover.width, height: 140), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "AI 改写"; titleVisibility = .hidden; titlebarAppearsTransparent = true; isMovableByWindowBackground = true
        isReleasedWhenClosed = false; hidesOnDeactivate = false; animationBehavior = .none
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        let frame = self.frame; contentViewController = content; setFrame(frame, display: false)
    }
    override var canBecomeKey: Bool { true }
}
