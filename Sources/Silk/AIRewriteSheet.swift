import AppKit

@MainActor
final class AIRewriteSheet: NSViewController, NSTextFieldDelegate {
    private let document: DocumentViewController
    private var target: DocumentViewController.RewriteTarget
    private let store: ConfigStore
    private let client: AIClient
    private var automatic: Bool
    private var task: Task<Void, Never>?
    private var result: String?
    private var truncated = false
    private var stale = false
    private var models: [AIProvider] = []
    private let selectionAvailable: Bool
    private var closed = false

    let actions, styles: PresetPicker
    let scope = NSSegmentedControl()
    let fullScope = NSTextField(labelWithString: "")
    let scopeHint = NSTextField(labelWithString: "在编辑器里选中一段，可以只改那一段")
    let extra = NSTextField()
    let provider = NSPopUpButton()
    let host = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    let output = NSTextView()
    let display = NSSegmentedControl(labels: ["排版对比", "结果", "源码差异"], trackingMode: .selectOne, target: nil, action: nil)
    let comparison = RenderedComparison(frame: .zero)
    private let scroll = NSScrollView()
    private let empty = NSStackView()
    private let longText = "文档较长，可能超出模型上下文或被截断，建议选中一部分再处理"
    private var showLengthWarning: Bool { prompt.body.count > 60_000 }
    static let exampleConfig = """
    # 将下面的 sk-... 换成你的 DeepSeek API Key，保存后即可使用。
    [[ai.provider]]
    name = "DeepSeek"
    protocol = "openai"
    base-url = "https://api.deepseek.com/v1"
    api-key = "sk-..."
    model = "deepseek-chat"

    """
    private(set) lazy var copyExampleButton = NSButton(title: "拷贝示例配置", target: self, action: #selector(copyExample))
    private lazy var save = NSButton(title: "存为方向…", target: self, action: #selector(askName))
    private(set) lazy var primary = NSButton(title: "开始", target: self, action: #selector(primaryTapped))
    private(set) lazy var regenerate = NSButton(title: "重新生成", target: self, action: #selector(start))
    private(set) lazy var copyButton = NSButton(title: "拷贝结果", target: self, action: #selector(copyResult))
    private(set) lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))

    init(document: DocumentViewController, target: DocumentViewController.RewriteTarget,
         store: ConfigStore = .shared, direction: String? = nil, style: String? = nil,
         automatic: Bool = false, client: AIClient? = nil) {
        self.document = document
        self.target = target
        prompt = AIPrompt(original: target.original, selection: target.selection)
        self.store = store
        self.automatic = automatic
        self.client = client ?? AIClient(environment: store.environment)
        selectionAvailable = target.selection
        actions = PresetPicker(style: false, store: store)
        styles = PresetPicker(style: true, store: store)
        super.init(nibName: nil, bundle: nil)
        let ai = store.config.ai
        let choice = direction ?? store.defaults.string(forKey: "aiAction")
        actions.update(ai.actions, selected: actionName(choice))
        styles.update(ai.styles, selected: style ?? store.defaults.string(forKey: "aiStyle"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func actionName(_ wanted: String?) -> String? {
        let presets = store.config.ai.actions
        if wanted == "" { return nil }
        return presets.first { $0.name == wanted }?.name ?? presets.first?.name
    }

    override func loadView() {
        let size = RenderedComparison.sheetSize
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        let title = NSTextField(labelWithString: "AI 整理与改写")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        scope.trackingMode = .selectOne
        scope.target = self
        scope.action = #selector(changeScope)
        scope.setAccessibilityLabel("范围")
        scopeHint.textColor = .secondaryLabelColor
        updateScope()
        actions.onChange = { [weak self] in self?.parametersChanged() }
        styles.onChange = { [weak self] in self?.parametersChanged() }
        extra.placeholderString = "例如：控制在 500 字以内，保留第二段的比喻"
        extra.setAccessibilityLabel("补充要求")
        extra.delegate = self
        extra.setContentHuggingPriority(.defaultLow, for: .horizontal)
        extra.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        provider.target = self
        provider.action = #selector(parametersChanged)
        provider.setAccessibilityLabel("模型")
        provider.widthAnchor.constraint(equalToConstant: 190).isActive = true
        provider.cell?.lineBreakMode = .byTruncatingTail
        host.lineBreakMode = .byTruncatingMiddle
        host.textColor = .secondaryLabelColor
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.maximumNumberOfLines = 2
        status.preferredMaxLayoutWidth = size.width - 40
        display.target = self
        display.action = #selector(displayChanged)
        primary.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1b}"
        primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 78).isActive = true

        func row(_ label: String, _ controls: [NSView]) -> NSStackView {
            let caption = NSTextField(labelWithString: label)
            caption.textColor = .secondaryLabelColor
            caption.widthAnchor.constraint(equalToConstant: 36).isActive = true
            let row = NSStackView(views: [caption] + controls)
            row.alignment = .centerY
            row.spacing = 10
            return row
        }
        let fields = NSStackView(views: [
            title, row("范围", selectionAvailable ? [scope] : [fullScope, scopeHint]),
            row("方向", [actions]), row("风格", [styles]),
            row("补充", [extra, save]), row("模型", [provider, host]), status,
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 9
        for field in fields.arrangedSubviews.dropFirst() {
            field.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        }
        output.isEditable = false
        output.isSelectable = true
        output.isVerticallyResizable = true
        output.isHorizontallyResizable = false
        output.autoresizingMask = [.width]
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width: 8, height: 8)
        output.backgroundColor = .textBackgroundColor
        output.setAccessibilityLabel("改写预览")
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.documentView = output

        let note = NSTextField(wrappingLabelWithString: "还没有配置 AI 模型。拷贝示例，粘进配置文件、填上 Key 保存即可。")
        note.alignment = .center
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 440
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 14
        empty.addArrangedSubview(note)
        let open = NSButton(title: "打开配置文件", target: self, action: #selector(openConfig))
        empty.addArrangedSubview(NSStackView(views: [copyExampleButton, open]))
        let buttons = NSStackView(views: [display, NSView(), cancelButton, copyButton, regenerate, primary])
        for sub in [fields, scroll, comparison, empty, buttons] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(sub)
        }
        for sub in [fields, scroll, comparison, buttons] {
            sub.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20).isActive = true
            sub.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20).isActive = true
        }
        NSLayoutConstraint.activate([
            fields.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            scroll.topAnchor.constraint(equalTo: fields.bottomAnchor, constant: 8),
            comparison.topAnchor.constraint(equalTo: scroll.topAnchor),
            comparison.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 14),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])
        view = root
        preferredContentSize = size
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged),
                                               name: .silkConfigDidChange, object: store)
        configChanged()
        resetOutput()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if automatic {
            automatic = false
            if canStart { start() }
        }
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
    }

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
        actions.update(ai.actions, selected: actionName(actions.selected?.name ?? ""))
        styles.update(ai.styles, selected: styles.selected?.name)
        refresh()
    }

    private func remember() {
        store.defaults.set(actions.selected?.name ?? "", forKey: "aiAction")
        store.defaults.set(styles.selected?.name ?? "", forKey: "aiStyle")
        if let name = model?.name { store.defaults.set(name, forKey: "aiProvider") }
    }

    @objc private func parametersChanged() {
        remember()
        refresh()
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private var hasExtra: Bool { !extra.stringValue.allSatisfy(\.isWhitespace) }
    private var prompt: AIPrompt
    private var canStart: Bool {
        !stale && model != nil && (actions.selected != nil || hasExtra) && !prompt.body.allSatisfy(\.isWhitespace)
    }

    private func refresh() {
        let running = task != nil
        let ready = result != nil
        let needsModel = model == nil && !ready
        empty.isHidden = !needsModel
        let formatted = ready && display.selectedSegment != 2
        comparison.isHidden = !formatted
        scroll.isHidden = needsModel || formatted
        provider.isEnabled = !running && model != nil
        host.stringValue = model.map { "将发送到 \($0.host)" } ?? ""
        host.toolTip = host.stringValue
        actions.isEnabled = !running
        styles.isEnabled = !running
        scope.isEnabled = !running && selectionAvailable
        extra.isEnabled = !running
        save.isEnabled = !running && hasExtra
        primary.title = running ? "停止" : ready ? "替换" : "开始"
        primary.isEnabled = running || (ready ? !truncated && !stale : canStart)
        regenerate.isEnabled = ready && !running && canStart
        copyButton.isEnabled = ready
        display.isHidden = !ready
    }

    private func updateScope() {
        guard selectionAvailable else {
            fullScope.stringValue = "全文 · \(prompt.body.count.formatted()) 字"
            return
        }
        let selected = document.rewriteSelectionText
        let lines = LineDiff.split(selected).count - (selected.last?.isNewline == true ? 1 : 0)
        let whole = target.selection ? AIPrompt(original: document.text, selection: false) : prompt
        scope.segmentCount = 2
        scope.setLabel("选中部分 \(lines) 行", forSegment: 0)
        scope.setLabel("全文 \(whole.body.count.formatted()) 字", forSegment: 1)
        scope.selectedSegment = target.selection ? 0 : 1
    }

    @objc private func changeScope() {
        let selection = selectionAvailable && scope.selectedSegment == 0
        guard selection != target.selection else { return }
        guard let next = document.rewriteTarget(selection: selection) else {
            updateScope()
            status.stringValue = "选区已变化，请重新选择后再试。"
            return
        }
        target = next
        prompt = AIPrompt(original: next.original, selection: next.selection)
        updateScope()
        resetOutput()
    }

    private func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.labelColor,
        ])
    }

    private func resetOutput() {
        result = nil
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
        } else if let result {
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
            status.stringValue = "文档已变化，请关闭表单后重新选择要改写的内容。"
            refresh()
            return
        }
        remember()
        resetOutput()
        let prompt = self.prompt
        // 选区只单独发送给模型。对比用生成开始时的本地全文，避免把片段当独立文档排版。
        let original = document.text
        let range = target.range
        let base = document.fileURL?.deletingLastPathComponent() ?? .homeDirectory
        let request = prompt.request(action: actions.selected, style: styles.selected, extra: extra.stringValue)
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
                        output.textStorage?.append(plain(chunk))
                        output.scrollToEndOfDocument(nil)
                    case .truncated: truncated = true
                    }
                }
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                if prompt.cleanedBody(raw).isEmpty {
                    showError("模型没有返回内容")
                } else {
                    self.truncated = truncated
                    let final = prompt.cleaned(raw)
                    result = final
                    status.stringValue = truncated ? "输出被截断，结果不完整。可以调大配置里的 max-tokens，或选中一部分再处理" : ""
                    output.string = ""
                    display.selectedSegment = 0
                    comparison.resultOnly = false
                    comparison.show(.rewrite(original, range: range, result: final, base: base))
                    configChanged()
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
        output.textStorage?.setAttributedString(plain(message))
        output.scrollToBeginningOfDocument(nil)
        configChanged()
    }

    @objc private func displayChanged() {
        guard let result else { return }
        if display.selectedSegment == 2 {
            output.textStorage?.setAttributedString(DiffSheet.render(LineDiff.lines(old: target.original, new: result)))
            output.scrollToBeginningOfDocument(nil)
        } else {
            comparison.resultOnly = display.selectedSegment == 1
        }
        refresh()
    }

    @objc private func copyResult() {
        guard let result else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
    }

    @objc private func cancelTapped() {
        closeSession()
        if presentingViewController != nil { dismiss(nil) }
    }

    @objc private func openConfig() { store.openConfig() }

    @objc private func copyExample() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(Self.exampleConfig, forType: .string)
    }

    @objc private func askName() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "存为方向"
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 24))
        name.placeholderString = "方向名称"
        alert.accessoryView = name
        alert.addButton(withTitle: "存储")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { try saveAction(named: name.stringValue) }
            catch { status.stringValue = error.localizedDescription }
        }
    }

    private struct SaveFailure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    func saveAction(named name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = extra.stringValue
        guard !name.isEmpty, hasExtra else { throw SaveFailure("请填写方向名称和补充要求") }
        guard text.utf8.count <= 64 * 1024 else { throw SaveFailure("prompt 不能超过 64 KiB") }
        // 编辑器可能刚保存，目录事件还在防抖中。
        store.reload()
        guard !store.loadFailed else { throw SaveFailure("请先修正配置文件中的问题，再存为方向。") }
        guard !store.config.ai.actionNames.contains(name) else { throw SaveFailure("已有同名方向，换个名字") }
        try store.append(AIPrompt.actionTOML(name: name, prompt: text))
        guard store.config.ai.actions.contains(where: { $0.name == name }) else {
            throw SaveFailure("方向已追加，请先修正配置文件中的问题。")
        }
        actions.update(store.config.ai.actions, selected: name)
        extra.stringValue = ""
        parametersChanged()
    }
}

/// 方向和风格共用五格。下拉菜单按当前可见项的补集重建，临时让位的项也能选回来。
@MainActor
final class PresetPicker: NSStackView {
    private let style: Bool
    private let store: ConfigStore
    private let segments = Segments(frame: .zero)
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private var presets: [AIPreset] = []
    private var visible: [AIPreset?] = []
    private(set) var selected: AIPreset?
    var onChange: (() -> Void)?
    var isEnabled = true {
        didSet {
            segments.isEnabled = isEnabled
            more.isEnabled = isEnabled
        }
    }

    init(style: Bool, store: ConfigStore) {
        self.style = style
        self.store = store
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        segments.trackingMode = .selectOne
        segments.target = self
        segments.action = #selector(chooseSegment)
        segments.lineBreakMode = .byTruncatingTail
        segments.setAccessibilityLabel(style ? "风格" : "方向")
        more.setAccessibilityLabel(style ? "更多风格" : "更多方向")
        addArrangedSubview(segments)
        addArrangedSubview(more)
        segments.widthAnchor.constraint(lessThanOrEqualToConstant: 556).isActive = true
        more.widthAnchor.constraint(equalToConstant: 82).isActive = true
        update([], selected: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ presets: [AIPreset], selected name: String?) {
        self.presets = presets
        selected = presets.first { $0.name == name }
        visible = style ? [nil] : []
        visible.append(contentsOf: presets.prefix(5 - visible.count).map { Optional($0) })
        if let selected, !visible.contains(where: { $0?.name == selected.name }) {
            visible[visible.count - 1] = selected
        }

        segments.isHidden = visible.isEmpty
        segments.segmentCount = visible.count
        let font = segments.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        for (index, preset) in visible.enumerated() {
            let label = preset?.name ?? "无"
            let width = ceil((label as NSString).size(withAttributes: [.font: font]).width) + 26
            let hint = preset?.hint ?? "不使用风格"
            segments.setLabel(label, forSegment: index)
            segments.setWidth(min(100, max(44, width)), forSegment: index)
            segments.setToolTip(width > 100 ? label + "\n" + hint : hint, forSegment: index)
        }
        syncSelection()

        more.removeAllItems()
        more.addItem(withTitle: "更多")
        for preset in presets where !visible.contains(where: { $0?.name == preset.name }) {
            let item = NSMenuItem(title: preset.name, action: #selector(chooseMore(_:)), keyEquivalent: "")
            item.representedObject = preset.name
            item.toolTip = preset.hint
            item.target = self
            more.menu?.addItem(item)
        }
        if more.numberOfItems > 1 { more.menu?.addItem(.separator()) }
        let open = NSMenuItem(title: "打开配置文件", action: #selector(openConfig), keyEquivalent: "")
        open.target = self
        more.menu?.addItem(open)
    }

    private func syncSelection() {
        guard !visible.isEmpty else { return }
        segments.selectedSegment = visible.firstIndex { $0?.name == selected?.name } ?? -1
    }

    @objc private func chooseSegment() {
        let index = segments.selectedSegment
        guard isEnabled, visible.indices.contains(index) else { return }
        let name = visible[index]?.name
        update(presets, selected: !style && selected?.name == name ? nil : name)
        onChange?()
    }

    @objc private func chooseMore(_ item: NSMenuItem) {
        guard isEnabled, let name = item.representedObject as? String else { return }
        update(presets, selected: name)
        onChange?()
    }

    @objc private func openConfig() { store.openConfig() }

    private final class Segments: NSSegmentedControl {
        override func mouseDown(with event: NSEvent) {
            // 让 .selectOne 再点原方向也有选择变化。拖出控件取消时恢复之前的选择。
            let picker = target as? PresetPicker
            if picker?.style == false && isEnabled { selectedSegment = -1 }
            super.mouseDown(with: event)
            picker?.syncSelection()
        }
    }
}
