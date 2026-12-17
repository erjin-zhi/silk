import AppKit

enum DisplayAdjustment: String {
    case zoom, editorFontSize
    private var baselineKey: String { rawValue + "Baseline" }
    func retained(_ value: Double?, baseline: Double?, configured: Double) -> Double? {
        guard configured == (baseline ?? (self == .zoom ? 1 : 15)), let value else { return nil }
        return self == .zoom ? (SilkConfig.zoomLevels.contains(value) ? value : nil) : ((11...28).contains(value) ? value : nil)
    }
    @MainActor private func configured(in store: ConfigStore) -> Double { self == .zoom ? store.config.zoom : Double(store.config.editorFontSize) }
    @MainActor func current(in store: ConfigStore) -> CGFloat {
        let d = store.defaults, cfg = configured(in: store)
        guard let saved = d.object(forKey: rawValue) as? Double else { return cfg }
        if let v = retained(saved, baseline: d.object(forKey: baselineKey) as? Double, configured: cfg) { return v }
        d.removeObject(forKey: rawValue); d.removeObject(forKey: baselineKey); return cfg
    }
    @MainActor func remember(_ value: CGFloat, in store: ConfigStore) { store.defaults.set(configured(in: store), forKey: baselineKey); store.defaults.set(Double(value), forKey: rawValue) }
}

@MainActor
final class DocumentViewController: NSViewController, NSTextViewDelegate {
    private let split = NSSplitViewController(), editor: EditorView, preview = PreviewController(), banner = ChangeBanner(), store: ConfigStore
    private(set) lazy var editorAIButton = SelectionAIButton(target: self, action: #selector(aiButtonTapped(_:)))
    private(set) lazy var previewAIButton = SelectionAIButton(target: self, action: #selector(aiButtonTapped(_:)))
    private var editorItem: NSSplitViewItem!, previewItem: NSSplitViewItem!, session: DocumentSession?, comparing: DocumentSession?
    private var printRenderer: PrintRenderer?, rewriting: RewriteTarget?, autosaveWork: DispatchWorkItem?
    private let historyRoot: URL?
    private var historyTask: Task<Void, Never>?
    private(set) var history: EditHistory?
    private var previewSelection: SelectionRects?, previewTopLine: Double = 0, positions: [URL: Double] = [:], editorDrivingUntil: TimeInterval = 0, applyingRewrite = false, bannerState = BannerState.hidden

    var fileURL: URL? { session?.url }
    private(set) var isDirty = false { didSet { onDirtyChange?(isDirty) } }
    private(set) var mode: ViewMode, zoom: CGFloat, editorFontSize: CGFloat, lastFragment: String?, leavePromptOpen = false
    var autosaveWhileTyping = false
    var isComparing: Bool { comparing != nil }
    var isRewriting: Bool { rewriting != nil }
    var text: String { editor.string }
    var selectedText: String { mode == .read ? "" : (editor.string as NSString).substring(with: editor.textView.selectedRange()) }
    var canRewrite: Bool { canEditDocument && AIPrompt.hasBody(in: editor.string) }

    var onAIButton: ((_ fromPreview: Bool) -> Void)?, onDirtyChange: ((Bool) -> Void)?, onModeChange: ((ViewMode) -> Void)?
    var onOpenLink: ((URL, String?) -> Void)?, onPreviewRewrite: ((PreviewContext) -> Void)?
    var onRewriteSelectionChange: ((_ previewContext: PreviewContext?, _ focus: Bool) -> Void)?, onSessionChange: (() -> Void)?, onCompare: (() -> Void)?

    enum LeaveChoice { case retry, discard, cancel }
    private enum BannerState { case hidden, conflict, failed }
    struct RewriteTarget { let original: String, selection: Bool, document: String; fileprivate let session: DocumentSession; let range: NSRange; fileprivate let selectedRange: NSRange?, id = UUID() }
    lazy var promptForLeaving: (DocumentSession.SaveResult, @escaping (LeaveChoice) -> Void) -> Void = { [weak self] r, a in self?.showLeaveAlert(r, a) }

    private static let modeKey = "viewMode", unresolvedSelectionMsg = "无法准确定位选区，未发送内容。请在源码中选中文字后再试。"
    static let editorFontSizeRange: ClosedRange<CGFloat> = 11...28
    private static func openingMode(in store: ConfigStore, singleFile: Bool) -> ViewMode {
        if let fixed = ViewMode(rawValue: store.config.mode) { return fixed }
        return singleFile ? .read : ViewMode(rawValue: store.defaults.string(forKey: modeKey) ?? "") ?? .split
    }

    init(store: ConfigStore = .shared, singleFile: Bool = false, historyRoot: URL? = nil) {
        self.historyRoot = historyRoot
        self.store = store; mode = Self.openingMode(in: store, singleFile: singleFile); zoom = DisplayAdjustment.zoom.current(in: store); editorFontSize = DisplayAdjustment.editorFontSize.current(in: store)
        editor = EditorView(fontSize: editorFontSize * zoom, fontName: store.config.editorFont); super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged), name: .silkConfigDidChange, object: store)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func configChanged() {
        let z = DisplayAdjustment.zoom.current(in: store); if z != zoom { zoom = z; preview.setZoom(zoom) }
        editorFontSize = DisplayAdjustment.editorFontSize.current(in: store); updateEditorFont()
    }
    private func updateEditorFont() { editor.setFont(size: editorFontSize * zoom, name: store.config.editorFont) }

    override func loadView() {
        view = NSView()
        func pane(_ v: NSView) -> NSSplitViewItem { let vc = NSViewController(); vc.view = v; let i = NSSplitViewItem(viewController: vc); i.canCollapse = true; i.minimumThickness = 240; i.holdingPriority = .init(260); return i }
        editorItem = pane(editor); previewItem = pane(preview.webView)
        split.splitView.isVertical = true; split.splitView.dividerStyle = .thin; split.addSplitViewItem(editorItem); split.addSplitViewItem(previewItem); addChild(split)
        view.addSubview(split.view); split.view.pin(to: view)
        banner.translatesAutoresizingMaskIntoConstraints = false; banner.isHidden = true; view.addSubview(banner)
        NSLayoutConstraint.activate([banner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10), banner.centerXAnchor.constraint(equalTo: view.centerXAnchor)])

        editor.textView.delegate = self; editor.textView.isEditable = false
        editor.onScroll = { [weak self] in self?.editorDidScroll($0) }; preview.onScroll = { [weak self] in self?.previewDidScroll($0) }
        preview.onClick = { [weak self] in self?.previewDidClick($0) }; preview.onLink = { [weak self] u, w in self?.onOpenLink?(u, w) }
        preview.webView.onContextMenu = { [weak self] in self?.addPreviewActions(to: $0) }; preview.onSelection = { [weak self] r, s in self?.previewSelectionChanged(r, same: s) }
        editor.textView.addSubview(editorAIButton); preview.webView.addSubview(previewAIButton)
        NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled), name: NSView.boundsDidChangeNotification, object: editor.contentView)
        preview.setZoom(zoom)
        banner.onPrimary = { [weak self] in self?.bannerPrimary() }; banner.onSecondary = { [weak self] in if self?.bannerState == .conflict { self?.loadDiskVersion(beep: false) } }; banner.onTertiary = { [weak self] in self?.onCompare?() }
        applyMode()
    }

    override func viewDidLayout() { super.viewDidLayout(); let top = view.safeAreaInsets.top; if preview.webView.obscuredContentInsets.top != top { preview.webView.obscuredContentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0) } }
    override func viewDidAppear() { super.viewDidAppear(); if mode == .split { split.splitView.setPosition(split.splitView.bounds.width / 2, ofDividerAt: 0) } }

    func open(_ url: URL, fragment: String? = nil, singleFile: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if url.path == fileURL?.path { if let fragment { scrollToFragment(fragment) }; completion?(true); return }
        if isComparing || isRewriting { NSSound.beep(); view.window?.makeKeyAndOrderFront(nil); completion?(false); return }
        confirmLeaving { [weak self] ok in guard let self, ok else { completion?(false); return }; let loaded = self.load(url, fragment: fragment, singleFile: singleFile); completion?(loaded) }
    }

    private func load(_ url: URL, fragment: String?, singleFile: Bool) -> Bool {
        guard let session = try? DocumentSession(url: url) else { NSSound.beep(); return false }
        if let cur = fileURL { positions[cur] = previewTopLine }
        historyTask?.cancel()
        history = historyRoot.map { EditHistory(file: url, root: $0, text: session.text) }
        setMode(Self.openingMode(in: store, singleFile: singleFile), remember: false); self.session = session; isDirty = false; hideBanner()
        editor.textView.isEditable = true; editor.setText(session.text)
        let line = positions[url] ?? 0; previewTopLine = line; lastFragment = fragment
        preview.setDocument(session.text, base: url.deletingLastPathComponent(), line: line, hash: fragment)
        if mode != .read { editor.scrollToLine(line) }; return true
    }

    func scrollToFragment(_ fragment: String) { lastFragment = fragment; preview.scrollToId(fragment) }
    func showPlaceholder(_ message: String) { session = nil; history = nil; historyTask?.cancel(); isDirty = false; hideBanner(); editor.setText(""); editor.textView.isEditable = false; preview.setDocument("> " + message, base: FileManager.default.homeDirectoryForCurrentUser) }
    func saveIfNeeded() { if isDirty, comparing == nil, let session { handle(session.save(editor.string)) } }

    func confirmLeaving(_ proceed: @escaping (Bool) -> Void) {
        guard isDirty, let session else { return proceed(true) }
        if leavePromptOpen { NSSound.beep(); view.window?.makeKeyAndOrderFront(nil); return proceed(false) }
        let res = session.save(editor.string); handle(res); if res.isDone { proceed(true) } else { askBeforeLeaving(res, about: session, proceed) }
    }

    private func handle(_ result: DocumentSession.SaveResult) {
        switch result {
        case .saved, .unchanged: checkpoint(.saved); isDirty = false; hideBanner()
        case .conflict(let c): showConflict(c)
        case .failed(let msg): banner.show(message: "存储失败：\(msg)", primary: "再试一次", secondary: nil); bannerState = .failed
        }
        onSessionChange?()
    }

    private func askBeforeLeaving(_ result: DocumentSession.SaveResult, about session: DocumentSession, _ proceed: @escaping (Bool) -> Void) {
        leavePromptOpen = true
        promptForLeaving(result) { [weak self] choice in
            guard let self else { return proceed(false) }
            self.leavePromptOpen = false; guard self.session === session else { return proceed(false) }
            switch choice {
            case .retry:
                let retry = if case .conflict = result { session.overwrite(with: self.editor.string) } else { session.save(self.editor.string) }
                self.handle(retry); if retry.isDone { proceed(true) } else { self.askBeforeLeaving(retry, about: session, proceed) }
            case .discard:
                self.checkpoint()
                let t = session.discardChanges(); if !t.utf8.elementsEqual(self.editor.string.utf8) { self.editor.replaceKeepingPosition(with: t); self.preview.update(t) }
                self.checkpoint(.original)
                self.isDirty = false; self.hideBanner(); proceed(true)
            case .cancel: proceed(false)
            }
        }
    }

    private func showLeaveAlert(_ result: DocumentSession.SaveResult, _ answer: @escaping (LeaveChoice) -> Void) {
        let (info, first): (String, String)
        switch result {
        case .conflict(.modified): (info, first) = ("文件在磁盘上被别的程序改过了。用你的修改覆盖它，还是放弃你的修改？", "用我的修改覆盖")
        case .conflict(.deleted): (info, first) = ("文件在磁盘上被删除或移走了。要用你的内容重新存一份吗？", "重新存储")
        case .failed(let msg): (info, first) = ("存储失败：\(msg)", "再试一次")
        default: return answer(.discard)
        }
        let a = makeAlert("「\(fileURL?.lastPathComponent ?? "文档")」的修改还没存下来", info: info, style: .warning, buttons: [first, "放弃我的修改", "取消"])
        let respond: (NSApplication.ModalResponse) -> Void = { answer($0 == .alertFirstButtonReturn ? .retry : $0 == .alertSecondButtonReturn ? .discard : .cancel) }
        if let w = view.window { w.makeKeyAndOrderFront(nil); a.beginSheetModal(for: w, completionHandler: respond) } else { respond(a.runModal()) }
    }

    func filesDidChange(_ paths: Set<String>) {
        guard let session, let url = fileURL, MarkdownFiles.paths(paths, mention: url) else { return }
        switch session.diskDidChange(editorText: editor.string, isDirty: isDirty) {
        case .none:
            if session.conflict == nil, bannerState == .conflict { hideBanner() }
            if isDirty && session.text.utf8.elementsEqual(editor.string.utf8) { checkpoint(.saved); isDirty = false }
        case .reloaded(let t): editor.replaceKeepingPosition(with: t); checkpoint(.original); isDirty = false; preview.update(t)
        case .conflict(let c): showConflict(c)
        }
    }

    private func showConflict(_ conflict: DocumentSession.Conflict) {
        if case .modified = conflict { banner.show(message: "文件在磁盘上被修改了，你的修改还没存", primary: "保留我的修改", secondary: "载入磁盘版本", tertiary: "比较…") }
        else { banner.show(message: "文件在磁盘上被删除或移走了", primary: "重新存储", secondary: nil) }
        bannerState = .conflict
    }
    private func hideBanner() { banner.isHidden = true; bannerState = .hidden }
    private func bannerPrimary() { guard let session else { return }; if bannerState == .conflict { handle(session.overwrite(with: editor.string)) } else if bannerState == .failed { handle(session.save(editor.string)) } }

    func useFolderMode() { setMode(Self.openingMode(in: store, singleFile: false), remember: false) }

    func setMode(_ newMode: ViewMode, remember: Bool = true) {
        guard newMode != mode else { return }; let old = mode; mode = newMode
        if remember && store.config.mode == "last" { store.defaults.set(newMode.rawValue, forKey: Self.modeKey) }
        guard isViewLoaded else { onModeChange?(newMode); return }
        applyMode()
        if old == .read && newMode != .read { editor.scrollToLine(previewTopLine) }
        else if old == .source && newMode != .source { let l = editor.topLine; previewTopLine = l; preview.scrollToLine(l) }
        if newMode != .read { view.window?.makeFirstResponder(editor.textView); if newMode == .split { preview.highlightLine(editor.caretLine) } } else { view.window?.makeFirstResponder(preview.webView) }
        onModeChange?(newMode)
    }

    private func applyMode() {
        editorItem.isCollapsed = mode == .read; previewItem.isCollapsed = mode == .source; preview.setMode(mode)
        if mode == .split, split.splitView.bounds.width > 0 { split.splitView.setPosition(split.splitView.bounds.width / 2, ofDividerAt: 0) }
    }
    func changeZoom(by step: Int) {
        let lv = SilkConfig.zoomLevels, idx = lv.firstIndex { $0 >= Double(zoom) - 0.001 } ?? 3
        zoom = step == 0 ? 1 : CGFloat(lv[max(0, min(lv.count - 1, idx + step))]); DisplayAdjustment.zoom.remember(zoom, in: store); preview.setZoom(zoom); updateEditorFont()
    }
    func changeEditorFontSize(by step: Int) {
        let r = Self.editorFontSizeRange; editorFontSize = min(max(step == 0 ? CGFloat(store.config.editorFontSize) : editorFontSize + CGFloat(step), r.lowerBound), r.upperBound)
        DisplayAdjustment.editorFontSize.remember(editorFontSize, in: store); updateEditorFont()
    }

    func exportHTML(destination: URL? = nil, _ completion: @escaping (Result<String, any Error>) -> Void) {
        let fallback = fileURL?.deletingPathExtension().lastPathComponent ?? "未命名"
        preview.exportBody { completion($0.map { HTMLExport.document($0, fallbackTitle: fallback, destination: destination) }) }
    }

    func exportWord(_ completion: @escaping (Result<WordExport.Payload, any Error>) -> Void) {
        preview.exportWord(completion)
    }

    func printDocument(toPDF pdf: URL? = nil, completion: ((Result<Bool, any Error>) -> Void)? = nil) {
        guard let window = view.window, printRenderer == nil else { return }
        exportHTML { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let e): completion?(.failure(e))
            case .success(let html):
                let r = PrintRenderer.checkout(preferHTML: html); self.printRenderer = r
                Task { @MainActor [weak self] in
                    do { try await r.load(html, reuseIfSame: true) } catch { self?.printRenderer = nil; PrintRenderer.recycle(r); completion?(.failure(error)); return }
                    r.run(for: window, pdf: pdf) { [weak self] ok in self?.printRenderer = nil; PrintRenderer.recycle(r); completion?(.success(ok)) }
                }
            }
        }
    }

    func diskText() -> String? { fileURL.flatMap { try? TextFile.read($0).text } }
    func keepMyChanges() { if let session { handle(session.overwrite(with: editor.string)) } }
    func loadDiskVersion(beep: Bool = true) {
        guard let session, let t = session.takeDiskVersion() else { if beep { NSSound.beep() }; return }
        checkpoint(.edit); editor.replaceKeepingPosition(with: t); checkpoint(.original); isDirty = false; hideBanner(); preview.update(t)
    }
    func beginComparing() { comparing = session }
    func finishComparing(_ choice: DiffSheet.Choice) {
        let compared = comparing; comparing = nil; guard let compared, compared === session else { if choice != .close { NSSound.beep() }; return }
        if choice == .keepMine { keepMyChanges() } else if choice == .loadDisk { loadDiskVersion() }
    }

    var canBrowseHistory: Bool { canEditDocument && history != nil && !editor.textView.hasMarkedText() }

    func checkpoint(_ kind: EditHistory.Kind = .edit) {
        historyTask?.cancel()
        history?.checkpoint(text, as: kind)
    }

    func finishHistoryPreview(restore version: String?, previewed current: String) throws {
        let compared = comparing; comparing = nil
        guard let version else { return }
        guard let session, compared === session, let history, !isRewriting, !leavePromptOpen,
              current.utf8.elementsEqual(text.utf8), session.conflict == nil,
              diskText()?.utf8.elementsEqual(session.diskText.utf8) == true else {
            throw HistoryError.changed
        }
        try history.prepareRestore(current)
        let edit = MarkdownEdit(range: NSRange(location: 0, length: current.utf16.count), replacement: version, selection: NSRange(location: 0, length: 0))
        guard editor.textView.apply(edit, actionName: "恢复历史版本") else { throw HistoryError.changed }
        history.didRestore(version)
        previewTopLine = 0; preview.scrollToLine(0)
    }

    private enum HistoryError: LocalizedError {
        case changed
        var errorDescription: String? { "文档已变化或存在存储冲突。请检查当前内容后重新打开编辑历史。" }
    }

    private var canEditDocument: Bool { session != nil && editor.textView.isEditable && !isRewriting && !isComparing && !leavePromptOpen && view.window?.attachedSheet == nil }
    private var canShowAIButton: Bool { canEditDocument && canRewrite && view.window != nil }

    private func addPreviewActions(to menu: NSMenu) {
        guard mode != .source, canEditDocument else { return }
        if menu.numberOfItems > 0 { menu.insertItem(.separator(), at: 0) }
        if canRewrite, onPreviewRewrite != nil { let ai = MainMenu.aiRewriteItem(); ai.target = self; ai.action = #selector(rewriteFromPreview(_:)); menu.insertItem(ai, at: 0) }
        let edit = NSMenuItem(title: "编辑", action: #selector(editFromPreview), keyEquivalent: ""); edit.target = self; menu.insertItem(edit, at: 0)
    }

    private func withPreviewContext(current: Bool = false, _ action: @escaping (DocumentViewController, PreviewContext) -> Void) {
        guard mode != .source, canEditDocument, let session else { return }; let source = text
        preview.contextTarget(source: source, current: current) { [weak self] ctx in
            guard let self, self.mode != .source, self.canEditDocument, session === self.session else { return }
            guard let ctx, self.text.utf8.elementsEqual(source.utf8) else { return self.showPreviewIssue("预览内容已变化，请重新选择。") }
            action(self, ctx)
        }
    }
    private func showPreviewIssue(_ msg: String) { if let w = view.window { makeAlert(msg).beginSheetModal(for: w) } }

    @objc private func editFromPreview() { withPreviewContext { d, c in d.setMode(.split); if let r = c.range { d.editor.select(r) } else { d.editor.moveCaret(toLine: c.line) }; d.focusEditor() } }
    @objc private func rewriteFromPreview(_ sender: NSMenuItem) { withPreviewContext { d, c in guard !c.selected || c.range != nil else { return d.showPreviewIssue(Self.unresolvedSelectionMsg) }; d.onPreviewRewrite?(c) } }

    func beginRewrite(previewContext: PreviewContext? = nil) -> RewriteTarget? {
        guard canRewrite else { return nil }
        let sel: NSRange?
        if let ctx = previewContext { guard !ctx.selected || ctx.range != nil else { return nil }; sel = ctx.range }
        else { let r = editor.textView.selectedRange(); sel = mode != .read && r.length > 0 ? r : nil }
        return captureRewrite(selection: sel != nil, selectedRange: sel)
    }

    /// 选区在屏幕上可见的那一块外框。小窗以它为锚点，弹出时绕开它，不压住选中的文字。
    func rewriteSelectionRect(previewContext: PreviewContext?) -> (view: NSView, rect: NSRect)? {
        if let ctx = previewContext {
            let web = preview.webView; guard ctx.selected, mode != .source, let box = previewSelection?.bounds else { return nil }
            let rect = box.intersection(web.unobscuredBounds); return rect.isNull || rect.isEmpty ? nil : (web, rect)
        }
        guard mode != .read else { return nil }
        let tv = editor.textView; guard let rect = selectionRects(in: tv, range: tv.selectedRange())?.bounds.intersection(editorVisibleRect) else { return nil }
        return rect.isNull || rect.isEmpty ? nil : (tv, rect)
    }

    func rewriteAnchor(previewContext: PreviewContext?) -> (view: NSView, rect: NSRect) {
        let web = preview.webView
        if let sel = rewriteSelectionRect(previewContext: previewContext) { return sel }
        if previewContext != nil || mode == .read {
            if previewContext != nil, let pt = web.lastContextPoint, web.unobscuredBounds.contains(pt) { return (web, NSRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2)) }
            return (web, NSRect(x: web.unobscuredBounds.midX - 1, y: web.unobscuredBounds.minY + 40, width: 2, height: 2))
        }
        let vis = editorVisibleRect
        return (editor.textView, NSRect(x: vis.midX - 1, y: vis.minY + 40, width: 2, height: 2))
    }

    func rewriteTarget(selection: Bool) -> RewriteTarget? { guard let rewriting, isCurrent(rewriting) else { return nil }; return captureRewrite(selection: selection, selectedRange: rewriting.selectedRange) }
    var rewriteSelectionText: String { guard let t = rewriting, let r = t.selectedRange else { return "" }; return t.selection ? t.original : (t.original as NSString).substring(with: r) }

    private func captureRewrite(selection: Bool, selectedRange: NSRange?) -> RewriteTarget? {
        guard let session, editor.textView.isEditable else { return nil }; let text = editor.string
        guard let range = selection ? selectedRange : NSRange(location: 0, length: text.utf16.count), range.length > 0, let span = Range(range, in: text) else { return nil }
        let t = RewriteTarget(original: String(text[span]), selection: selection, document: text, session: session, range: range, selectedRange: selectedRange); rewriting = t; return t
    }

    func followRewriteSelection(previewContext: PreviewContext?) -> RewriteTarget? {
        guard let rewriting, !applyingRewrite else { return nil }
        let range: NSRange? = previewContext.map { mode != .source ? $0.range : nil } ?? { let s = editor.textView.selectedRange(); return mode != .read && s.length > 0 ? s : nil }()
        guard let range, NSMaxRange(range) <= text.utf16.count, rewriting.selectedRange != range, !(text as NSString).substring(with: range).allSatisfy(\.isWhitespace) else { return nil }
        return captureRewrite(selection: true, selectedRange: range)
    }
    func endRewrite() { rewriting = nil }

    func isCurrent(_ target: RewriteTarget) -> Bool {
        guard let session, session === target.session, editor.textView.isEditable, rewriting?.id == target.id else { return false }
        let text = editor.string, r = target.range
        return (target.selection || r.length == text.utf16.count)
            && Range(r, in: text).map { text[$0].utf8.elementsEqual(target.original.utf8) } == true
            && diskText().map { $0.utf8.elementsEqual(session.diskText.utf8) } == true
    }

    func applyRewrite(_ result: String, to target: RewriteTarget, truncated: Bool) -> Bool {
        guard !truncated, !result.isEmpty, isCurrent(target) else { return false }
        let edit = MarkdownEdit(range: target.range, replacement: result, selection: NSRange(location: target.range.location, length: target.selection ? result.utf16.count : 0))
        applyingRewrite = true; defer { applyingRewrite = false }
        checkpoint(.edit)
        guard editor.textView.apply(edit, actionName: "AI 改写") else { return false }
        checkpoint(.rewrite)
        if !target.selection { previewTopLine = 0; preview.scrollToLine(0) }; return true
    }

    func reveal(line: Int, range: NSRange) { if mode != .read { editor.select(range); view.window?.makeFirstResponder(editor.textView) }; previewTopLine = Double(line); preview.reveal(line: line) }
    private func editorDidScroll(_ line: Double) { editorDrivingUntil = ProcessInfo.processInfo.systemUptime + 0.2; if mode == .split { previewTopLine = line; preview.scrollToLine(line) } }
    private func previewDidScroll(_ line: Double) { previewTopLine = line; if mode == .split, ProcessInfo.processInfo.systemUptime > editorDrivingUntil { editor.scrollToLine(line) } }
    private func previewDidClick(_ line: Int) { if mode == .split { editor.moveCaret(toLine: line); view.window?.makeFirstResponder(editor.textView) } }
    func focusEditor() { view.window?.makeFirstResponder(editor.textView) }

    func textDidChange(_ notification: Notification) {
        isDirty = true; preview.update(editor.string); if mode == .split, fileURL != nil { preview.highlightLine(editor.caretLine) }
        if history != nil && !autosaveWhileTyping {
            historyTask?.cancel()
            historyTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.isDirty, !self.editor.textView.hasMarkedText() else { return }
                self.checkpoint()
            }
        }
        if autosaveWhileTyping { autosaveWork?.cancel(); let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveIfNeeded() } }; autosaveWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w) }
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        updateEditorAIButton(); if isRewriting, !editor.textView.isTrackingMouse { onRewriteSelectionChange?(nil, [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(NSApp.currentEvent?.type)) }
        if mode == .split, fileURL != nil { preview.highlightLine(editor.caretLine) }
    }
    @objc private func editorScrolled() { updateEditorAIButton() }

    func updateEditorAIButton() {
        let tv = editor.textView, range = tv.selectedRange()
        guard canShowAIButton, mode != .read, range.length > 0, !tv.isTrackingMouse, let sel = selectionRects(in: tv, range: range), editorVisibleRect.intersects(sel.end) else { editorAIButton.isHidden = true; return }
        editorAIButton.frame = SelectionAIButton.frame(for: sel, in: editorVisibleRect, flipped: tv.isFlipped); editorAIButton.isHidden = false
    }

    func selectionEndRect(in textView: NSTextView, range: NSRange) -> NSRect? {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return nil }
        let ns = textView.string as NSString, end = trimmedEnd(ns, range)
        guard end > range.location else { return nil }
        let g = lm.glyphRange(forCharacterRange: ns.rangeOfComposedCharacterSequence(at: end - 1), actualCharacterRange: nil), o = textView.textContainerOrigin
        return lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: o.x, dy: o.y)
    }

    /// 编辑器里没被工具栏挡住的可见区域（textView 坐标）。
    private var editorVisibleRect: NSRect {
        let tv = editor.textView, vis = tv.visibleRect
        let top = tv.convert(NSPoint(x: 0, y: editor.contentView.bounds.minY + editor.contentInsets.top), from: editor.documentView === tv ? nil : editor.contentView).y
        let clipped = editor.documentView === tv ? max(vis.minY, editor.contentView.bounds.minY + editor.contentInsets.top) : max(vis.minY, top)
        return NSRect(x: vis.minX, y: clipped, width: vis.width, height: max(0, vis.maxY - clipped))
    }

    /// 末尾字的位置和整块选区的外框（去掉末尾空白），都是 textView 坐标。
    func selectionRects(in textView: NSTextView, range: NSRange) -> SelectionRects? {
        guard let end = selectionEndRect(in: textView, range: range), let lm = textView.layoutManager, let tc = textView.textContainer else { return nil }
        let o = textView.textContainerOrigin, vis = textView.visibleRect.offsetBy(dx: -o.x, dy: -o.y)
        let sel = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: trimmedEnd(textView.string as NSString, range) - range.location), actualCharacterRange: nil)
        let shownGlyphs = lm.glyphRange(forBoundingRect: vis, in: tc), shown = NSIntersectionRange(sel, shownGlyphs)
        // 只量可见的那段，全选长文档也不用排完整篇；选区延伸到可见区外时，外框顺着延伸到可见区边缘。
        var box = shown.length > 0 ? lm.boundingRect(forGlyphRange: shown, in: tc) : end.offsetBy(dx: -o.x, dy: -o.y)
        if sel.location < shown.location { box = box.union(NSRect(x: box.minX, y: vis.minY, width: box.width, height: 0)) }
        if NSMaxRange(sel) > NSMaxRange(shown) { box = box.union(NSRect(x: box.minX, y: vis.maxY, width: box.width, height: 0)) }
        return SelectionRects(end: end, bounds: box.offsetBy(dx: o.x, dy: o.y))
    }
    private func trimmedEnd(_ ns: NSString, _ range: NSRange) -> Int {
        var end = NSMaxRange(range)
        while end > range.location, let s = UnicodeScalar(ns.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(s) { end -= 1 }
        return end
    }

    private func previewSelectionChanged(_ sel: SelectionRects?, same: Bool = false) {
        let web = preview.webView; previewSelection = sel; let end = sel?.end
        if let end, !same, isRewriting, mode != .source, let session {
            let source = text
            preview.contextTarget(source: source, current: true) { [weak self] ctx in
                guard let self, self.isRewriting, self.mode != .source, session === self.session, self.text.utf8.elementsEqual(source.utf8), let ctx, ctx.range != nil else { return }
                web.setContextPoint(NSPoint(x: end.maxX, y: end.maxY)); self.onRewriteSelectionChange?(ctx, true)
            }
        }
        guard let sel, canShowAIButton, mode != .source else { previewAIButton.isHidden = true; return }
        previewAIButton.frame = SelectionAIButton.frame(for: sel, in: web.unobscuredBounds, flipped: web.isFlipped); previewAIButton.isHidden = false
    }

    func hideAIButtons() { editorAIButton.isHidden = true; previewAIButton.isHidden = true }
    @objc private func aiButtonTapped(_ sender: SelectionAIButton) { hideAIButtons(); onAIButton?(sender === previewAIButton) }
    func rewriteFromPreviewButton() {
        let pt = NSPoint(x: previewAIButton.frame.minX, y: previewAIButton.frame.midY)
        withPreviewContext(current: true) { d, c in guard c.selected, c.range != nil else { return d.showPreviewIssue(Self.unresolvedSelectionMsg) }; d.preview.webView.setContextPoint(pt); d.onPreviewRewrite?(c) }
    }
}

@MainActor
final class ChangeBanner: NSView {
    var onPrimary: (() -> Void)?, onSecondary: (() -> Void)?, onTertiary: (() -> Void)?
    private let label = makeLabel(size: 13, weight: .medium), primary = NSButton(title: "", target: nil, action: nil), secondary = NSButton(title: "", target: nil, action: nil), tertiary = NSButton(title: "", target: nil, action: nil)
    init() {
        super.init(frame: .zero)
        let glass = NSGlassEffectView(); glass.cornerRadius = 18; label.lineBreakMode = .byTruncatingTail; label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (i, b) in [primary, secondary, tertiary].enumerated() { b.bezelStyle = .push; b.controlSize = .small; b.tag = i; b.target = self; b.action = #selector(tapped(_:)) }
        glass.contentView = makeStack([label, tertiary, secondary, primary], spacing: 10, insets: NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 8))
        addSubview(glass); glass.pin(to: self); widthAnchor.constraint(lessThanOrEqualToConstant: 640).isActive = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func show(message: String, primary p: String, secondary s: String?, tertiary t: String? = nil) {
        label.stringValue = message; primary.title = p; secondary.title = s ?? ""; secondary.isHidden = s == nil; tertiary.title = t ?? ""; tertiary.isHidden = t == nil; isHidden = false
    }
    @objc private func tapped(_ b: NSButton) { [onPrimary, onSecondary, onTertiary][b.tag]?() }
}
