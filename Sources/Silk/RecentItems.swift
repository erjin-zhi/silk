import AppKit

/// NSDocumentController 可能返回进程共享的实例，测试通过这个接口隔离系统记录。
@MainActor
protocol SystemRecentDocuments: AnyObject {
    var recentDocumentURLs: [URL] { get }
    func noteNewRecentDocumentURL(_ url: URL)
    func clearRecentDocuments(_ sender: Any?)
}

extension NSDocumentController: SystemRecentDocuments {}

/// 文件菜单和各窗口的工具栏共用。文件夹单独计数，浏览许多文件后仍能找回工作区。
@MainActor
final class RecentItems: NSObject, NSMenuDelegate {
    private let defaults: UserDefaults
    private let system: (any SystemRecentDocuments)?
    private static let key = "recentItems"
    private var limits = RecentConfig()
    private var folders: [String] = []
    private var files: [String] = []
    private var workspaceRoots: [String: String] = [:]
    private var canonicalPaths: [String: String] = [:]
    var onOpen: ((URL, URL?) -> Void)?

    var shouldRemoveMissing: (URL) -> Bool = { url in
        let alert = NSAlert()
        alert.messageText = "找不到「\(url.lastPathComponent)」"
        alert.informativeText = "项目可能已移动、删除，或所在磁盘尚未连接。\n\(url.path)"
        alert.addButton(withTitle: "保留记录")
        alert.addButton(withTitle: "移除记录")
        return alert.runModal() == .alertSecondButtonReturn
    }

    init(defaults: UserDefaults, system: (any SystemRecentDocuments)?) {
        self.defaults = defaults
        self.system = system
        super.init()
        if let saved = defaults.dictionary(forKey: Self.key) {
            folders = saved["folders"] as? [String] ?? []
            files = saved["files"] as? [String] ?? []
            // 旧记录只有路径，首次重新打开后再补齐工作区和真实路径。
            workspaceRoots = saved["workspaceRoots"] as? [String: String] ?? [:]
            canonicalPaths = saved["canonicalPaths"] as? [String: String] ?? [:]
        } else if let system {
            // 首次升级时沿用系统里已有的最近项目。清空后会存下空列表，不再导入。
            for url in system.recentDocumentURLs.reversed() where url.isFileURL {
                insert(url.standardizedFileURL.path, isDirectory: url.hasDirectoryPath)
            }
            save()
        }
    }

    func apply(_ limits: RecentConfig) {
        self.limits = limits
        let expired = Array(folders.dropFirst(limits.folders)) + files.dropFirst(limits.files)
        if !expired.isEmpty {
            expired.forEach(remove)
            save()
        }
    }

    func note(_ url: URL, isDirectory: Bool, workspaceRoot: URL? = nil) {
        let path = url.standardizedFileURL.path
        let canonical = MarkdownFiles.canonicalPath(of: url)
        // 只解析刚打开的项目。真实路径用于去重，菜单和重新打开仍沿用用户选择的路径。
        if let canonical {
            for other in folders + files where other != path && (canonicalPaths[other] ?? other) == canonical {
                remove(other)
            }
        }
        insert(path, isDirectory: isDirectory)
        if (isDirectory ? limits.folders : limits.files) > 0 {
            if canonical != path { canonicalPaths[path] = canonical }
            if !isDirectory { workspaceRoots[path] = workspaceRoot?.standardizedFileURL.path }
        }
        save()
        system?.noteNewRecentDocumentURL(url)
    }

    private func insert(_ path: String, isDirectory: Bool) {
        remove(path)
        if isDirectory {
            folders.insert(path, at: 0)
            if folders.count > limits.folders, let oldest = folders.last { remove(oldest) }
        } else {
            files.insert(path, at: 0)
            if files.count > limits.files, let oldest = files.last { remove(oldest) }
        }
    }

    private func remove(_ path: String) {
        folders.removeAll { $0 == path }
        files.removeAll { $0 == path }
        workspaceRoots.removeValue(forKey: path)
        canonicalPaths.removeValue(forKey: path)
    }

    private func save() {
        defaults.set([
            "folders": folders, "files": files,
            "workspaceRoots": workspaceRoots, "canonicalPaths": canonicalPaths,
        ], forKey: Self.key)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "最近打开")
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // 工具栏的下拉按钮会把第一项当作按钮标题。重建时给它留位，避免吞掉分组标题或空状态。
        if menu.supermenu == nil {
            menu.addItem(withTitle: "", action: nil, keyEquivalent: "").isHidden = true
        }
        if folders.isEmpty && files.isEmpty {
            menu.addItem(withTitle: "暂无最近打开的项目", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        add(folders, to: menu, isDirectory: true)
        if !folders.isEmpty && !files.isEmpty { menu.addItem(.separator()) }
        add(files, to: menu, isDirectory: false)
        menu.addItem(.separator())
        menu.addItem(withTitle: "清空记录", action: #selector(clear), keyEquivalent: "").target = self
    }

    private func add(_ paths: [String], to menu: NSMenu, isDirectory: Bool) {
        guard !paths.isEmpty else { return }
        menu.addItem(.sectionHeader(title: isDirectory ? "文件夹" : "文件"))
        let icon = NSImage(systemSymbolName: isDirectory ? "folder" : "doc.text", accessibilityDescription: nil)
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: isDirectory)
            let item = menu.addItem(withTitle: url.lastPathComponent, action: #selector(pick(_:)), keyEquivalent: "")
            let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            item.subtitle = parent.count > 48 ? "…" + parent.suffix(47) : parent
            item.toolTip = path
            item.image = icon
            item.representedObject = url
            item.target = self
        }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        // 只在点选时访问磁盘，避免未连接的网络卷拖慢整个菜单。
        guard FileManager.default.fileExists(atPath: url.path) else {
            if shouldRemoveMissing(url) {
                remove(url.path)
                save()
            }
            return
        }
        let root = workspaceRoots[url.path].map { URL(fileURLWithPath: $0, isDirectory: true) }
        onOpen?(url, root)
    }

    @objc private func clear() {
        folders.removeAll()
        files.removeAll()
        workspaceRoots.removeAll()
        canonicalPaths.removeAll()
        save()
        system?.clearRecentDocuments(nil)
    }
}
