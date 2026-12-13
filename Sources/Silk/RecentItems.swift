import AppKit

@MainActor
protocol SystemRecentDocuments: AnyObject {
    var recentDocumentURLs: [URL] { get }
    func noteNewRecentDocumentURL(_ url: URL)
    func clearRecentDocuments(_ sender: Any?)
}
extension NSDocumentController: SystemRecentDocuments {}

@MainActor
final class RecentItems: NSObject, NSMenuDelegate {
    private let defaults: UserDefaults, system: (any SystemRecentDocuments)?
    private static let key = "recentItems"
    private var limits = RecentConfig(), folders: [String] = [], files: [String] = []
    private var workspaceRoots: [String: String] = [:], canonicalPaths: [String: String] = [:]
    var onOpen: ((URL, URL?) -> Void)?

    var shouldRemoveMissing: (URL) -> Bool = { url in
        makeAlert("找不到「\(url.lastPathComponent)」", info: "项目可能已移动、删除，或所在磁盘尚未连接。\n\(url.path)", buttons: ["保留记录", "移除记录"]).runModal() == .alertSecondButtonReturn
    }

    init(defaults: UserDefaults, system: (any SystemRecentDocuments)?) {
        self.defaults = defaults; self.system = system; super.init()
        if let saved = defaults.dictionary(forKey: Self.key) {
            folders = saved["folders"] as? [String] ?? []; files = saved["files"] as? [String] ?? []
            workspaceRoots = saved["workspaceRoots"] as? [String: String] ?? [:]; canonicalPaths = saved["canonicalPaths"] as? [String: String] ?? [:]
        } else if let system {
            for url in system.recentDocumentURLs.reversed() where url.isFileURL { insert(url.standardizedFileURL.path, isDirectory: url.hasDirectoryPath) }
            save()
        }
    }

    func apply(_ limits: RecentConfig) {
        self.limits = limits
        let expired = Array(folders.dropFirst(limits.folders)) + files.dropFirst(limits.files)
        if !expired.isEmpty { expired.forEach(remove); save() }
    }

    func note(_ url: URL, isDirectory: Bool, workspaceRoot: URL? = nil) {
        let path = url.standardizedFileURL.path, canonical = MarkdownFiles.canonicalPath(of: url)
        if let canonical { for other in folders + files where other != path && (canonicalPaths[other] ?? other) == canonical { remove(other) } }
        insert(path, isDirectory: isDirectory)
        if (isDirectory ? limits.folders : limits.files) > 0 {
            if canonical != path { canonicalPaths[path] = canonical }
            if !isDirectory { workspaceRoots[path] = workspaceRoot?.standardizedFileURL.path }
        }
        save(); system?.noteNewRecentDocumentURL(url)
    }

    private func insert(_ path: String, isDirectory: Bool) {
        remove(path)
        if isDirectory { folders.insert(path, at: 0); if folders.count > limits.folders, let old = folders.last { remove(old) } }
        else { files.insert(path, at: 0); if files.count > limits.files, let old = files.last { remove(old) } }
    }
    private func remove(_ path: String) { folders.removeAll { $0 == path }; files.removeAll { $0 == path }; workspaceRoots.removeValue(forKey: path); canonicalPaths.removeValue(forKey: path) }
    private func save() { defaults.set(["folders": folders, "files": files, "workspaceRoots": workspaceRoots, "canonicalPaths": canonicalPaths], forKey: Self.key) }
    func makeMenu() -> NSMenu { let m = NSMenu(title: "最近打开"); m.delegate = self; menuNeedsUpdate(m); return m }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.supermenu == nil { menu.addItem(withTitle: "", action: nil, keyEquivalent: "").isHidden = true }
        if folders.isEmpty && files.isEmpty { menu.addItem(withTitle: "暂无最近打开的项目", action: nil, keyEquivalent: "").isEnabled = false; return }
        add(folders, to: menu, isDirectory: true)
        if !folders.isEmpty && !files.isEmpty { menu.addItem(.separator()) }
        add(files, to: menu, isDirectory: false); menu.addItem(.separator())
        menu.addItem(withTitle: "清空记录", action: #selector(clear), keyEquivalent: "").target = self
    }

    private func add(_ paths: [String], to menu: NSMenu, isDirectory: Bool) {
        guard !paths.isEmpty else { return }
        menu.addItem(.sectionHeader(title: isDirectory ? "文件夹" : "文件"))
        let icon = sfSymbol(isDirectory ? "folder" : "doc.text")
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: isDirectory)
            let item = menu.addItem(withTitle: url.lastPathComponent, action: #selector(pick(_:)), keyEquivalent: "")
            let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            item.subtitle = parent.count > 48 ? "…" + parent.suffix(47) : parent; item.toolTip = path; item.image = icon; item.representedObject = url; item.target = self
        }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { if shouldRemoveMissing(url) { remove(url.path); save() }; return }
        onOpen?(url, workspaceRoots[url.path].map { URL(fileURLWithPath: $0, isDirectory: true) })
    }
    @objc private func clear() { folders.removeAll(); files.removeAll(); workspaceRoots.removeAll(); canonicalPaths.removeAll(); save(); system?.clearRecentDocuments(nil) }
}
