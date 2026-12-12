import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct RecentItemsTests {
    private func toolbarMenu(_ controller: WorkspaceWindowController) throws -> NSMenu {
        let item = controller.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "recent" }
        return try #require(item as? NSMenuToolbarItem).menu
    }

    private func paths(_ menu: NSMenu) -> [String] {
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.compactMap { ($0.representedObject as? URL)?.path }
    }

    private func pick(_ url: URL, in menu: NSMenu) throws {
        menu.delegate?.menuNeedsUpdate?(menu)
        let index = try #require(menu.items.firstIndex { ($0.representedObject as? URL)?.path == url.path })
        menu.performActionForItem(at: index)
    }

    @Test func 文件夹与文件分别限量_再次打开置顶_同名文件显示各自的路径() throws {
        let env = DraftAndLaunchTests.Env()
        let recent = env.app().recentItems
        let files = (1...12).map { env.dir.write("项目\($0)/README.md", "#") }
        let folders = files.map { $0.deletingLastPathComponent() }
        for (folder, file) in zip(folders, files) {
            recent.note(folder, isDirectory: true)
            recent.note(file, isDirectory: false)
        }
        recent.note(files[2], isDirectory: false)
        let restored = env.app()
        let menu = restored.recentItems.makeMenu()
        let expected = Array(folders.reversed().prefix(5)) + [files[2]] + Array(files.reversed().prefix(9))
        #expect(paths(menu) == expected.map(\.path))
        #expect(menu.items.filter(\.isSectionHeader).map(\.title) == ["文件夹", "文件"])
        let items = menu.items.filter { $0.title == "README.md" }
        #expect(items.first?.subtitle?.hasSuffix("项目3") == true)
        #expect(items.last?.subtitle?.hasSuffix("项目4") == true)
        #expect(items.first?.toolTip == files[2].path)
    }

    @Test func 打开目录后自动预览的README不占用最近文件() async throws {
        let env = DraftAndLaunchTests.Env()
        let file = env.dir.write("notes/README.md", "A")
        let folder = file.deletingLastPathComponent()
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.open(folder)
        let window = try #require(app.windows.first)
        for _ in 0..<100 where window.docView.fileURL == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.docView.fileURL?.path == file.path)
        #expect(paths(try toolbarMenu(window)) == [folder.path])
    }

    @Test func 关窗后从草稿重开目录_再从文件菜单打开文件复用窗口() throws {
        let env = DraftAndLaunchTests.Env()
        let file = env.dir.write("notes/a.md", "A")
        let folder = file.deletingLastPathComponent()
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.open(folder)
        let main = MainMenu.make(recentMenu: app.recentItems.makeMenu())
        let menu = try #require(main.item(withTitle: "文件")?.submenu?.item(withTitle: "最近打开")?.submenu)
        app.open(file)
        app.windows.forEach { $0.window?.close() }
        #expect(app.windows.isEmpty)
        #expect(Set(paths(menu)) == Set([folder.path, file.path]))

        app.newDraft(nil)
        let draft = try #require(app.windows.first)
        let draftMenu = try toolbarMenu(draft)
        #expect(paths(draftMenu) == paths(menu))
        #expect(draftMenu.items.dropFirst().first?.title == "文件夹")
        try pick(folder, in: draftMenu)
        let workspace = try #require(app.windows.first)
        #expect(workspace.workspace.root.path == folder.path)
        let toolbar = try toolbarMenu(workspace)
        try pick(file, in: menu)
        #expect(app.windows.count == 1)
        #expect(workspace.docView.fileURL?.path == file.path)
        #expect(paths(toolbar) == paths(menu))
    }

    @Test func 比较期间被阻止的打开请求不记入历史() throws {
        let env = DraftAndLaunchTests.Env()
        let a = env.dir.write("a.md", "A")
        let b = env.dir.write("b.md", "B")
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.open(a)
        let window = try #require(app.windows.first)
        let menu = try toolbarMenu(window)
        window.docView.beginComparing()
        app.open(b)
        #expect(window.docView.fileURL?.path == a.path)
        #expect(paths(menu) == [a.path])
        window.docView.finishComparing(.close)
        window.openFile(b)
        #expect(paths(menu) == [b.path, a.path])
    }

    @Test func 退出恢复不重排历史_清空后恢复窗口也不回填() throws {
        let env = DraftAndLaunchTests.Env()
        let a = env.dir.write("one/a.md", "A")
        let b = env.dir.write("two/b.md", "B")
        let first = env.app()
        first.open(a)
        first.open(b)
        first.open(a)  // 历史顺序与逐个恢复窗口产生的顺序相反。
        #expect(first.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        first.windows.forEach { $0.window?.close() }

        let second = env.app()
        defer { second.windows.forEach { $0.window?.close() } }
        second.restoreLastSession()
        let menu = second.recentItems.makeMenu()
        #expect(paths(menu) == [a.path, b.path])
        let toolbar = try toolbarMenu(#require(second.windows.first))
        #expect(paths(toolbar) == paths(menu))
        try #require(toolbar.items.last?.title == "清空记录")
        toolbar.performActionForItem(at: toolbar.numberOfItems - 1)
        #expect(paths(menu).isEmpty)
        #expect(paths(toolbar).isEmpty)
        #expect(toolbar.items.dropFirst().first?.title == "暂无最近打开的项目")
        #expect(second.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        second.windows.forEach { $0.window?.close() }

        let third = env.app()
        defer { third.windows.forEach { $0.window?.close() } }
        third.restoreLastSession()
        #expect(third.windows.count == 2)
        #expect(paths(third.recentItems.makeMenu()).isEmpty)
    }
}
