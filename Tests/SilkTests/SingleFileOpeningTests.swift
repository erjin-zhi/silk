import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct SingleFileOpeningTests {
    @Test func 显式设置的阅读对照和源码模式优先于单文件默认值() {
        let env = DraftAndLaunchTests.Env(), store = ConfigStore(root: env.dir.url, defaults: env.defaults)
        let file = env.dir.write("notes/a.md", "A")
        for mode in [ViewMode.read, .split, .source] {
            env.dir.write("config.toml", "mode = '\(mode.rawValue)'")
            store.reload()
            let doc = DocumentViewController(store: store, singleFile: true)
            _ = doc.view
            doc.open(file, singleFile: true)
            #expect(doc.mode == mode)
        }
    }

    @Test func 读取单文件失败不自动打开旁边的README() async throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let file = env.dir.write("notes/private.md", "A")
        env.dir.write("notes/README.md", "B")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        app.open(file)
        let window = try #require(app.windows.first)
        for _ in 0..<100 where window.workspace.files.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!window.workspace.files.isEmpty)
        #expect(window.docView.fileURL == nil)
        #expect(env.defaults.array(forKey: AppDelegate.stateKey)?.isEmpty == true)
        #expect(!app.recentItems.makeMenu().items.contains { $0.representedObject is URL })
    }

    @Test func 访达单选优先阅读并收起侧栏_不改偏好也不打断同文件编辑() throws {
        let defaults = ConfigStore.shared.defaults, saved = defaults.string(forKey: "viewMode")
        defaults.set("source", forKey: "viewMode")
        defer { defaults.set(saved, forKey: "viewMode") }
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        env.dir.write("notes/README.md", "同目录还有其他文件")
        let file = env.dir.write("notes/plan.md", "# 计划")
        app.application(NSApplication.shared, open: [file])
        let window = try #require(app.windows.first)
        window.window?.layoutIfNeeded()
        #expect(window.docView.fileURL == file)
        #expect(window.isSingleFile)
        #expect(window.isSidebarCollapsed)
        #expect(window.docView.mode == .read)
        #expect(defaults.string(forKey: "viewMode") == "source")

        window.docView.setMode(.split, remember: false)
        app.open(file, fragment: "计划")
        #expect(app.windows.count == 1)
        #expect(window.docView.mode == .split)
        #expect(window.docView.lastFragment == "计划")
    }

    @Test func 比较时保留原布局_成功后另开单文件_重开目录不新增标签() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/a.md", "A"), b = env.dir.write("notes/b.md", "B")
        let folder = a.deletingLastPathComponent()
        app.open(folder)
        let window = try #require(app.windows.first)
        window.openFile(a)
        window.docView.setMode(.split, remember: false)
        let collapsed = window.isSidebarCollapsed
        window.docView.beginComparing()
        app.open(b)
        #expect(app.windows.count == 1)
        #expect(!window.isSingleFile)
        #expect(window.isSidebarCollapsed == collapsed)
        #expect(window.docView.mode == .split)
        window.docView.finishComparing(.close)

        app.open(b)
        let second = try #require(app.windows.last)
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(window.docView.mode == .split)
        #expect(second.isSingleFile)
        #expect(second.isSidebarCollapsed)
        #expect(second.docView.mode == .read)
        app.open(folder)
        #expect(app.windows.count == 2)
        #expect(!second.isSingleFile)
        #expect(!second.isSidebarCollapsed)
        #expect(second.docView.fileURL == b)
    }

    @Test func 多选文件展开已打开列表_跨工作区跳转沿用原有模式() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/a.md", "A"), b = env.dir.write("notes/b.md", "B")
        let c = env.dir.write("other/c.md", "C")
        app.open(a)
        app.application(NSApplication.shared, open: [a, b])
        let window = try #require(app.windows.first)
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(app.windows.allSatisfy { !$0.isSingleFile && !$0.isSidebarCollapsed })
        #expect(!window.workspace.showsFolder)
        app.open(c, fragment: "标题", presentation: .navigation)
        let other = try #require(app.windows.last)
        #expect(!other.isSingleFile)
        #expect(other.docView.lastFragment == "标题")
        #expect(other.docView.mode == window.docView.mode)
    }

    @Test func 最近文件恢复工作区根目录_退出重开区分单文件和文件夹选中项() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let file = env.dir.write("notes/a/b/c.md", "C"), root = env.dir.url.appending(path: "notes")
        app.recentItems.note(file, isDirectory: false, workspaceRoot: root)
        let menu = app.recentItems.makeMenu()
        let index = try #require(menu.items.firstIndex { ($0.representedObject as? URL)?.path == file.path })
        menu.performActionForItem(at: index)
        let standalone = try #require(app.windows.first)
        #expect(standalone.workspace.root.path == root.path)
        #expect(standalone.isSidebarCollapsed)
        #expect(standalone.docView.mode == .read)
        let selected = env.dir.write("other/file.md", "D")
        app.open(selected.deletingLastPathComponent())
        app.windows.last?.openFile(selected)
        #expect(app.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        app.windows.forEach { $0.window?.close() }

        let restored = env.app()
        defer { restored.windows.forEach { $0.window?.close() } }
        restored.restoreLastSession()
        #expect(restored.windows.map(\.isSingleFile) == [true, false])
        #expect(restored.windows.map { $0.docView.fileURL } == [file, selected])
        #expect(restored.windows.first?.isSidebarCollapsed == true)
        #expect(restored.windows.first?.docView.mode == .read)
    }

    @Test func 已删除的单文件不恢复成整个父目录() {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let sibling = env.dir.write("notes/README.md", "无关的文件")
        let root = sibling.deletingLastPathComponent()
        env.defaults.set([["root": root.path, "file": root.appending(path: "gone.md").path, "singleFile": "1"]], forKey: AppDelegate.stateKey)
        app.restoreLastSession()
        #expect(app.windows.map(\.isDraft) == [true])
    }
}
