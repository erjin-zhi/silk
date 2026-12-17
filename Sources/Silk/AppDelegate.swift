import AppKit
import UniformTypeIdentifiers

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
        super.init(); recentItems.onOpen = { [weak self] u, r in self?.open(u, preferredRoot: r) }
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
        for e in entries {
            if let p = e["draft"], fm.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p); if drafts.contains(u) { makeDraftWindow(u) }
            } else if let root = e["root"] {
                var isDir: ObjCBool = false; guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
                let file = e["file"].flatMap { fm.fileExists(atPath: $0, isDirectory: &isDir) && !isDir.boolValue ? URL(fileURLWithPath: $0) : nil }
                let singleFile = e["singleFile"] == "1"
                if singleFile && file == nil { continue }
                makeWindow(root: URL(fileURLWithPath: root), restoring: file, singleFile: singleFile)
            } else if let p = e["path"], fm.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p)
                makeWindow(root: u.hasDirectoryPath ? u : u.deletingLastPathComponent(), restoring: u.hasDirectoryPath ? nil : u, singleFile: !u.hasDirectoryPath)
            }
        }
        let open = Set(windows.compactMap { $0.isDraft ? $0.docView.fileURL?.standardizedFileURL.path : nil })
        for d in drafts.all() where !open.contains(d.standardizedFileURL.path) { if DraftStore.isEmpty(d) { drafts.delete(d) } else { makeDraftWindow(d) } }
        if windows.isEmpty { newDraft(nil) }
        saveState()
    }

    func saveState() {
        guard !terminating else { return }
        defaults.set(windows.compactMap { w -> [String: String]? in
            if w.isDraft { return w.docView.fileURL.map { ["draft": $0.path] } }
            if w.isSingleFile && w.docView.fileURL == nil { return nil }
            var e = ["root": w.workspace.root.path]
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
        let c = WorkspaceWindowController(root: file.deletingLastPathComponent(), initialFile: file, draft: true, drafts: drafts, recentItems: recentItems)
        c.saveDirectory = saveDirectory; c.onDraftSaved = { [weak self] in self?.open($0, presentation: .navigation) }; add(c)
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

    enum OpenPresentation { case singleFile, batch, navigation }

    private func openSelection(_ urls: [URL]) {
        for url in urls { open(url, presentation: urls.count == 1 ? .singleFile : .batch) }
    }

    func open(_ url: URL, fragment: String? = nil, preferredRoot: URL? = nil, presentation: OpenPresentation = .singleFile) {
        var url = url.standardizedFileURL, isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return NSSound.beep() }
        let folder = isDir.boolValue; if url.hasDirectoryPath != folder { url = URL(fileURLWithPath: url.path, isDirectory: folder) }
        let ws = windows.filter { !$0.isDraft }, (root, existing): (URL, WorkspaceWindowController?) = if folder {
            (url, ws.first { $0.workspace.root.path == url.path })
        } else if let displaying = ws.first(where: { $0.docView.fileURL?.path == url.path }) {
            (displaying.workspace.root, displaying)
        } else if let preferredRoot, Workspace.contains(url, in: preferredRoot) {
            (preferredRoot, ws.first { $0.workspace.root.path == preferredRoot.path })
        } else { (url.deletingLastPathComponent(), ws.first { $0.workspace.contains(url) }) }
        let singleFile = !folder && presentation == .singleFile && existing?.docView.fileURL?.path != url.path
        let target = existing.map { $0.showWindow(nil); return $0 } ?? makeWindow(root: root, singleFile: singleFile)
        if folder {
            existing?.showFolder()
            recentItems.note(url, isDirectory: true)
        } else {
            target.openFile(url, fragment: fragment, singleFile: singleFile) { [weak target] in
                if presentation == .batch { target?.showFolder() }
            }
        }
        for w in windows where w.isDraft && w !== target && w.draftIsEmpty { w.window?.close() }
        saveState()
    }

    @discardableResult
    private func makeWindow(root: URL, restoring file: URL? = nil, singleFile: Bool = false) -> WorkspaceWindowController {
        let c = WorkspaceWindowController(root: root, initialFile: file, drafts: drafts, recentItems: recentItems, singleFile: singleFile); add(c); return c
    }
    private func add(_ c: WorkspaceWindowController) {
        c.onClose = { [weak self, weak c] in self?.windows.removeAll { $0 === c }; self?.saveState() }
        c.onStateChange = { [weak self] in self?.saveState() }; c.onNewDraft = { [weak self] in self?.newDraft($0) }
        windows.append(c); c.showWindow(nil); if c.isDraft { c.docView.focusEditor() }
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
