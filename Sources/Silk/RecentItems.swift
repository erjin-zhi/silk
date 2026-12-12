import AppKit

/// 文件菜单和各窗口的工具栏共用。文件夹单独计数，浏览许多文件后仍能找回工作区。
@MainActor
final class RecentItems: NSObject, NSMenuDelegate {
    private let defaults: UserDefaults
    private let system: NSDocumentController?
    private static let key = "recentItems"
    private var folders: [String] = []
    private var files: [String] = []
    var onOpen: ((URL) -> Void)?

    init(defaults: UserDefaults, system: NSDocumentController?) {
        self.defaults = defaults
        self.system = system
        super.init()
        if let saved = defaults.dictionary(forKey: Self.key) as? [String: [String]] {
            folders = saved["folders"] ?? []
            files = saved["files"] ?? []
        } else if let system {
            // 首次升级时沿用系统里已有的最近项目。清空后会存下空列表，不再导入。
            for url in system.recentDocumentURLs.reversed() where url.isFileURL {
                insert(url.standardizedFileURL.path, isDirectory: url.hasDirectoryPath)
            }
            save()
        }
    }

    func note(_ url: URL, isDirectory: Bool) {
        insert(url.standardizedFileURL.path, isDirectory: isDirectory)
        save()
        system?.noteNewRecentDocumentURL(url)
    }

    private func insert(_ path: String, isDirectory: Bool) {
        remove(path)
        if isDirectory {
            folders.insert(path, at: 0)
            if folders.count > 5 { folders.removeLast() }
        } else {
            files.insert(path, at: 0)
            if files.count > 10 { files.removeLast() }
        }
    }

    private func remove(_ path: String) {
        folders.removeAll { $0 == path }
        files.removeAll { $0 == path }
    }

    private func save() {
        defaults.set(["folders": folders, "files": files], forKey: Self.key)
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
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue == url.hasDirectoryPath else {
            let alert = NSAlert()
            alert.messageText = "找不到「\(url.lastPathComponent)」"
            alert.informativeText = "项目可能已移动、删除，或所在磁盘尚未连接。\n\(url.path)"
            alert.addButton(withTitle: "保留记录")
            alert.addButton(withTitle: "移除记录")
            if alert.runModal() == .alertSecondButtonReturn {
                remove(url.path)
                save()
            }
            return
        }
        onOpen?(url)
    }

    @objc private func clear() {
        folders.removeAll()
        files.removeAll()
        save()
        system?.clearRecentDocuments(nil)
    }
}
