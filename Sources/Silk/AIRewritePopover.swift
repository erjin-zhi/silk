import AppKit

@MainActor
final class AIRewritePopover: NSViewController, NSComboBoxDelegate, NSPopoverDelegate {
    static let width: CGFloat = 340, recentKey = "aiRecentInstructions", recentLimit = 12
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
    var onClose: (() -> Void)?
    weak var presentingPopover: NSPopover?
    private(set) weak var glow: SiriGlowView?
    var glowStartAngle: CGFloat = .pi / 2 { didSet { glow?.startAngle = glowStartAngle } }

    let quote = makeLabel(color: .secondaryLabelColor), scope = NSSegmentedControl(labels: ["选中", "全文"], trackingMode: .selectOne, target: nil, action: nil)
    let instruction = NSComboBox(), provider = NSPopUpButton(), host = makeLabel(color: .tertiaryLabelColor)
    let status = makeLabel(color: .secondaryLabelColor, wrapping: true), output = NSTextView()
    let display = NSSegmentedControl(labels: ["对比", "结果"], trackingMode: .selectOne, target: nil, action: nil)
    private let scroll = NSScrollView(), empty = NSStackView(), longText = "文档较长，可能超出模型上下文或被截断，建议选中一部分再处理"
    private var showLengthWarning: Bool { prompt.body.count > 60_000 }
    private(set) lazy var copyExampleButton = NSButton(title: "拷贝示例配置", target: self, action: #selector(copyExample))
    private(set) lazy var primary = NSButton(title: "开始", target: self, action: #selector(primaryTapped))
    private(set) lazy var regenerate = Self.iconButton("arrow.clockwise", "重新生成", self, #selector(start))
    private(set) lazy var copyButton = Self.iconButton("doc.on.doc", "拷贝结果", self, #selector(copyResult))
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
        for c in [scope, provider, display, cancelButton, copyButton, regenerate, primary, copyExampleButton] as [NSControl] { c.controlSize = .small; c.font = small }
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
        scroll.documentView = output; scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true

        let note = makeLabel("还没有配置 AI 模型。拷贝示例，粘进配置文件、填上 Key 保存即可。", color: .secondaryLabelColor, wrapping: true)
        note.font = small; note.preferredMaxLayoutWidth = Self.width - 28
        let open = NSButton(title: "打开配置文件", target: self, action: #selector(openConfig)); open.controlSize = .small; open.font = small
        empty.orientation = .vertical; empty.alignment = .leading; empty.spacing = 8; empty.addArrangedSubview(note); empty.addArrangedSubview(makeStack([copyExampleButton, open]))

        let header = makeStack([quote, scope], alignment: .centerY, spacing: 8); header.distribution = .fill
        let root = makeStack([header, instruction, makeStack([provider, host], spacing: 6), status, empty, scroll,
                              makeStack([display, NSView(), copyButton, regenerate, cancelButton, primary], spacing: 4)],
                             .vertical, alignment: .leading, spacing: 8, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        root.setCustomSpacing(10, after: instruction)
        for row in root.arrangedSubviews { row.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true }
        root.widthAnchor.constraint(equalToConstant: Self.width).isActive = true; view = root
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged), name: .silkConfigDidChange, object: store)
        updateScope(); configChanged(); resetOutput()
    }

    override func viewDidAppear() {
        super.viewDidAppear(); view.window?.makeFirstResponder(instruction); guard glow == nil else { return }
        let g = SiriGlowView(frame: view.bounds); g.startAngle = glowStartAngle; view.addSubview(g, positioned: .above, relativeTo: nil); g.pin(to: view); glow = g; g.play()
    }
    override func viewWillDisappear() { closeSession(); super.viewWillDisappear() }
    private func closeSession() { guard !closed else { return }; closed = true; task?.cancel(); task = nil; document.endRewrite(); NotificationCenter.default.removeObserver(self); onClose?() }
    func popoverShouldClose(_ popover: NSPopover) -> Bool { task == nil && result == nil }
    func popoverDidClose(_ notification: Notification) { closeSession() }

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
        let running = task != nil, ready = result != nil, needsModel = model == nil && !ready
        empty.isHidden = !needsModel; scroll.isHidden = needsModel || (!running && !ready && output.string.isEmpty)
        provider.superview?.isHidden = model == nil; provider.isEnabled = !running
        host.stringValue = model.map { "发送到 \($0.host)" } ?? ""; host.toolTip = host.stringValue
        status.isHidden = status.stringValue.isEmpty; scope.isEnabled = !running; instruction.isEnabled = !running
        primary.title = running ? "停止" : replaceable ? "替换" : "开始"
        primary.isEnabled = running || (replaceable ? !truncated && !stale : canStart)
        regenerate.isHidden = !ready; regenerate.isEnabled = !running && canStart; copyButton.isHidden = !ready; display.isHidden = !ready
        view.layoutSubtreeIfNeeded(); preferredContentSize = NSSize(width: Self.width, height: view.fittingSize.height)
    }

    private func updateScope() {
        if target.selection { quote.stringValue = "「\(target.original.split(whereSeparator: \.isWhitespace).joined(separator: " "))」"; quote.toolTip = target.original }
        else { quote.stringValue = "全文 · \(prompt.body.count.formatted()) 字"; quote.toolTip = selectionAvailable ? nil : "在编辑器里选中一段，可以只改那一段" }
        scope.selectedSegment = target.selection ? 0 : 1
    }

    @discardableResult
    func followSelection(previewContext: PreviewContext?) -> Bool {
        guard !closed, task == nil, let next = document.followRewriteSelection(previewContext: previewContext) else { return false }
        target = next; prompt = AIPrompt(target: next); selectionAvailable = true; scope.setEnabled(true, forSegment: 0); updateScope(); resetOutput(); return true
    }

    @objc private func changeScope() {
        let sel = selectionAvailable && scope.selectedSegment == 0; guard sel != target.selection else { return }
        guard let next = document.rewriteTarget(selection: sel) else { updateScope(); status.stringValue = "选区已变化，请重新选择后再试。"; refresh(); return }
        target = next; prompt = AIPrompt(target: next); updateScope(); resetOutput()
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
                    display.selectedSegment = 0; showResult(); configChanged(); view.window?.makeFirstResponder(instruction)
                }
            } catch { guard let self, !Task.isCancelled else { return }; self.task = nil; showError(error.localizedDescription) }
        }
        refresh()
    }

    private func showError(_ msg: String) { status.stringValue = ""; output.textStorage?.setAttributedString(text(msg)); output.scrollToBeginningOfDocument(nil); configChanged() }
    private func showResult() {
        guard let result else { return }
        output.textStorage?.setAttributedString(display.selectedSegment == 0 ? DiffSheet.render(LineDiff.lines(old: target.original, new: result)) : text(result))
        output.scrollToBeginningOfDocument(nil)
    }
    @objc private func displayChanged() { showResult(); refresh() }
    @objc private func copyResult() { if let r = result { copyToPasteboard(r) } }
    @objc private func cancelTapped() { closeSession(); presentingPopover?.close() }
    @objc private func openConfig() { store.openConfig() }
    @objc private func copyExample() { copyToPasteboard(Self.exampleConfig) }
}
