import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct RecentItemsTests {
    private func sidebarMenu(_ controller: WorkspaceWindowController) throws -> NSMenu {
        let sidebar = try #require(controller.contentViewController?.children.first as? SidebarViewController)
        let button = try #require(sidebar.view.subviews.compactMap { $0 as? NSPopUpButton }.first { $0.title == "最近打开" })
        #expect(button.isEnabled && button.pullsDown)
        #expect(controller.window?.toolbar?.items.contains { $0.itemIdentifier.rawValue == "recent" } == false)
        return try #require(button.menu)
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

    @Test func 侧栏收窄仍可打开最近记录_更新菜单不改变按钮标题() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let sidebar = SidebarViewController()
        sidebar.recentItems = app.recentItems
        let view = sidebar.view
        let recent = try #require(view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        let create = try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "新建" })
        let menu = try #require(recent.menu)
        #expect(paths(menu).isEmpty)
        #expect(menu.items.contains { $0.title == "暂无最近打开的项目" && !$0.isEnabled })
        let file = env.dir.write("notes/Plan.md", "A")
        app.recentItems.note(file, isDirectory: false)
        #expect(paths(menu) == [file.path])
        #expect(recent.title == "最近打开")
        for width: CGFloat in [180, 250] {
            view.setFrameSize(NSSize(width: width, height: 500))
            view.layoutSubtreeIfNeeded()
            #expect(!recent.isHidden && recent.frame.width > 72 && recent.frame.height > 20)
            #expect(recent.frame.maxX <= create.frame.minX)
            #expect((create.imagePosition == .imageOnly) == (width == 180))
        }
    }

    @Test func 从最近打开深层文件时恢复原工作区_再打开目录复用同一个窗口() throws {
        let env = DraftAndLaunchTests.Env()
        let root = env.dir.url.appending(path: "notes")
        let file = env.dir.write("notes/a/b/c.md", "C")
        let first = env.app()
        first.open(root)
        let original = try #require(first.windows.first)
        original.openFile(file)
        original.window?.close()

        let second = env.app()
        defer { second.windows.forEach { $0.window?.close() } }
        try pick(file, in: second.recentItems.makeMenu())
        let restored = try #require(second.windows.first)
        #expect(restored.workspace.root.path == root.path)
        #expect(restored.docView.fileURL?.path == file.path)
        second.open(root)
        #expect(second.windows.count == 1)
    }

    @Test func 父子工作区都开着时回到上次浏览文件的窗口() throws {
        let env = DraftAndLaunchTests.Env()
        let file = env.dir.write("notes/sub/c.md", "C")
        let other = env.dir.write("notes/sub/d.md", "D")
        let parent = env.dir.write("notes/README.md", "A")
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.open(parent)
        app.open(file.deletingLastPathComponent())
        let child = try #require(app.windows.last)
        child.openFile(file)
        child.openFile(other)
        try pick(file, in: app.recentItems.makeMenu())
        #expect(app.windows.count == 2)
        #expect(app.windows.first?.docView.fileURL == parent)
        #expect(child.docView.fileURL == file)
    }

    @Test func 同一文件的符号链接和真实路径只保留最后一次打开的路径() throws {
        let env = DraftAndLaunchTests.Env()
        let file = env.dir.write("notes/Plan.md", "A")
        let link = env.dir.url.appending(path: "shortcut.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let first = env.app()
        first.recentItems.note(link, isDirectory: false)
        let second = env.app()
        second.recentItems.note(file, isDirectory: false)
        let menu = second.recentItems.makeMenu()
        #expect(paths(menu) == [file.path])
        let otherCase = env.dir.url.appending(path: "notes/plan.md")
        if FileManager.default.fileExists(atPath: otherCase.path) {
            second.recentItems.note(otherCase, isDirectory: false)
            #expect(paths(menu) == [otherCase.path])
        } else {
            env.dir.write("notes/plan.md", "B")
            second.recentItems.note(otherCase, isDirectory: false)
            #expect(paths(menu) == [otherCase.path, file.path])
        }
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
        #expect(paths(try sidebarMenu(window)) == [folder.path])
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
        let draftMenu = try sidebarMenu(draft)
        #expect(paths(draftMenu) == paths(menu))
        #expect(draftMenu.items.dropFirst().first?.title == "文件夹")
        try pick(folder, in: draftMenu)
        let workspace = try #require(app.windows.first)
        #expect(workspace.workspace.root.path == folder.path)
        let sidebar = try sidebarMenu(workspace)
        try pick(file, in: menu)
        #expect(app.windows.count == 1)
        #expect(workspace.docView.fileURL?.path == file.path)
        #expect(paths(sidebar) == paths(menu))
    }

    @Test func 比较期间被阻止的打开请求不记入历史() throws {
        let env = DraftAndLaunchTests.Env()
        let a = env.dir.write("a.md", "A")
        let b = env.dir.write("b.md", "B")
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.open(a)
        let window = try #require(app.windows.first)
        let menu = try sidebarMenu(window)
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
        let sidebar = try sidebarMenu(#require(second.windows.first))
        #expect(paths(sidebar) == paths(menu))
        try #require(sidebar.items.last?.title == "清空记录")
        sidebar.performActionForItem(at: sidebar.numberOfItems - 1)
        #expect(paths(menu).isEmpty)
        #expect(paths(sidebar).isEmpty)
        #expect(sidebar.items.dropFirst().first?.title == "暂无最近打开的项目")
        #expect(second.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        second.windows.forEach { $0.window?.close() }

        let third = env.app()
        defer { third.windows.forEach { $0.window?.close() } }
        third.restoreLastSession()
        #expect(third.windows.count == 2)
        #expect(paths(third.recentItems.makeMenu()).isEmpty)
    }
}
