import AppKit

/// 贴着选中文字弹出的小窗：写一句要求，回车生成，看完对比再替换。
@MainActor
final class AIRewritePopover: NSViewController, NSComboBoxDelegate, NSPopoverDelegate {
    static let width: CGFloat = 340
    static let recentKey = "aiRecentInstructions"
    static let recentLimit = 12
    static let exampleConfig = """
    # 将下面的 sk-... 换成你的 DeepSeek API Key，保存后即可使用。
    [[ai.provider]]
    name = "DeepSeek"
    protocol = "openai"
    base-url = "https://api.deepseek.com/v1"
    api-key = "sk-..."
    model = "deepseek-chat"

    """

    private let document: DocumentViewController
    private var target: DocumentViewController.RewriteTarget
    private let store: ConfigStore
    private let client: AIClient
    private var task: Task<Void, Never>?
    private var result: String?
    /// 生成当前结果时用的要求。改了要求再按回车就重新生成，不会把旧结果写回去。
    private var resultInstruction: String?
    private var truncated = false
    private var stale = false
    private var models: [AIProvider] = []
    private var selectionAvailable: Bool
    private var closed = false
    private var prompt: AIPrompt
    /// 小窗关掉时通知窗口，好让下一次能再弹。
    var onClose: (() -> Void)?

    let quote = NSTextField(labelWithString: "")
    let scope = NSSegmentedControl(labels: ["选中", "全文"], trackingMode: .selectOne, target: nil, action: nil)
    let instruction = NSComboBox()
    let provider = NSPopUpButton()
    let host = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    let output = NSTextView()
    let display = NSSegmentedControl(labels: ["对比", "结果"], trackingMode: .selectOne, target: nil, action: nil)
    private let scroll = NSScrollView()
    private let empty = NSStackView()
    private let longText = "文档较长，可能超出模型上下文或被截断，建议选中一部分再处理"
    private var showLengthWarning: Bool { prompt.body.count > 60_000 }
    private(set) lazy var copyExampleButton = NSButton(title: "拷贝示例配置", target: self, action: #selector(copyExample))
    private(set) lazy var primary = NSButton(title: "开始", target: self, action: #selector(primaryTapped))
    // 窄窗里放不下四个文字按钮，拷贝和重新生成用图标，悬停有说明。
    private(set) lazy var regenerate = Self.iconButton("arrow.clockwise", "重新生成", self, #selector(start))
    private(set) lazy var copyButton = Self.iconButton("doc.on.doc", "拷贝结果", self, #selector(copyResult))
    private(set) lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))

    init(document: DocumentViewController, target: DocumentViewController.RewriteTarget,
         store: ConfigStore = .shared, instruction text: String = "", client: AIClient? = nil) {
        self.document = document
        self.target = target
        prompt = AIPrompt(original: target.original, selection: target.selection)
        self.store = store
        self.client = client ?? AIClient(environment: store.environment)
        selectionAvailable = target.selection
        super.init(nibName: nil, bundle: nil)
        instruction.stringValue = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func iconButton(_ symbol: String, _ label: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    var recentInstructions: [String] {
        store.defaults.stringArray(forKey: Self.recentKey) ?? []
    }

    override func loadView() {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        quote.textColor = .secondaryLabelColor
        quote.lineBreakMode = .byTruncatingTail
        // 只占一行，高度固定，切换范围时小窗不会跳。
        quote.maximumNumberOfLines = 1
        quote.usesSingleLineMode = true
        quote.cell?.truncatesLastVisibleLine = true
        quote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        quote.setContentHuggingPriority(.defaultLow, for: .horizontal)
        scope.controlSize = .small
        scope.font = small
        scope.target = self
        scope.action = #selector(changeScope)
        scope.setAccessibilityLabel("范围")
        // 没有选区也照样显示，只是「选中」不能点，位置始终不变。
        scope.setEnabled(selectionAvailable, forSegment: 0)
        instruction.placeholderString = "想怎么改？例如：口语化一点"
        instruction.setAccessibilityLabel("要求")
        instruction.completes = true
        instruction.numberOfVisibleItems = 8
        instruction.delegate = self
        instruction.addItems(withObjectValues: recentInstructions)
        provider.controlSize = .small
        provider.font = small
        provider.target = self
        provider.action = #selector(parametersChanged)
        provider.setAccessibilityLabel("模型")
        provider.cell?.lineBreakMode = .byTruncatingTail
        provider.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        host.font = small
        host.lineBreakMode = .byTruncatingMiddle
        host.textColor = .tertiaryLabelColor
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.textColor = .secondaryLabelColor
        status.font = small
        status.maximumNumberOfLines = 3
        status.preferredMaxLayoutWidth = Self.width - 28
        display.controlSize = .small
        display.font = small
        display.target = self
        display.action = #selector(displayChanged)
        for button in [cancelButton, copyButton, regenerate, primary, copyExampleButton] {
            button.controlSize = .small
            button.font = small
        }
        cancelButton.keyEquivalent = "\u{1b}"

        output.isEditable = false
        output.isSelectable = true
        output.isVerticallyResizable = true
        output.isHorizontallyResizable = false
        output.autoresizingMask = [.width]
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width: 6, height: 6)
        output.drawsBackground = false
        output.setAccessibilityLabel("改写预览")
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = output
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true

        let note = NSTextField(wrappingLabelWithString: "还没有配置 AI 模型。拷贝示例，粘进配置文件、填上 Key 保存即可。")
        note.font = small
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = Self.width - 28
        let open = NSButton(title: "打开配置文件", target: self, action: #selector(openConfig))
        open.controlSize = .small
        open.font = small
        empty.orientation = .vertical
        empty.alignment = .leading
        empty.spacing = 8
        empty.addArrangedSubview(note)
        empty.addArrangedSubview(NSStackView(views: [copyExampleButton, open]))

        // 引用占满左边、超长截断，「选中 / 全文」钉在右边，引用长短都不会把它挤动。
        let header = NSStackView(views: [quote, scope])
        header.alignment = .centerY
        header.distribution = .fill
        header.spacing = 8
        scope.setContentHuggingPriority(.required, for: .horizontal)
        scope.setContentCompressionResistancePriority(.required, for: .horizontal)
        let model = NSStackView(views: [provider, host])
        model.spacing = 6
        let buttons = NSStackView(views: [display, NSView(), copyButton, regenerate, cancelButton, primary])
        buttons.spacing = 4
        let root = NSStackView(views: [header, instruction, model, status, empty, scroll, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        root.setCustomSpacing(10, after: instruction)
        for row in root.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        }
        root.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged),
                                               name: .silkConfigDidChange, object: store)
        updateScope()
        configChanged()
        resetOutput()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(instruction)
        playGlow()
    }

    /// 打开时沿小窗边缘亮起一圈炫彩光，播完自己移除，不挡点击。
    private(set) weak var glow: SiriGlowView?
    /// 光从哪个方向铺开（弧度，以小窗中心为原点），由弹出的地方根据箭头位置设置。默认从上边。
    /// 弹出框可能在 show 里就出现了，所以这里也同步给正在播放的光圈。
    var glowStartAngle: CGFloat = .pi / 2 {
        didSet { glow?.startAngle = glowStartAngle }
    }

    private func playGlow() {
        guard glow == nil else { return }
        // 小窗弹出后高度还会按内容调整，用约束贴住四边，光圈始终围满整个小窗。
        let glow = SiriGlowView(frame: view.bounds)
        glow.translatesAutoresizingMaskIntoConstraints = false
        glow.startAngle = glowStartAngle
        view.addSubview(glow, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            glow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glow.topAnchor.constraint(equalTo: view.topAnchor),
            glow.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.glow = glow
        glow.play()
    }

    override func viewWillDisappear() {
        closeSession()
        super.viewWillDisappear()
    }

    private func closeSession() {
        guard !closed else { return }
        closed = true
        task?.cancel()
        task = nil
        document.endRewrite()
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }

    // MARK: - 小窗

    /// 生成中或已有结果时，点到别处不关，免得结果丢掉。用 Esc 或「取消」关。
    func popoverShouldClose(_ popover: NSPopover) -> Bool { task == nil && result == nil }

    func popoverDidClose(_ notification: Notification) { closeSession() }

    private func updateSize() {
        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: Self.width, height: view.fittingSize.height)
    }

    // MARK: - 参数

    private var model: AIProvider? {
        let index = provider.indexOfSelectedItem
        return models.indices.contains(index) ? models[index] : nil
    }

    @objc private func configChanged() {
        // 本次请求结束前保留原模型和主机名。重载本身绝不发起请求。
        guard task == nil, !closed else { return }
        let ai = store.config.ai
        let name = model?.name ?? store.defaults.string(forKey: "aiProvider")
        models = ai.providers
        provider.removeAllItems()
        provider.addItems(withTitles: models.map(\.name))
        if let index = ai.providerIndex(preferred: name) {
            provider.selectItem(at: index)
        }
        refresh()
    }

    @objc private func parametersChanged() {
        if let name = model?.name { store.defaults.set(name, forKey: "aiProvider") }
        refresh()
    }

    /// 最近用过的要求放在下拉里，最新的在最上面，同样的要求只留一条。
    private func rememberInstruction(_ text: String) {
        var recent = recentInstructions.filter { $0 != text }
        recent.insert(text, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        store.defaults.set(recent, forKey: Self.recentKey)
        instruction.removeAllItems()
        instruction.addItems(withObjectValues: recent)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        // 下拉选中后 stringValue 要到下一轮才更新。
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// 回车：开始、替换或按改过的要求重新生成。Esc：关掉小窗。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if primary.isEnabled { primaryTapped() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelTapped()
            return true
        default:
            return false
        }
    }

    private var currentInstruction: String { instruction.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canStart: Bool {
        !stale && model != nil && !currentInstruction.isEmpty && !prompt.body.allSatisfy(\.isWhitespace)
    }
    /// 结果还对得上输入框里的要求，回车才是替换。
    private var replaceable: Bool { result != nil && resultInstruction == currentInstruction }

    private func refresh() {
        let running = task != nil
        let ready = result != nil
        let needsModel = model == nil && !ready
        empty.isHidden = !needsModel
        scroll.isHidden = needsModel || (!running && !ready && output.string.isEmpty)
        provider.superview?.isHidden = model == nil
        provider.isEnabled = !running
        host.stringValue = model.map { "发送到 \($0.host)" } ?? ""
        host.toolTip = host.stringValue
        status.isHidden = status.stringValue.isEmpty
        scope.isEnabled = !running
        instruction.isEnabled = !running
        primary.title = running ? "停止" : replaceable ? "替换" : "开始"
        primary.isEnabled = running || (replaceable ? !truncated && !stale : canStart)
        regenerate.isHidden = !ready
        regenerate.isEnabled = !running && canStart
        copyButton.isHidden = !ready
        display.isHidden = !ready
        updateSize()
    }

    // MARK: - 范围

    private func updateScope() {
        let whole = target.selection ? AIPrompt(original: document.text, selection: false) : prompt
        if target.selection {
            let flat = target.original.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            quote.stringValue = "「\(flat)」"
            quote.toolTip = target.original
        } else {
            quote.stringValue = "全文 · \(whole.body.count.formatted()) 字"
            quote.toolTip = selectionAvailable ? nil : "在编辑器里选中一段，可以只改那一段"
        }
        scope.selectedSegment = target.selection ? 0 : 1
    }

    /// 小窗开着时用户又选了一段：没在生成就换成新选区，要求保留，旧结果作废。换了返回 true。
    @discardableResult
    func followSelection(previewContext: PreviewContext?) -> Bool {
        guard !closed, task == nil, let next = document.followRewriteSelection(previewContext: previewContext) else {
            return false
        }
        target = next
        prompt = AIPrompt(original: next.original, selection: true)
        selectionAvailable = true
        scope.setEnabled(true, forSegment: 0)
        updateScope()
        resetOutput()
        return true
    }

    @objc private func changeScope() {
        let selection = selectionAvailable && scope.selectedSegment == 0
        guard selection != target.selection else { return }
        guard let next = document.rewriteTarget(selection: selection) else {
            updateScope()
            status.stringValue = "选区已变化，请重新选择后再试。"
            refresh()
            return
        }
        target = next
        prompt = AIPrompt(original: next.original, selection: next.selection)
        updateScope()
        resetOutput()
    }

    // MARK: - 生成

    private func text(_ string: String, monospaced: Bool = false) -> NSAttributedString {
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 13)
        return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
    }

    private func resetOutput() {
        result = nil
        resultInstruction = nil
        truncated = false
        stale = false
        output.string = ""
        status.stringValue = showLengthWarning ? longText : ""
        refresh()
    }

    @objc private func primaryTapped() {
        if let task {
            task.cancel()
            self.task = nil
            configChanged()
            resetOutput()
            status.stringValue = "已停止"
            refresh()
        } else if replaceable, let result {
            guard document.applyRewrite(result, to: target, truncated: truncated) else {
                stale = true
                status.stringValue = "文档在生成期间被修改了，结果没有写入。可以拷贝结果后手动处理。"
                refresh()
                return
            }
            cancelTapped()
        } else {
            start()
        }
    }

    @objc private func start() {
        guard !closed, task == nil, canStart, let model else { return }
        guard document.isCurrent(target) else {
            stale = true
            status.stringValue = "文档已变化，请关掉小窗后重新选择要改写的内容。"
            refresh()
            return
        }
        store.defaults.set(model.name, forKey: "aiProvider")
        let instructionText = currentInstruction
        rememberInstruction(instructionText)
        resetOutput()
        let prompt = self.prompt
        let request = prompt.request(instruction: instructionText)
        let warning = showLengthWarning ? longText + "。 " : ""
        status.stringValue = warning + (model.apiKey.hasPrefix("env:") ? "正在读取环境变量…" : "正在生成…")
        task = Task { [weak self, client] in
            var raw = ""
            var truncated = false
            do {
                try Task.checkCancellation()
                for try await event in client.stream(request, provider: model) {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .thinking:
                        status.stringValue = warning + "模型思考中…"
                    case .text(let chunk):
                        status.stringValue = warning + "正在生成…"
                        raw += chunk
                        output.textStorage?.append(text(chunk))
                        output.scrollToEndOfDocument(nil)
                    case .truncated: truncated = true
                    }
                    refresh()
                }
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                if prompt.cleanedBody(raw).isEmpty {
                    showError("模型没有返回内容")
                } else {
                    self.truncated = truncated
                    result = prompt.cleaned(raw)
                    resultInstruction = instructionText
                    status.stringValue = truncated ? "输出被截断，结果不完整。可以调大配置里的 max-tokens，或选中一部分再处理" : ""
                    display.selectedSegment = 0
                    showResult()
                    configChanged()
                    view.window?.makeFirstResponder(instruction)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                showError(error.localizedDescription)
            }
        }
        refresh()
    }

    private func showError(_ message: String) {
        status.stringValue = ""
        output.textStorage?.setAttributedString(text(message))
        output.scrollToBeginningOfDocument(nil)
        configChanged()
    }

    private func showResult() {
        guard let result else { return }
        if display.selectedSegment == 0 {
            output.textStorage?.setAttributedString(DiffSheet.render(LineDiff.lines(old: target.original, new: result)))
        } else {
            output.textStorage?.setAttributedString(text(result))
        }
        output.scrollToBeginningOfDocument(nil)
    }

    @objc private func displayChanged() {
        showResult()
        refresh()
    }

    @objc private func copyResult() {
        guard let result else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
    }

    @objc private func cancelTapped() {
        closeSession()
        presentingPopover?.close()
    }

    /// 由窗口在弹出时设置，用来在 Esc、取消、替换后关掉自己。
    weak var presentingPopover: NSPopover?

    @objc private func openConfig() { store.openConfig() }

    @objc private func copyExample() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(Self.exampleConfig, forType: .string)
    }
}
