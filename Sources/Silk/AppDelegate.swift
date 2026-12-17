import AppKit
import UniformTypeIdentifiers

enum OpenPresentation {
    case singleFile, sidebarRecent, batch, navigation

    // 从侧栏翻阅历史文件时仍优先阅读，但保留侧栏方便继续选择。
    var isSingleFile: Bool { self == .singleFile || self == .sidebarRecent }
    var collapsesSidebar: Bool { self == .singleFile }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var windows: [WorkspaceWindowController] = [], terminating = false
    private var openedAtLaunch = false
    private let defaults: UserDefaults
    let drafts: DraftStore, recentItems: RecentItems
    static let stateKey = "openWindows"
    private static let lastOpenedKey = "lastOpenedPath"

    init(defaults: UserDefaults = .standard, drafts: DraftStore = .standard, systemRecents: (any SystemRecentDocuments)? = nil) {
        self.defaults = defaults; self.drafts = drafts; recentItems = RecentItems(defaults: defaults, system: systemRecents)
        super.init()
        recentItems.onOpen = { [weak self] url, root, fromSidebar in
            self?.open(url, preferredRoot: root, presentation: fromSidebar ? .sidebarRecent : .singleFile)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        DebugHooks.log("开始启动")
        NSApp.mainMenu = MainMenu.make(recentMenu: recentItems.makeMenu())
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged), name: .silkConfigDidChange, object: ConfigStore.shared)
        ConfigStore.shared.start()
        NSApp.windowsMenu = NSApp.mainMenu?.item(withTitle: "窗口")?.submenu
    }

    @objc private func configChanged() {
        let cfg = ConfigStore.shared.config
        NSApp.appearance = cfg.appearance == "dark" ? NSAppearance(named: .darkAqua) : cfg.appearance == "light" ? NSAppearance(named: .aqua) : nil
        recentItems.apply(cfg.recent)
        NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "配置问题…")?.isHidden = ConfigStore.shared.issues.isEmpty
    }

    @objc func openConfig(_ sender: Any?) { ConfigStore.shared.openConfig() }
    @objc func reloadConfig(_ sender: Any?) { ConfigStore.shared.reload(manual: true) }
    @objc func viewDefaults(_ sender: Any?) { ConfigStore.shared.openDefaults() }
    @objc func configIssues(_ sender: Any?) { ConfigStore.shared.showIssues() }
    @objc func showAbout(_ sender: Any?) { AboutWindowController.shared.show() }
    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.checkForUpdates() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DebugHooks.installIfNeeded(); Updater.shared.start(); DebugHooks.log("启动完成")
        if !openedAtLaunch && windows.isEmpty { restoreLastSession() }
    }

    func restoreLastSession() {
        let entries = (defaults.array(forKey: Self.stateKey) as? [[String: String]]) ?? defaults.string(forKey: Self.lastOpenedKey).map { [["path": $0]] } ?? []
        let fm = FileManager.default
        var missingFolders: Set<URL> = []
        for e in entries {
            if let p = e["draft"], fm.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p)
                if drafts.contains(u), windowDisplaying(u) == nil { makeDraftWindow(u) }
            } else if let root = e["root"] {
                var isDir: ObjCBool = false; guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
                let file = e["file"].flatMap { fm.fileExists(atPath: $0, isDirectory: &isDir) && !isDir.boolValue ? URL(fileURLWithPath: $0) : nil }
                let singleFile = e["singleFile"] == "1"
                let showFolder = e["showFolder"].map { $0 == "1" } ?? !singleFile
                let directory = URL(fileURLWithPath: root, isDirectory: true)
                if let file {
                    guard windowDisplaying(file) == nil else { continue }
                } else {
                    guard showFolder else { continue }
                    if e["file"] != nil { missingFolders.insert(directory); continue }
                    if workspace(at: directory) != nil { continue }
                }
                makeWindow(root: directory, restoring: file, presentation: singleFile ? .singleFile : .navigation, showFolder: showFolder)
            } else if let p = e["path"], fm.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p)
                makeWindow(root: u.hasDirectoryPath ? u : u.deletingLastPathComponent(), restoring: u.hasDirectoryPath ? nil : u,
                           presentation: u.hasDirectoryPath ? .navigation : .singleFile, showFolder: u.hasDirectoryPath)
            }
        }
        // 同一文件夹有其他标签页存活时，丢失的文件不应额外恢复成一个空窗口。
        for root in missingFolders where workspace(at: root) == nil { makeWindow(root: root, showFolder: true) }
        let open = Set(windows.compactMap { $0.isDraft ? $0.docView.fileURL?.standardizedFileURL.path : nil })
        for d in drafts.all() where !open.contains(d.standardizedFileURL.path) { if DraftStore.isEmpty(d) { drafts.delete(d) } else { makeDraftWindow(d) } }
        if windows.isEmpty { newDraft(nil) }
        documentsChanged()
    }

    func saveState() {
        guard !terminating else { return }
        defaults.set(windows.compactMap { w -> [String: String]? in
            if w.isDraft { return w.docView.fileURL.map { ["draft": $0.path] } }
            if !w.workspace.showsFolder && w.docView.fileURL == nil { return nil }
            var e = ["root": w.workspace.root.path, "showFolder": w.workspace.showsFolder ? "1" : "0"]
            if let f = w.docView.fileURL {
                e["file"] = f.path
                if w.isSingleFile { e["singleFile"] = "1" }
            }
            return e
        }, forKey: Self.stateKey)
    }

    @objc func newDraft(_ sender: Any?) {
        let from = (sender as? WorkspaceWindowController) ?? windows.first { $0.window === NSApp.keyWindow || $0.window === NSApp.mainWindow }
        do { makeDraftWindow(try drafts.create(), saveDirectory: from?.isDraft == false ? from?.workspace.root : nil); saveState() }
        catch { NSAlert(error: error).runModal() }
    }

    private func makeDraftWindow(_ file: URL, saveDirectory: URL? = nil) {
        let c = WorkspaceWindowController(workspace: Workspace(root: file.deletingLastPathComponent()), initialFile: file,
                                          draft: true, drafts: drafts, recentItems: recentItems)
        c.saveDirectory = saveDirectory; add(c)
    }

    func application(_ sender: NSApplication, open urls: [URL]) { openedAtLaunch = true; openSelection(urls) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if !flag && windows.isEmpty { newDraft(nil) }; return true }
    func applicationDidResignActive(_ notification: Notification) { windows.forEach { $0.saveIfNeeded() } }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var remaining = windows[...], waiting = false, cancelled = false
        func step() {
            while let w = remaining.popFirst() {
                var answer: Bool?, asked = false
                w.confirmClosing { ok in answer = ok; guard asked else { return }; if ok { step() } else { NSApp.reply(toApplicationShouldTerminate: false) } }
                if answer == nil { asked = true; waiting = true; return }
                if answer == false { if waiting { NSApp.reply(toApplicationShouldTerminate: false) }; cancelled = true; return }
            }
            if waiting { terminating = true; NSApp.reply(toApplicationShouldTerminate: true) }
        }
        saveState(); step()
        if waiting { return .terminateLater }; if cancelled { return .terminateCancel }
        terminating = true; return .terminateNow
    }

    @objc func openDocument(_ sender: Any?) {
        let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.message = "选择 Markdown 文件或文件夹"; p.prompt = "打开"; p.allowedContentTypes = MarkdownFiles.contentTypes
        p.begin { [weak self, weak p] r in if r == .OK, let p { self?.openSelection(p.urls) } }
    }

    private func openSelection(_ urls: [URL]) {
        for url in urls { open(url, presentation: urls.count == 1 ? .singleFile : .batch) }
    }

    func windowDisplaying(_ url: URL) -> WorkspaceWindowController? {
        if let exact = windows.first(where: { $0.docView.fileURL?.path == url.path }) { return exact }
        guard let path = MarkdownFiles.canonicalPath(of: url) else { return nil }
        return windows.first { window in
            guard let file = window.docView.fileURL else { return false }
            return MarkdownFiles.canonicalPath(of: file) == path
        }
    }

    private func workspace(at root: URL) -> Workspace? {
        windows.first { !$0.isDraft && $0.workspace.root.path == root.path }?.workspace
    }

    private func frontWindow(in candidates: [WorkspaceWindowController]) -> WorkspaceWindowController? {
        guard !candidates.isEmpty else { return nil }
        let app = NSApplication.shared
        let key = app.keyWindow?.sheetParent ?? app.keyWindow
        return candidates.first { $0.window === key || $0.window === app.mainWindow }
            ?? candidates.last { $0.window?.tabGroup?.selectedWindow === $0.window }
            ?? candidates.last
    }

    private func openFolder(_ url: URL) {
        // 先开文件再开上级文件夹时，保留已经打开的编辑器，让它们使用新目录的文件树。
        let related = windows.filter { window in
            guard !window.isDraft else { return false }
            if window.workspace.root.path == url.path { return true }
            guard !window.workspace.showsFolder, let file = window.docView.fileURL else { return false }
            return Workspace.contains(file, in: url)
        }
        let target: WorkspaceWindowController
        if let existing = frontWindow(in: related) {
            let folder = workspace(at: url) ?? Workspace(root: url)
            folder.showsFolder = true
            for window in related { window.useWorkspace(folder) }
            target = existing
        } else {
            target = makeWindow(root: url, showFolder: true)
        }
        target.showFileList()
        recentItems.note(url, isDirectory: true)
        documentsChanged()
    }

    private func rootForFile(_ url: URL, preferred: URL?) -> URL {
        if let preferred, Workspace.contains(url, in: preferred) { return preferred }
        let folders = windows.map(\.workspace).filter { $0.showsFolder && $0.contains(url) }
        return folders.max { $0.root.path.count < $1.root.path.count }?.root ?? url.deletingLastPathComponent()
    }

    func open(_ url: URL, fragment: String? = nil, preferredRoot: URL? = nil, presentation: OpenPresentation = .singleFile,
              from source: WorkspaceWindowController? = nil, then: ((WorkspaceWindowController) -> Void)? = nil) {
        var url = url.standardizedFileURL, isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return NSSound.beep() }
        if url.hasDirectoryPath != isDir.boolValue { url = URL(fileURLWithPath: url.path, isDirectory: isDir.boolValue) }
        if isDir.boolValue {
            openFolder(url)
        } else {
            let existing = windowDisplaying(url)
            let root = existing?.workspace.root ?? rootForFile(url, preferred: preferredRoot)
            let siblings = windows.filter { !$0.isDraft && $0.workspace.root.path == root.path }
            let origin = source ?? frontWindow(in: siblings)
            if let origin, origin !== existing, origin.isBusy {
                NSSound.beep(); origin.activate(); return
            }

            // 有文档的标签只复用同一份文件，空文件夹窗口可以接收首份文档。
            let reusable = existing ?? siblings.first { $0.docView.fileURL == nil }
            let followSingleFile = presentation == .navigation && source?.isSingleFile == true && source?.isSidebarCollapsed == true
            let layout: OpenPresentation = followSingleFile ? .singleFile : presentation
            let target = reusable ?? makeWindow(root: root, presentation: layout)
            target.activate(expandSidebar: layout == .sidebarRecent || source?.isSidebarCollapsed == false)
            target.displayFile(existing?.docView.fileURL ?? url, fragment: fragment, presentation: layout) { opened in
                if presentation == .batch { opened.showFileList() }
                if !opened.isDraft { self.recentItems.note(url, isDirectory: false, workspaceRoot: opened.workspace.root) }
                then?(opened)
            }
            guard target.docView.fileURL != nil else {
                if reusable == nil && windows.count > 1 { target.window?.close(); origin?.activate() }
                saveState()
                return
            }
            if target.isDraft { return }
        }
        for w in windows where w.isDraft && w.draftIsEmpty { w.window?.close() }
        saveState()
    }

    @discardableResult
    private func makeWindow(root: URL, restoring file: URL? = nil, presentation: OpenPresentation = .navigation, showFolder: Bool = false) -> WorkspaceWindowController {
        let workspace = workspace(at: root) ?? Workspace(root: root)
        if showFolder { workspace.showsFolder = true }
        let c = WorkspaceWindowController(workspace: workspace, initialFile: file, drafts: drafts, recentItems: recentItems, presentation: presentation)
        add(c)
        return c
    }

    private func add(_ c: WorkspaceWindowController) {
        c.appDelegate = self
        windows.append(c)
        refreshSidebars()
        c.showWindow(nil)
        if c.isDraft { c.docView.focusEditor() }
    }

    func windowClosed(_ controller: WorkspaceWindowController) {
        windows.removeAll { $0 === controller }
        documentsChanged()
    }

    func documentsChanged() {
        guard !terminating else { return }
        refreshSidebars()
        saveState()
    }

    private func refreshSidebars() {
        var draftNumber = 0
        let documents = windows.compactMap { window -> SidebarViewController.OpenDocument? in
            guard let url = window.docView.fileURL else { return nil }
            if window.isDraft { draftNumber += 1 }
            let draftTitle = draftNumber > 1 ? "未命名草稿 \(draftNumber)" : "未命名草稿"
            return .init(id: ObjectIdentifier(window), title: window.isDraft ? draftTitle : url.lastPathComponent,
                         url: window.isDraft ? nil : url, isDraft: window.isDraft)
        }
        for window in windows { window.setOpenDocuments(documents) }
    }

    func activateDocument(_ id: ObjectIdentifier) {
        windows.first { ObjectIdentifier($0) == id }?.activate(expandSidebar: true)
    }

    func closeDocument(_ id: ObjectIdentifier) {
        guard let target = windows.first(where: { ObjectIdentifier($0) == id }), let window = target.window else { return }
        if window.attachedSheet != nil || target.isBusy {
            target.activate(); return
        }
        if target.isDraft || target.docView.isDirty { target.activate(expandSidebar: true) }
        window.performClose(nil)
    }

    @objc func makeDefaultMarkdownApp(_ sender: Any?) {
        let app = Bundle.main.bundleURL, types = MarkdownFiles.defaultAppTypes.filter { !MarkdownFiles.isDefaultApp(app, for: $0) }
        Task { @MainActor in
            var failed: (any Error)?
            for t in types { do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: t) } catch { failed = failed ?? error } }
            let ok = failed == nil || MarkdownFiles.isDefaultApp(app)
            makeAlert(ok ? "Silk 已是 Markdown 文件的默认打开方式" : "没能设为默认打开方式",
                      info: ok ? "在 Finder 里双击 .md 文件会用 Silk 打开。想换回别的 App，可以在 Finder 的「显示简介」→「打开方式」里修改。"
                               : (failed?.localizedDescription ?? "可以在 Finder 里选中一个 .md 文件，「显示简介」→「打开方式」选 Silk，再点「全部更改…」。"),
                      style: ok ? .informational : .warning).runModal()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates(_:)) { return Updater.shared.canCheckForUpdates }
        if item.action == #selector(makeDefaultMarkdownApp(_:)) {
            guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return false }
            let ok = MarkdownFiles.isDefaultApp(Bundle.main.bundleURL); item.state = ok ? .on : .off; return !ok
        }
        return true
    }
}

final class SilkDocumentController: NSDocumentController {
    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.open(url) }; completionHandler(nil, false, nil)
    }
}
