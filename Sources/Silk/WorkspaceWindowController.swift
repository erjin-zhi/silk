import AppKit

@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let workspace: Workspace, isDraft: Bool, docView = DocumentViewController()
    private let splitController = NSSplitViewController(), sidebar = SidebarViewController(), recentItems: RecentItems?, drafts: DraftStore
    private var modeGroup: NSToolbarItemGroup?, scanned = false, closeWithoutAsking = false
    private lazy var quickOpenPanel = QuickOpenPanel()
    private(set) lazy var searchPanel = FolderSearchPanel()
    private(set) weak var rewritePopover: NSPopover?
    var saveDirectory: URL?, onClose: (() -> Void)?, onStateChange: (() -> Void)?, onDraftSaved: ((URL) -> Void)?, onNewDraft: ((WorkspaceWindowController) -> Void)?

    enum DraftChoice { case save, delete, cancel }
    lazy var promptForDraft: (@escaping (DraftChoice) -> Void) -> Void = { [weak self] in self?.showDraftAlert($0) }
    lazy var chooseSaveLocation: (String, @escaping (URL?) -> Void) -> Void = { [weak self] n, d in self?.showSavePanel(suggestedName: n, d) }
    lazy var chooseExportLocation: (String, @escaping (URL) -> Void) -> Void = { [weak self] e, d in self?.showExportPanel(extension: e, d) }

    static let frameAutosaveName = "SilkWindow"
    private static let modeItem = NSToolbarItem.Identifier("mode"), recentItem = NSToolbarItem.Identifier("recent"), quickOpenItem = NSToolbarItem.Identifier("quickOpen"), newDraftItem = NSToolbarItem.Identifier("newDraft")

    static func centerOnScreen(_ window: NSWindow) {
        guard let area = (window.screen ?? NSScreen.main)?.visibleFrame else { window.center(); return }
        var f = window.frame; f.size = NSSize(width: min(f.width, area.width * 0.9), height: min(f.height, area.height * 0.9))
        f.origin = NSPoint(x: (area.midX - f.width / 2).rounded(), y: (area.midY - f.height / 2).rounded()); window.setFrame(f, display: false)
    }

    init(root: URL, initialFile: URL?, draft: Bool = false, drafts: DraftStore = .standard, recentItems: RecentItems? = nil) {
        workspace = Workspace(root: root); self.recentItems = recentItems; self.isDraft = draft; self.drafts = drafts
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 560, height: 360); window.toolbarStyle = .unified; window.titleVisibility = .visible; window.tabbingMode = .preferred; window.isReleasedWhenClosed = false
        super.init(window: window)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar); sidebarItem.minimumThickness = 180; sidebarItem.maximumThickness = 420; sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: docView); contentItem.minimumThickness = 360
        splitController.addSplitViewItem(sidebarItem); splitController.addSplitViewItem(contentItem)
        let hasSaved = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames SilkSidebar") != nil
        splitController.splitView.autosaveName = "SilkSidebar"; window.contentViewController = splitController; window.setContentSize(NSSize(width: 1180, height: 780))
        if !hasSaved { splitController.splitView.setPosition(250, ofDividerAt: 0) }

        let toolbar = NSToolbar(identifier: "SilkToolbar"); toolbar.delegate = self; toolbar.displayMode = .iconOnly; toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.modeItem]; window.toolbar = toolbar; window.delegate = self
        if !window.setFrameUsingName(Self.frameAutosaveName) { Self.centerOnScreen(window) }; window.setFrameAutosaveName(Self.frameAutosaveName)

        sidebar.onSelect = { [weak self] in self?.openFile($0) }; sidebar.onNew = { [weak self] in if let self { self.onNewDraft?(self) } }
        docView.onDirtyChange = { [weak self] in self?.window?.isDocumentEdited = $0 }; docView.onModeChange = { [weak self] in self?.updateModeControl($0) }
        docView.onOpenLink = { [weak self] u, w in self?.openLink(u, wiki: w) }; docView.onPreviewRewrite = { [weak self] in self?.presentRewrite(previewContext: $0) }
        docView.onCompare = { [weak self] in self?.compareWithDisk(nil) }; docView.onRewriteSelectionChange = { [weak self] c, f in self?.rewriteSelectionChanged(previewContext: c, focus: f) }
        docView.onAIButton = { [weak self] in $0 ? self?.docView.rewriteFromPreviewButton() : self?.presentRewrite() }
        workspace.onTreeChange = { [weak self] in self?.treeDidChange() }; workspace.onFilesChange = { [weak self] p in self?.docView.filesDidChange(p); self?.sidebar.filesDidChange(p) }
        workspace.start(); updateTitle()
        if let initialFile { openFile(initialFile, recordRecent: false) }
        if draft { docView.autosaveWhileTyping = true; if docView.mode == .read { docView.setMode(.split, remember: false) } }
        DebugHooks.log("窗口已创建")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func openFile(_ url: URL, fragment: String? = nil, recordRecent: Bool = true, then: (() -> Void)? = nil) {
        docView.open(url, fragment: fragment) { [weak self] opened in
            guard let self else { return }
            guard opened else { if let cur = self.docView.fileURL { self.sidebar.select(cur) }; return }
            self.sidebar.select(url); self.updateTitle()
            if recordRecent && !self.isDraft { self.recentItems?.note(url, isDirectory: false, workspaceRoot: self.workspace.root) }
            self.quickOpenPanel.noteOpened(url); self.onStateChange?(); then?()
        }
    }
    func confirmClosing(_ proceed: @escaping (Bool) -> Void) { if docView.isComparing && docView.isDirty { NSSound.beep(); window?.makeKeyAndOrderFront(nil); return proceed(false) }; docView.confirmLeaving(proceed) }
    func saveIfNeeded() { docView.saveIfNeeded() }

    private func treeDidChange() {
        let first = !scanned; scanned = true; sidebar.setTree(workspace.tree, scanned: true)
        if first, docView.fileURL == nil { if let f = workspace.defaultFile { openFile(f, recordRecent: false) } else { docView.showPlaceholder("这个文件夹里还没有 Markdown 文件。") } }
        if let f = docView.fileURL { sidebar.select(f) }
    }

    private func updateTitle() {
        guard let window else { return }
        if isDraft { window.title = "未命名"; window.subtitle = "草稿"; window.representedURL = nil }
        else if let f = docView.fileURL {
            window.title = f.lastPathComponent; let dir = f.deletingLastPathComponent(), rootName = workspace.root.lastPathComponent
            window.subtitle = workspace.contains(dir) ? "\(rootName)/\(workspace.relativePath(of: dir))" : rootName; window.representedURL = f
        } else { window.title = workspace.root.lastPathComponent; window.subtitle = ""; window.representedURL = workspace.root }
    }

    private func openLink(_ url: URL, wiki: String?) {
        let frag = url.fragment(percentEncoded: false)
        if let wiki {
            if wiki.isEmpty, let frag { docView.scrollToFragment(frag) }
            else if let target = workspace.resolveWikiLink(wiki, from: docView.fileURL) { follow(target, fragment: frag) } else { NSSound.beep() }
            return
        }
        follow(url.scheme == "silk-file" ? URL(fileURLWithPath: url.path).standardizedFileURL : url, fragment: frag)
    }

    private func follow(_ target: URL, fragment: String?) {
        var isDir: ObjCBool = false; if target.isFileURL && !FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) { return NSSound.beep() }
        let ws = NSWorkspace.shared
        switch ConfigStore.shared.config.link.destination(for: target, directory: isDir.boolValue) {
        case .finder: ws.activateFileViewerSelecting([target])
        case .silk: if workspace.contains(target) { openFile(target, fragment: fragment) } else { (NSApp.delegate as? AppDelegate)?.open(target, fragment: fragment) }
        case .browser(let app): ws.open([target], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .system: ws.open(target)
        }
    }

    @objc func saveDocument(_ sender: Any?) { if isDraft { saveDraftAs() } else { docView.saveIfNeeded() } }
    var draftIsEmpty: Bool { docView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func saveDraftAs(completion: ((Bool) -> Void)? = nil) {
        guard isDraft else { return completion?(false) ?? () }; docView.saveIfNeeded(); let text = docView.text
        chooseSaveLocation(DraftStore.suggestedName(for: text)) { [weak self] url in
            guard let self, let url else { return completion?(false) ?? () }
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { self.showError(error); return completion?(false) ?? () }
            if let d = self.docView.fileURL { self.drafts.delete(d) }; self.closeWithoutAsking = true; self.window?.close(); self.onDraftSaved?(url); completion?(true)
        }
    }

    private func showSavePanel(suggestedName: String, _ done: @escaping (URL?) -> Void) {
        guard let window else { return done(nil) }
        let p = makeSavePanel(name: suggestedName, types: [.init(filenameExtension: "md")!], directory: saveDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        p.beginSheetModal(for: window) { done($0 == .OK ? p.url : nil) }
    }
    private func showDraftAlert(_ answer: @escaping (DraftChoice) -> Void) {
        guard let window else { return answer(.cancel) }
        makeAlert("要存储这份草稿吗？", info: "不存储的话，草稿会被删除。", buttons: ["存储…", "删除草稿", "取消"]).beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn ? .save : $0 == .alertSecondButtonReturn ? .delete : .cancel) }
    }

    @objc func revealInFinder(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([docView.fileURL ?? workspace.root]) }
    @objc func printDocument(_ sender: Any?) { docView.printDocument { [weak self] in if case .failure(let e) = $0 { self?.showError(e) } } }
    private var canPreviewExport: Bool { docView.fileURL != nil && docView.text.contains { !$0.isWhitespace } }
    @objc func exportImage(_ sender: Any?) { presentExportSheet { ImageExportSheet(html: $0, name: $1, directory: $2) } }
    @objc func exportPDF(_ sender: Any?) { presentExportSheet { PDFExportSheet(html: $0, name: $1, directory: $2) } }

    @objc func exportWord(_ sender: Any?) {
        guard canPreviewExport, let window, window.attachedSheet == nil else { return }
        let dir = exportDirectory
        chooseExportLocation("docx") { [weak self] url in
            guard let self else { return }
            self.docView.exportWord { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let payload):
                    Task { @MainActor in
                        do {
                            let data = try await WordExport.data(for: payload, base: dir)
                            try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value
                        } catch is CancellationError {
                        } catch {
                            self.showError(error)
                        }
                    }
                case .failure(let error):
                    self.showError(error)
                }
            }
        }
    }

    private func presentExportSheet(_ makeSheet: @escaping (String, String, URL?) -> NSViewController) {
        guard canPreviewExport, let window, window.attachedSheet == nil else { return }
        let file = docView.fileURL, name = exportName, dir = exportDirectory
        docView.exportHTML { [weak self] result in
            guard let self, self.docView.fileURL == file, window.attachedSheet == nil else { return }
            do {
                let sheet = makeSheet(try result.get(), name, dir)
                sheet.preferredContentSize = Self.exportSheetSize(in: window.contentLayoutRect.size, minimum: sheet.view.frame.size)
                window.contentViewController?.presentAsSheet(sheet)
            } catch { self.showError(error) }
        }
    }
    static func exportSheetSize(in c: NSSize, minimum m: NSSize) -> NSSize { NSSize(width: min(max(c.width * 0.72, m.width), 900), height: min(max(c.height - 60, m.height), 1000)) }

    @objc func exportHTML(_ sender: Any?) {
        chooseExportLocation("html") { [weak self] url in
            self?.docView.exportHTML(destination: url) { r in do { try Data(r.get().utf8).write(to: url, options: .atomic) } catch { self?.showError(error) } }
        }
    }
    private var exportName: String { ((isDraft ? DraftStore.suggestedName(for: docView.text) : (docView.fileURL?.lastPathComponent ?? "未命名")) as NSString).deletingPathExtension }
    private var exportDirectory: URL? { isDraft ? (saveDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first) : docView.fileURL?.deletingLastPathComponent() }
    private func showExportPanel(extension ext: String, _ done: @escaping (URL) -> Void) {
        guard let window else { return }
        let p = makeSavePanel(name: "\(exportName).\(ext)", types: [.init(filenameExtension: ext)!], directory: exportDirectory)
        p.beginSheetModal(for: window) { if $0 == .OK, let u = p.url { done(u) } }
    }
    private func showError(_ error: any Error) { if let window { NSAlert(error: error).beginSheetModal(for: window) } }

    @objc func aiRewrite(_ sender: Any?) { presentRewrite() }

    func presentRewrite(instruction: String = "", previewContext: PreviewContext? = nil) {
        guard let window, window.attachedSheet == nil, rewritePopover == nil, let target = docView.beginRewrite(previewContext: previewContext) else { return }
        docView.hideAIButtons()
        let content = AIRewritePopover(document: docView, target: target, instruction: instruction), pop = NSPopover()
        pop.behavior = .transient; pop.animates = false; pop.contentViewController = content; pop.delegate = content; content.presentingPopover = pop; rewritePopover = pop
        content.onClose = { [weak self, weak pop] in if self?.rewritePopover === pop { self?.rewritePopover = nil } }
        let anchor = docView.rewriteAnchor(previewContext: previewContext)
        pop.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
        if let frame = content.view.window?.frame, let anchorWin = anchor.view.window {
            let sel = docView.rewriteSelectionRect(previewContext: previewContext) ?? anchor
            let pt = anchorWin.convertPoint(toScreen: sel.view.convert(NSPoint(x: sel.rect.midX, y: sel.rect.midY), to: nil))
            let dx = pt.x - frame.midX, dy = pt.y - frame.midY, angle = atan2(dy, dx), tilt = CGFloat.pi * 25 / 180
            content.glowStartAngle = abs(abs(angle) - .pi / 2) >= tilt ? angle : (dy >= 0 ? .pi / 2 : -.pi / 2) + (dx >= 0 ? -1 : 1) * (dy >= 0 ? 1 : -1) * tilt
        }
    }

    private func rewriteSelectionChanged(previewContext: PreviewContext?, focus: Bool) {
        guard let pop = rewritePopover, pop.isShown, let c = pop.contentViewController as? AIRewritePopover, c.followSelection(previewContext: previewContext) else { return }
        let anchor = docView.rewriteAnchor(previewContext: previewContext)
        pop.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
        if focus, let w = c.view.window { w.makeKey(); w.makeFirstResponder(c.instruction) }
    }

    @objc func compareWithDisk(_ sender: Any?) {
        guard !isDraft, let url = docView.fileURL, let window, window.attachedSheet == nil else { return }
        docView.beginComparing()
        window.contentViewController?.presentAsSheet(DiffSheet(fileName: url.lastPathComponent, disk: docView.diskText(), mine: docView.text, base: url.deletingLastPathComponent()) { [weak self] in self?.docView.finishComparing($0) })
    }
    @objc func findInFolder(_ sender: Any?) {
        guard !isDraft, let window else { return }; let sel = docView.selectedText
        searchPanel.show(over: window, workspace: workspace, query: sel.count <= 200 && !sel.contains("\n") ? sel : nil) { [weak self] m, q in self?.openSearchResult(m, query: q) }
    }
    func openSearchResult(_ match: FolderSearch.Match, query: String) {
        copyToPasteboard(query, board: NSPasteboard(name: .find)); openFile(match.url) { [weak self] in self?.docView.reveal(line: match.line, range: match.range) }
    }

    @objc func showReadMode(_ s: Any?) { docView.setMode(.read) }
    @objc func showSplitMode(_ s: Any?) { docView.setMode(.split) }
    @objc func showSourceMode(_ s: Any?) { docView.setMode(.source) }
    @objc func zoomIn(_ s: Any?) { docView.changeZoom(by: 1) }
    @objc func zoomOut(_ s: Any?) { docView.changeZoom(by: -1) }
    @objc func zoomReset(_ s: Any?) { docView.changeZoom(by: 0) }
    @objc func editorFontBigger(_ s: Any?) { docView.changeEditorFontSize(by: 1) }
    @objc func editorFontSmaller(_ s: Any?) { docView.changeEditorFontSize(by: -1) }
    @objc func editorFontReset(_ s: Any?) { docView.changeEditorFontSize(by: 0) }
    @objc func quickOpen(_ s: Any?) { if let window { quickOpenPanel.show(over: window, files: workspace.files, workspace: workspace) { [weak self] in self?.openFile($0) } } }
    @objc private func modeChanged(_ s: NSToolbarItemGroup) { docView.setMode([.read, .split, .source][max(0, s.selectedIndex)]) }
    private func updateModeControl(_ mode: ViewMode) { modeGroup?.selectedIndex = [ViewMode.read, .split, .source].firstIndex(of: mode) ?? 0 }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showReadMode(_:)): item.state = docView.mode == .read ? .on : .off
        case #selector(showSplitMode(_:)): item.state = docView.mode == .split ? .on : .off
        case #selector(showSourceMode(_:)): item.state = docView.mode == .source ? .on : .off
        case #selector(saveDocument(_:)): item.title = isDraft ? "存储…" : "存储"; return isDraft || docView.isDirty
        case #selector(revealInFinder(_:)), #selector(findInFolder(_:)): return !isDraft
        case #selector(printDocument(_:)), #selector(exportHTML(_:)): return docView.fileURL != nil
        case #selector(exportImage(_:)), #selector(exportPDF(_:)), #selector(exportWord(_:)): return canPreviewExport
        case #selector(aiRewrite(_:)): return window?.attachedSheet == nil && rewritePopover == nil && docView.canRewrite
        case #selector(compareWithDisk(_:)): return !isDraft && docView.fileURL != nil
        case #selector(editorFontBigger(_:)): return docView.editorFontSize < DocumentViewController.editorFontSizeRange.upperBound
        case #selector(editorFontSmaller(_:)): return docView.editorFontSize > DocumentViewController.editorFontSizeRange.lowerBound
        default: break
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isDraft && !closeWithoutAsking {
            if draftIsEmpty { return true }; docView.saveIfNeeded()
            promptForDraft { [weak self] c in
                guard let self else { return }
                if c == .save { self.saveDraftAs() } else if c == .delete { if let d = self.docView.fileURL { self.drafts.delete(d) }; self.closeWithoutAsking = true; self.window?.close() }
            }
            return false
        }
        guard docView.isDirty else { return true }
        var decided: Bool?
        docView.confirmLeaving { [weak self] ok in if decided == nil { decided = ok } else if ok { self?.window?.close() } }
        if let decided { return decided }; decided = false; return false
    }
    func windowWillClose(_ n: Notification) { if isDraft, draftIsEmpty, let d = docView.fileURL { drafts.delete(d) } else if !closeWithoutAsking { docView.saveIfNeeded() }; workspace.stop(); onClose?() }
    func windowDidResignKey(_ n: Notification) { docView.saveIfNeeded() }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.modeItem, .flexibleSpace, Self.recentItem, Self.quickOpenItem, Self.newDraftItem]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.modeItem:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: ["book", "rectangle.split.2x1", "chevron.left.forwardslash.chevron.right"].map { sfSymbol($0)! },
                                       selectionMode: .selectOne, labels: ["阅读", "对照", "源码"], target: self, action: #selector(modeChanged(_:)))
            g.label = "模式"; for (i, tip) in ["阅读（⌃⌘1）", "对照（⌃⌘2）", "源码（⌃⌘3）"].enumerated() { g.subitems[i].toolTip = tip }
            modeGroup = g; updateModeControl(docView.mode); return g
        case Self.recentItem:
            let i = NSMenuToolbarItem(itemIdentifier: id); if let recentItems { i.menu = recentItems.makeMenu() } else { i.isEnabled = false }
            i.image = sfSymbol("clock.arrow.circlepath", "最近打开"); i.label = "最近打开"; i.toolTip = "最近打开的文件夹和文件"; return i
        case Self.quickOpenItem, Self.newDraftItem:
            let q = id == Self.quickOpenItem, i = NSToolbarItem(itemIdentifier: id)
            i.image = sfSymbol(q ? "magnifyingglass" : "square.and.pencil", q ? "快速打开" : "新建草稿")
            i.label = q ? "快速打开" : "新建"; i.toolTip = q ? "快速打开（⇧⌘O）" : "新建草稿（⌘N）"
            i.target = q ? self : NSApp.delegate; i.action = q ? #selector(quickOpen(_:)) : #selector(AppDelegate.newDraft(_:)); return i
        default: return nil
        }
    }
}
