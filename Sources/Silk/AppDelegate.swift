import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var windows: [WorkspaceWindowController] = []
    private var openedAtLaunch = false
    /// 确定要退出了。退出时 AppKit 还会把窗口一个个关掉，这时不能再改记下的状态，不然下次就恢复成空的了。
    private(set) var terminating = false
    private let defaults: UserDefaults
    let drafts: DraftStore
    let recentItems: RecentItems

    /// 退出时开着的窗口，下次启动照原样打开。
    static let stateKey = "openWindows"
    /// 旧版本只记最后打开的一个路径，第一次升级时用它恢复。
    private static let lastOpenedKey = "lastOpenedPath"

    init(defaults: UserDefaults = .standard, drafts: DraftStore = .standard, systemRecents: (any SystemRecentDocuments)? = nil) {
        self.defaults = defaults
        self.drafts = drafts
        recentItems = RecentItems(defaults: defaults, system: systemRecents)
        super.init()
        recentItems.onOpen = { [weak self] url, root in self?.open(url, preferredRoot: root) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        DebugHooks.log("开始启动")
        NSApp.mainMenu = MainMenu.make(recentMenu: recentItems.makeMenu())
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged),
                                               name: .silkConfigDidChange, object: ConfigStore.shared)
        ConfigStore.shared.start()
        NSApp.windowsMenu = NSApp.mainMenu?.item(withTitle: "窗口")?.submenu
    }

    @objc private func configChanged() {
        let config = ConfigStore.shared.config
        switch config.appearance {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
        recentItems.apply(config.recent)
        MainMenu.refreshAI()
        NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "配置问题…")?.isHidden = ConfigStore.shared.issues.isEmpty
    }

    @objc func openConfig(_ sender: Any?) { ConfigStore.shared.openConfig() }
    @objc func reloadConfig(_ sender: Any?) { ConfigStore.shared.reload(manual: true) }
    @objc func viewDefaults(_ sender: Any?) { ConfigStore.shared.openDefaults() }
    @objc func configIssues(_ sender: Any?) { ConfigStore.shared.showIssues() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DebugHooks.installIfNeeded()
        Updater.shared.start()
        DebugHooks.log("启动完成")
        // 从 Finder 双击打开时，application(_:open:) 会先于这里被调用，就只打开那个文件。
        guard !openedAtLaunch, windows.isEmpty else { return }
        restoreLastSession()
    }

    // MARK: - 启动时恢复

    /// 恢复上次退出时开着的窗口（文件夹、文件、草稿）；没有可恢复的，就开一份空白草稿。
    /// 上次没存走、也没删掉的草稿（比如 App 崩溃了）也一并打开，写的东西不会丢。
    func restoreLastSession() {
        var entries = defaults.array(forKey: Self.stateKey) as? [[String: String]]
        if entries == nil, let path = defaults.string(forKey: Self.lastOpenedKey) {
            entries = [["path": path]]
        }
        for entry in entries ?? [] {
            if let path = entry["draft"] {
                let url = URL(fileURLWithPath: path)
                if FileManager.default.fileExists(atPath: path), drafts.contains(url) { makeDraftWindow(url) }
            } else if let root = entry["root"] {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                let file = entry["file"].map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                makeWindow(root: URL(fileURLWithPath: root), restoring: file)
            } else if let path = entry["path"], FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path)
                if url.hasDirectoryPath {
                    makeWindow(root: url)
                } else {
                    makeWindow(root: url.deletingLastPathComponent(), restoring: url)
                }
            }
        }

        let open = Set(windows.compactMap { $0.isDraft ? $0.docView.fileURL?.standardizedFileURL.path : nil })
        for draft in drafts.all() where !open.contains(draft.standardizedFileURL.path) {
            if DraftStore.isEmpty(draft) { drafts.delete(draft) } else { makeDraftWindow(draft) }
        }
        if windows.isEmpty { newDraft(nil) }
        saveState()
    }

    /// 把现在开着的窗口记下来。
    func saveState() {
        guard !terminating else { return }
        let entries: [[String: String]] = windows.compactMap { window in
            if window.isDraft {
                return window.docView.fileURL.map { ["draft": $0.path] }
            }
            var entry = ["root": window.workspace.root.path]
            if let file = window.docView.fileURL { entry["file"] = file.path }
            return entry
        }
        defaults.set(entries, forKey: Self.stateKey)
    }

    // MARK: - 草稿

    /// 新建一份空白草稿。
    /// 从文件夹窗口里新建的（侧栏按钮、工具栏按钮、⌘N），存储时默认存回那个文件夹。
    @objc func newDraft(_ sender: Any?) {
        let from = (sender as? WorkspaceWindowController)
            ?? windows.first { $0.window === NSApp.keyWindow || $0.window === NSApp.mainWindow }
        do {
            makeDraftWindow(try drafts.create(), saveDirectory: from?.isDraft == false ? from?.workspace.root : nil)
            saveState()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func makeDraftWindow(_ file: URL, saveDirectory: URL? = nil) {
        let controller = WorkspaceWindowController(
            root: file.deletingLastPathComponent(), initialFile: file, draft: true, drafts: drafts, recentItems: recentItems
        )
        controller.saveDirectory = saveDirectory
        controller.onDraftSaved = { [weak self] url in self?.open(url) }
        add(controller)
    }

    /// 打开了真正的文件后，没动过的空白草稿窗口就没用了，顺手关掉（和「文本编辑」一样）。
    private func closeUntouchedDrafts(except keep: WorkspaceWindowController?) {
        for window in windows where window.isDraft && window !== keep && window.draftIsEmpty {
            window.window?.close()
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        openedAtLaunch = true
        urls.forEach { open($0) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 窗口都关了，点 Dock 图标：开一份空白草稿，而不是弹打开面板。
        if !flag && windows.isEmpty { newDraft(nil) }
        return true
    }

    func applicationDidResignActive(_ notification: Notification) {
        windows.forEach { $0.saveIfNeeded() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 逐个窗口确认：存得下来的直接存；存不下来的弹窗问用户，等回答再接着看下一个，有一个取消就不退出。
        var remaining = windows[...]
        var waiting = false
        var cancelled = false
        func step() {
            while let window = remaining.popFirst() {
                var answer: Bool?
                var asked = false
                window.confirmClosing { ok in
                    answer = ok
                    guard asked else { return }
                    if ok { step() } else { NSApp.reply(toApplicationShouldTerminate: false) }
                }
                if answer == nil {
                    asked = true
                    waiting = true
                    return
                }
                if answer == false {
                    if waiting { NSApp.reply(toApplicationShouldTerminate: false) }
                    cancelled = true
                    return
                }
            }
            if waiting {
                terminating = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        // 先记下开着的窗口：退出时窗口不会一个个关掉，记下的就是下次要恢复的。
        saveState()
        step()
        if waiting { return .terminateLater }
        if cancelled { return .terminateCancel }
        terminating = true
        return .terminateNow
    }

    // MARK: - 打开

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "选择 Markdown 文件或文件夹"
        panel.prompt = "打开"
        panel.allowedContentTypes = MarkdownFiles.contentTypes
        // 不用 runModal：面板开着时，从 Finder 拖进来或双击的文件也能正常打开。
        panel.begin { [weak self, weak panel] response in
            guard response == .OK, let urls = panel?.urls else { return }
            urls.forEach { self?.open($0) }
        }
    }

    func open(_ url: URL, fragment: String? = nil, preferredRoot: URL? = nil) {
        var url = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            NSSound.beep()
            return
        }

        let folder = isDirectory.boolValue
        // 从系统导入的 URL 可能缺少目录末尾的斜杠，按磁盘实际类型打开并更新分组。
        if url.hasDirectoryPath != folder { url = URL(fileURLWithPath: url.path, isDirectory: folder) }

        let workspaces = windows.filter { !$0.isDraft }
        let root: URL
        let existing: WorkspaceWindowController?
        if folder {
            root = url
            existing = workspaces.first { $0.workspace.root.path == url.path }
        } else if let preferredRoot, Workspace.contains(url, in: preferredRoot) {
            // 文件存在，包含它的上级目录也存在。已经在别的窗口显示时直接回到那个窗口。
            root = preferredRoot
            existing = workspaces.first { $0.docView.fileURL?.path == url.path }
                ?? workspaces.first { $0.workspace.root.path == preferredRoot.path }
        } else {
            root = url.deletingLastPathComponent()
            existing = workspaces.first { $0.workspace.contains(url) }
        }

        let target: WorkspaceWindowController
        if let existing {
            existing.showWindow(nil)
            target = existing
        } else {
            target = makeWindow(root: root)
        }

        if folder {
            recentItems.note(url, isDirectory: true)
        } else {
            target.openFile(url, fragment: fragment)
        }

        closeUntouchedDrafts(except: target)
        saveState()
    }

    @discardableResult
    private func makeWindow(root: URL, restoring file: URL? = nil) -> WorkspaceWindowController {
        let controller = WorkspaceWindowController(root: root, initialFile: file, drafts: drafts, recentItems: recentItems)
        add(controller)
        return controller
    }

    private func add(_ controller: WorkspaceWindowController) {
        controller.onClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
            self?.saveState()
        }
        controller.onStateChange = { [weak self] in self?.saveState() }
        controller.onNewDraft = { [weak self] from in self?.newDraft(from) }
        windows.append(controller)
        controller.showWindow(nil)
        if controller.isDraft { controller.docView.focusEditor() }
    }
}

// MARK: - 关于与更新

extension AppDelegate {
    @objc func showAbout(_ sender: Any?) {
        AboutWindowController.shared.show()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        Updater.shared.checkForUpdates()
    }
}

// MARK: - 默认打开方式

extension AppDelegate {
    /// 把 Silk 设成 Markdown 文件的默认打开方式。系统会弹框请用户确认。
    /// 已经归 Silk 的类型不再设，免得重复弹框；全都是 Silk 时菜单项是灰的，点不到这里。
    @objc func makeDefaultMarkdownApp(_ sender: Any?) {
        let app = Bundle.main.bundleURL
        let types = MarkdownFiles.defaultAppTypes.filter { !MarkdownFiles.isDefaultApp(app, for: $0) }
        Task { @MainActor in
            var failed: (any Error)?
            for type in types {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
                } catch {
                    failed = failed ?? error
                }
            }
            let alert = NSAlert()
            // 系统没报错就算设好了：刚设完那一下查询结果可能还没更新，不能只凭它判断。
            if failed == nil || MarkdownFiles.isDefaultApp(app) {
                alert.messageText = "Silk 已是 Markdown 文件的默认打开方式"
                alert.informativeText = "在 Finder 里双击 .md 文件会用 Silk 打开。想换回别的 App，可以在 Finder 的「显示简介」→「打开方式」里修改。"
            } else {
                alert.alertStyle = .warning
                alert.messageText = "没能设为默认打开方式"
                alert.informativeText = failed?.localizedDescription
                    ?? "可以在 Finder 里选中一个 .md 文件，「显示简介」→「打开方式」选 Silk，再点「全部更改…」。"
            }
            alert.runModal()
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return Updater.shared.canCheckForUpdates
        }
        if menuItem.action == #selector(makeDefaultMarkdownApp(_:)) {
            // swift run 直接跑可执行文件时没有 App 包，设不了。
            guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return false }
            // 已经是默认就打勾并置灰：系统没有「取消默认」的说法，再点只会重新弹框。
            // 想换回别的 App，在 Finder 的「显示简介」→「打开方式」里改。
            let isDefault = MarkdownFiles.isDefaultApp(Bundle.main.bundleURL)
            menuItem.state = isDefault ? .on : .off
            return !isDefault
        }
        return true
    }
}

/// 从系统最近项目打开时也走 Silk 的打开逻辑。
final class SilkDocumentController: NSDocumentController {
    override func openDocument(
        withContentsOf url: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void
    ) {
        MainActor.assumeIsolated {
            (NSApp.delegate as? AppDelegate)?.open(url)
        }
        completionHandler(nil, false, nil)
    }
}
