import AppKit

/// 一个窗口：左边文件树，右边文档。草稿窗口没有文件树，打开就能写。
@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let workspace: Workspace
    /// 草稿窗口：文档是 App 数据目录里的草稿，还没存到用户选的位置。
    let isDraft: Bool
    private let splitController = NSSplitViewController()
    private let sidebar = SidebarViewController()
    let docView = DocumentViewController()
    private var modeGroup: NSToolbarItemGroup?
    private let recentItems: RecentItems?
    private var scanned = false
    private lazy var quickOpenPanel = QuickOpenPanel()
    private(set) lazy var searchPanel = FolderSearchPanel()

    var onClose: (() -> Void)?
    /// 窗口里打开的文件变了，App 记下来，下次启动恢复。
    var onStateChange: (() -> Void)?
    /// 草稿存到了新位置，交给 App 用普通窗口打开它。
    var onDraftSaved: ((URL) -> Void)?
    /// 侧栏点了「新建」，参数是从哪个窗口新建的。
    var onNewDraft: ((WorkspaceWindowController) -> Void)?

    enum DraftChoice { case save, delete, cancel }

    /// 关闭有内容的草稿时问用户。默认弹系统提示；测试里换成直接回答。
    lazy var promptForDraft: (@escaping (DraftChoice) -> Void) -> Void = { [weak self] answer in
        self?.showDraftAlert(answer)
    }

    /// 选草稿存到哪儿。默认弹存储面板；测试里换成直接给位置。
    lazy var chooseSaveLocation: (String, @escaping (URL?) -> Void) -> Void = { [weak self] name, done in
        self?.showSavePanel(suggestedName: name, done)
    }

    private let drafts: DraftStore
    /// 草稿存储时默认放到哪个文件夹：从哪个文件夹窗口新建的，就默认存回那里。
    var saveDirectory: URL?

    static let frameAutosaveName = "SilkWindow"

    /// 放在屏幕可用区域（去掉菜单栏和程序坞）的正中。NSWindow.center() 会偏上一些，不是正中。
    /// 屏幕放不下默认大小时缩到可用区域的九成。
    static func centerOnScreen(_ window: NSWindow) {
        guard let area = (window.screen ?? NSScreen.main)?.visibleFrame else { window.center(); return }
        var frame = window.frame
        frame.size.width = min(frame.width, area.width * 0.9)
        frame.size.height = min(frame.height, area.height * 0.9)
        frame.origin.x = (area.midX - frame.width / 2).rounded()
        frame.origin.y = (area.midY - frame.height / 2).rounded()
        window.setFrame(frame, display: false)
    }

    private static let modeItem = NSToolbarItem.Identifier("mode")
    private static let recentItem = NSToolbarItem.Identifier("recent")
    private static let quickOpenItem = NSToolbarItem.Identifier("quickOpen")
    private static let newDraftItem = NSToolbarItem.Identifier("newDraft")

    init(
        root: URL, initialFile: URL?, draft: Bool = false, drafts: DraftStore = .standard,
        recentItems: RecentItems? = nil
    ) {
        workspace = Workspace(root: root)
        self.recentItems = recentItems
        self.isDraft = draft
        self.drafts = drafts

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.minSize = NSSize(width: 560, height: 360)
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        window.tabbingMode = .preferred
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: docView)
        contentItem.minimumThickness = 360
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(contentItem)
        let hasSavedSidebar = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames SilkSidebar") != nil
        // 侧栏宽度和收起/展开所有窗口（含草稿）共用一份记忆（系统按 autosaveName 自动存取）：
        // 第一次打开时展开，之后照上次的样子。
        splitController.splitView.autosaveName = "SilkSidebar"
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1180, height: 780))
        if !hasSavedSidebar {
            splitController.splitView.setPosition(250, ofDividerAt: 0)
        }

        let toolbar = NSToolbar(identifier: "SilkToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.modeItem]
        window.toolbar = toolbar
        window.delegate = self

        // 第一次打开放在屏幕正中；之后用上次的位置和大小（关窗、移动、缩放时系统自动记下）。
        if !window.setFrameUsingName(Self.frameAutosaveName) { Self.centerOnScreen(window) }
        window.setFrameAutosaveName(Self.frameAutosaveName)

        sidebar.onSelect = { [weak self] url in self?.openFile(url) }
        docView.onDirtyChange = { [weak self] dirty in self?.window?.isDocumentEdited = dirty }
        docView.onModeChange = { [weak self] mode in self?.updateModeControl(mode) }
        docView.onOpenLink = { [weak self] url, wiki in self?.openLink(url, wiki: wiki) }
        docView.onPreviewRewrite = { [weak self] context in
            self?.presentRewrite(previewContext: context)
        }
        docView.onCompare = { [weak self] in self?.compareWithDisk(nil) }
        docView.onRewriteSelectionChange = { [weak self] context, focus in
            self?.rewriteSelectionChanged(previewContext: context, focus: focus)
        }
        docView.onAIButton = { [weak self] fromPreview in
            if fromPreview { self?.docView.rewriteFromPreviewButton() } else { self?.presentRewrite() }
        }

        workspace.onTreeChange = { [weak self] in self?.treeDidChange() }
        workspace.onFilesChange = { [weak self] paths in
            self?.docView.filesDidChange(paths)
            self?.sidebar.filesDidChange(paths)
        }
        sidebar.onNew = { [weak self] in
            guard let self else { return }
            self.onNewDraft?(self)
        }
        workspace.start()

        updateTitle()
        // 恢复上次的窗口、载入草稿时保留用户上次打开的顺序。
        if let initialFile { openFile(initialFile, recordRecent: false) }
        if draft {
            docView.autosaveWhileTyping = true
            // 草稿是用来写的：阅读模式下临时换成对照（不改掉用户平时的默认模式）。
            if docView.mode == .read { docView.setMode(.split, remember: false) }
        }
        DebugHooks.log("窗口已创建")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - 文件

    /// then：真的打开了之后再做的事（比如跳到搜索结果那一行）。
    func openFile(_ url: URL, fragment: String? = nil, recordRecent: Bool = true, then: (() -> Void)? = nil) {
        docView.open(url, fragment: fragment) { [weak self] opened in
            guard let self else { return }
            // 没切过去（当前文档的修改存不下来、用户取消了）：侧栏选中项退回当前文件。
            guard opened else {
                if let current = self.docView.fileURL { self.sidebar.select(current) }
                return
            }
            self.sidebar.select(url)
            self.updateTitle()
            if recordRecent && !self.isDraft {
                self.recentItems?.note(url, isDirectory: false, workspaceRoot: self.workspace.root)
            }
            self.quickOpenPanel.noteOpened(url)
            self.onStateChange?()
            then?()
        }
    }

    /// 关窗口、退出前：当前文档的修改存得下来就直接放行，存不下来问用户。
    func confirmClosing(_ proceed: @escaping (Bool) -> Void) {
        // 差异对照还开着：用户正在决定留哪一边，不能替他存。先把窗口拿到前面，让他看完再说。
        if docView.isComparing && docView.isDirty {
            NSSound.beep()
            window?.makeKeyAndOrderFront(nil)
            return proceed(false)
        }
        docView.confirmLeaving(proceed)
    }

    func saveIfNeeded() {
        docView.saveIfNeeded()
    }

    private func treeDidChange() {
        let firstScan = !scanned
        scanned = true
        sidebar.setTree(workspace.tree, scanned: true)
        if firstScan, docView.fileURL == nil {
            if let file = workspace.defaultFile {
                openFile(file, recordRecent: false)
            } else {
                docView.showPlaceholder("这个文件夹里还没有 Markdown 文件。")
            }
        }
        if let file = docView.fileURL { sidebar.select(file) }
    }

    private func updateTitle() {
        guard let window else { return }
        if isDraft {
            window.title = "未命名"
            window.subtitle = "草稿"
            window.representedURL = nil
        } else if let file = docView.fileURL {
            window.title = file.lastPathComponent
            let folder = workspace.relativePath(of: file.deletingLastPathComponent())
            let rootName = workspace.root.lastPathComponent
            window.subtitle = workspace.contains(file.deletingLastPathComponent()) ? "\(rootName)/\(folder)" : rootName
            window.representedURL = file
        } else {
            window.title = workspace.root.lastPathComponent
            window.subtitle = ""
            window.representedURL = workspace.root
        }
    }

    private func openLink(_ url: URL, wiki: String?) {
        if let wiki {
            // [[#标题]]：当前文件里的标题。
            if wiki.isEmpty, let fragment = url.fragment(percentEncoded: false) {
                docView.scrollToFragment(fragment)
            } else if let target = workspace.resolveWikiLink(wiki, from: docView.fileURL) {
                follow(target, fragment: url.fragment(percentEncoded: false))
            } else {
                NSSound.beep()
            }
            return
        }
        let file = url.scheme == "silk-file" ? URL(fileURLWithPath: url.path).standardizedFileURL : url
        follow(file, fragment: url.fragment(percentEncoded: false))
    }

    private func follow(_ target: URL, fragment: String?) {
        var directory: ObjCBool = false
        if target.isFileURL && !FileManager.default.fileExists(atPath: target.path, isDirectory: &directory) {
            NSSound.beep()
            return
        }
        let workspaceApp = NSWorkspace.shared
        switch ConfigStore.shared.config.link.destination(for: target, directory: directory.boolValue) {
        case .finder:
            workspaceApp.activateFileViewerSelecting([target])
        case .silk:
            if workspace.contains(target) {
                openFile(target, fragment: fragment)
            } else {
                (NSApp.delegate as? AppDelegate)?.open(target, fragment: fragment)
            }
        case .browser(let app):
            workspaceApp.open([target], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .system:
            workspaceApp.open(target)
        }
    }

    // MARK: - 菜单动作

    @objc func saveDocument(_ sender: Any?) {
        if isDraft { saveDraftAs() } else { docView.saveIfNeeded() }
    }

    // MARK: - 草稿

    /// 草稿里有没有写东西。
    var draftIsEmpty: Bool {
        docView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 把草稿存到用户选的位置，之后它就是普通文件，草稿删掉。completion 收到是否存成了。
    func saveDraftAs(completion: ((Bool) -> Void)? = nil) {
        guard isDraft else { return completion?(false) ?? () }
        docView.saveIfNeeded()
        let text = docView.text
        chooseSaveLocation(DraftStore.suggestedName(for: text)) { [weak self] url in
            guard let self, let url else { return completion?(false) ?? () }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                self.window.map { NSAlert(error: error).beginSheetModal(for: $0) }
                return completion?(false) ?? ()
            }
            if let draft = self.docView.fileURL { self.drafts.delete(draft) }
            self.closeWithoutAsking = true
            self.window?.close()
            self.onDraftSaved?(url)
            completion?(true)
        }
    }

    /// 草稿已经存走或删掉了，关窗口时不用再问。
    private var closeWithoutAsking = false

    private func showSavePanel(suggestedName: String, _ done: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.directoryURL = saveDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let window else { return done(nil) }
        panel.beginSheetModal(for: window) { response in done(response == .OK ? panel.url : nil) }
    }

    private func showDraftAlert(_ answer: @escaping (DraftChoice) -> Void) {
        guard let window else { return answer(.cancel) }
        let alert = NSAlert()
        alert.messageText = "要存储这份草稿吗？"
        alert.informativeText = "不存储的话，草稿会被删除。"
        alert.addButton(withTitle: "存储…")
        alert.addButton(withTitle: "删除草稿")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn: answer(.save)
            case .alertSecondButtonReturn: answer(.delete)
            default: answer(.cancel)
            }
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([docView.fileURL ?? workspace.root])
    }

    @objc func printDocument(_ sender: Any?) {
        docView.printDocument { [weak self] result in
            if case .failure(let error) = result { self?.showError(error) }
        }
    }

    // MARK: - 导出

    private var canPreviewExport: Bool {
        docView.fileURL != nil && docView.text.contains { !$0.isWhitespace }
    }

    @objc func exportImage(_ sender: Any?) {
        presentExportSheet { ImageExportSheet(html: $0, name: $1, directory: $2) }
    }

    @objc func exportPDF(_ sender: Any?) {
        presentExportSheet { PDFExportSheet(html: $0, name: $1, directory: $2) }
    }

    private func presentExportSheet(_ makeSheet: @escaping (String, String, URL?) -> NSViewController) {
        guard canPreviewExport, let window, window.attachedSheet == nil else { return }
        let file = docView.fileURL
        let name = exportName
        let directory = exportDirectory
        docView.exportHTML { [weak self] result in
            guard let self, self.docView.fileURL == file, window.attachedSheet == nil else { return }
            do {
                let sheet = makeSheet(try result.get(), name, directory)
                sheet.preferredContentSize = Self.exportSheetSize(
                    in: window.contentLayoutRect.size, minimum: sheet.view.frame.size)
                window.contentViewController?.presentAsSheet(sheet)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 导出预览框随窗口放大，四周留出边距；窗口较小时不低于弹窗自身的默认尺寸。
    static func exportSheetSize(in content: NSSize, minimum: NSSize) -> NSSize {
        let width = min(max(content.width * 0.72, minimum.width), 900)
        let height = min(max(content.height - 60, minimum.height), 1000)
        return NSSize(width: width, height: height)
    }

    @objc func exportHTML(_ sender: Any?) {
        chooseExportLocation("html") { [weak self] url in
            self?.docView.exportHTML(destination: url) { result in
                do {
                    try Data(result.get().utf8).write(to: url, options: .atomic)
                } catch {
                    self?.showError(error)
                }
            }
        }
    }

    /// 选导出到哪儿。默认弹存储面板；测试里换成直接给位置。
    lazy var chooseExportLocation: (String, @escaping (URL) -> Void) -> Void = { [weak self] ext, done in
        self?.showExportPanel(extension: ext, done)
    }

    private var exportName: String {
        let base = isDraft ? DraftStore.suggestedName(for: docView.text) : (docView.fileURL?.lastPathComponent ?? "未命名")
        return (base as NSString).deletingPathExtension
    }

    private var exportDirectory: URL? {
        isDraft
            ? (saveDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
            : docView.fileURL?.deletingLastPathComponent()
    }

    private func showExportPanel(extension ext: String, _ done: @escaping (URL) -> Void) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exportName + "." + ext
        panel.allowedContentTypes = [.init(filenameExtension: ext)!]
        panel.canCreateDirectories = true
        panel.directoryURL = exportDirectory
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            done(url)
        }
    }

    private func showError(_ error: any Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    // MARK: - AI 改写

    @objc func aiRewrite(_ sender: Any?) {
        presentRewrite()
    }

    private(set) weak var rewritePopover: NSPopover?

    func presentRewrite(instruction: String = "", previewContext: PreviewContext? = nil) {
        guard let window, window.attachedSheet == nil, rewritePopover == nil,
              let target = docView.beginRewrite(previewContext: previewContext) else { return }
        docView.hideAIButtons()
        let content = AIRewritePopover(document: docView, target: target, instruction: instruction)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = content
        popover.delegate = content
        content.presentingPopover = popover
        rewritePopover = popover
        content.onClose = { [weak self, weak popover] in
            if self?.rewritePopover === popover { self?.rewritePopover = nil }
        }
        // 箭头总是指着锚点的中心，所以锚点就是选区最后一个字，箭头正对选中的内容。
        let anchor = docView.rewriteAnchor(previewContext: previewContext)
        popover.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
        // 彩色从选中文字所在的方向斜扫过来：小窗在选区下方偏右时，就是从左上角扫向右下角。
        // 方向取选区中心相对小窗中心的位置，再往斜向靠一靠，正上方时也有一点斜度。
        if let frame = content.view.window?.frame, let anchorWindow = anchor.view.window {
            let selection = docView.rewriteSelectionRect(previewContext: previewContext) ?? anchor
            let center = NSPoint(x: selection.rect.midX, y: selection.rect.midY)
            let point = anchorWindow.convertPoint(toScreen: selection.view.convert(center, to: nil))
            let dx = point.x - frame.midX, dy = point.y - frame.midY
            let angle = atan2(dy, dx)
            // 夹在离纵轴至少 25° 的范围里，保证是斜着扫。
            let tilt = CGFloat.pi * 25 / 180
            let fromVertical = abs(abs(angle) - .pi / 2)
            content.glowStartAngle = fromVertical >= tilt ? angle
                : (dy >= 0 ? .pi / 2 : -.pi / 2) + (dx >= 0 ? -1 : 1) * (dy >= 0 ? 1 : -1) * tilt
        }
    }

    /// 小窗开着时重新选了文字：小窗换成新选区，挪到新选区旁边。鼠标选完把焦点还给要求输入框，回车就能生成。
    private func rewriteSelectionChanged(previewContext: PreviewContext?, focus: Bool) {
        guard let popover = rewritePopover, popover.isShown,
              let content = popover.contentViewController as? AIRewritePopover,
              content.followSelection(previewContext: previewContext) else { return }
        let anchor = docView.rewriteAnchor(previewContext: previewContext)
        popover.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
        if focus, let popupWindow = content.view.window {
            popupWindow.makeKey()
            popupWindow.makeFirstResponder(content.instruction)
        }
    }

    // MARK: - 与磁盘版本比较

    @objc func compareWithDisk(_ sender: Any?) {
        guard !isDraft, let url = docView.fileURL, let window, window.attachedSheet == nil else { return }
        // 先记下比的是哪一份再弹表单：表单出现时窗口失去焦点，会走 windowDidResignKey 的自动保存；
        // 表单开着时也可能从 Finder 打开别的文件。选择只作用在这一份上。
        docView.beginComparing()
        let sheet = DiffSheet(fileName: url.lastPathComponent, disk: docView.diskText(), mine: docView.text,
                              base: url.deletingLastPathComponent()) { [weak self] choice in
            self?.docView.finishComparing(choice)
        }
        window.contentViewController?.presentAsSheet(sheet)
    }

    // MARK: - 在文件夹中搜索

    @objc func findInFolder(_ sender: Any?) {
        guard !isDraft, let window else { return }
        // 编辑器里选了一小段（一行以内）就直接搜它。
        let selected = docView.selectedText
        let query = selected.count <= 200 && !selected.contains("\n") ? selected : nil
        searchPanel.show(over: window, workspace: workspace, query: query) { [weak self] match, query in
            self?.openSearchResult(match, query: query)
        }
    }

    func openSearchResult(_ match: FolderSearch.Match, query: String) {
        // 搜的词放进查找粘贴板，回到源码里按 ⌘G 就能接着找下一个。
        let find = NSPasteboard(name: .find)
        find.clearContents()
        find.setString(query, forType: .string)
        openFile(match.url) { [weak self] in
            self?.docView.reveal(line: match.line, range: match.range)
        }
    }

    @objc func showReadMode(_ sender: Any?) { docView.setMode(.read) }
    @objc func showSplitMode(_ sender: Any?) { docView.setMode(.split) }
    @objc func showSourceMode(_ sender: Any?) { docView.setMode(.source) }

    @objc func zoomIn(_ sender: Any?) { docView.changeZoom(by: 1) }
    @objc func zoomOut(_ sender: Any?) { docView.changeZoom(by: -1) }
    @objc func zoomReset(_ sender: Any?) { docView.changeZoom(by: 0) }
    @objc func editorFontBigger(_ sender: Any?) { docView.changeEditorFontSize(by: 1) }
    @objc func editorFontSmaller(_ sender: Any?) { docView.changeEditorFontSize(by: -1) }
    @objc func editorFontReset(_ sender: Any?) { docView.changeEditorFontSize(by: 0) }

    @objc func quickOpen(_ sender: Any?) {
        guard let window else { return }
        quickOpenPanel.show(over: window, files: workspace.files, workspace: workspace) { [weak self] url in
            self?.openFile(url)
        }
    }

    @objc private func modeChanged(_ sender: NSToolbarItemGroup) {
        let modes: [ViewMode] = [.read, .split, .source]
        docView.setMode(modes[max(0, sender.selectedIndex)])
    }

    private func updateModeControl(_ mode: ViewMode) {
        modeGroup?.selectedIndex = [ViewMode.read, .split, .source].firstIndex(of: mode) ?? 0
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(showReadMode(_:)): menuItem.state = docView.mode == .read ? .on : .off
        case #selector(showSplitMode(_:)): menuItem.state = docView.mode == .split ? .on : .off
        case #selector(showSourceMode(_:)): menuItem.state = docView.mode == .source ? .on : .off
        case #selector(saveDocument(_:)):
            menuItem.title = isDraft ? "存储…" : "存储"
            return isDraft || docView.isDirty
        case #selector(revealInFinder(_:)): return !isDraft
        case #selector(printDocument(_:)), #selector(exportHTML(_:)): return docView.fileURL != nil
        case #selector(exportImage(_:)), #selector(exportPDF(_:)): return canPreviewExport
        case #selector(aiRewrite(_:)):
            return window?.attachedSheet == nil && rewritePopover == nil && docView.canRewrite
        case #selector(compareWithDisk(_:)): return !isDraft && docView.fileURL != nil
        case #selector(findInFolder(_:)): return !isDraft
        case #selector(editorFontBigger(_:)):
            return docView.editorFontSize < DocumentViewController.editorFontSizeRange.upperBound
        case #selector(editorFontSmaller(_:)):
            return docView.editorFontSize > DocumentViewController.editorFontSizeRange.lowerBound
        default: break
        }
        return true
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isDraft && !closeWithoutAsking {
            // 空草稿直接关（关掉时删）；写了东西的问一下存不存。
            if draftIsEmpty { return true }
            docView.saveIfNeeded()
            promptForDraft { [weak self] choice in
                guard let self else { return }
                switch choice {
                case .save:
                    self.saveDraftAs()
                case .delete:
                    if let draft = self.docView.fileURL { self.drafts.delete(draft) }
                    self.closeWithoutAsking = true
                    self.window?.close()
                case .cancel:
                    break
                }
            }
            return false
        }
        guard docView.isDirty else { return true }
        var decided: Bool?
        docView.confirmLeaving { [weak self] ok in
            if decided == nil {
                decided = ok  // 当场就存下来了
            } else if ok {
                self?.window?.close()  // 问过用户之后才关
            }
        }
        if let decided { return decided }
        decided = false
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if isDraft, draftIsEmpty, let draft = docView.fileURL {
            drafts.delete(draft)
        } else if !closeWithoutAsking {
            docView.saveIfNeeded()
        }
        workspace.stop()
        onClose?()
    }

    func windowDidResignKey(_ notification: Notification) {
        docView.saveIfNeeded()
    }

    // MARK: - 工具栏

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.modeItem, .flexibleSpace,
         Self.recentItem, Self.quickOpenItem, Self.newDraftItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch id {
        case Self.modeItem:
            let images = ["book", "rectangle.split.2x1", "chevron.left.forwardslash.chevron.right"].map {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)!
            }
            let group = NSToolbarItemGroup(
                itemIdentifier: id, images: images, selectionMode: .selectOne,
                labels: ["阅读", "对照", "源码"], target: self, action: #selector(modeChanged(_:))
            )
            group.label = "模式"
            group.subitems[0].toolTip = "阅读（⌃⌘1）"
            group.subitems[1].toolTip = "对照（⌃⌘2）"
            group.subitems[2].toolTip = "源码（⌃⌘3）"
            modeGroup = group
            updateModeControl(docView.mode)
            return group
        case Self.recentItem:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            // 同标识的工具栏会同步项目，单个窗口返回 nil 会让其他窗口也少一个按钮。
            if let recentItems { item.menu = recentItems.makeMenu() } else { item.isEnabled = false }
            item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "最近打开")
            item.label = "最近打开"
            item.toolTip = "最近打开的文件夹和文件"
            return item
        case Self.quickOpenItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "快速打开")
            item.label = "快速打开"
            item.toolTip = "快速打开（⇧⌘O）"
            item.target = self
            item.action = #selector(quickOpen(_:))
            return item
        case Self.newDraftItem:
            // 和「备忘录」「邮件」的新建按钮同一个图标，一眼能看出是新建。
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "新建草稿")
            item.label = "新建"
            item.toolTip = "新建草稿（⌘N）"
            item.target = NSApp.delegate
            item.action = #selector(AppDelegate.newDraft(_:))
            return item
        default:
            return nil
        }
    }
}

extension LinkConfig {
    enum Destination: Equatable { case silk, system, finder, browser(URL) }

    func destination(for url: URL, directory: Bool = false) -> Destination {
        if url.isFileURL || url.scheme == "silk-file" {
            if directory { return .finder }
            if MarkdownFiles.isMarkdown(url) { return markdown == "silk" ? .silk : .system }
            return file == "finder" ? .finder : .system
        }
        if let browser, ["http", "https"].contains(url.scheme?.lowercased()) { return .browser(browser) }
        return .system
    }
}
