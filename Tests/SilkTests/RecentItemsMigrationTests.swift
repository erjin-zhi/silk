import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct RecentItemsMigrationTests {
    init() { _ = NSApplication.shared }

    /// 清空时故意保留系统数据，验证下次启动不会重新导入。
    private final class SystemRecents: SystemRecentDocuments {
        var recentDocumentURLs: [URL] = []
        var cleared = false
        func noteNewRecentDocumentURL(_ url: URL) {}
        func clearRecentDocuments(_ sender: Any?) { cleared = true }
    }

    private func entries(_ app: AppDelegate) -> [URL] {
        app.recentItems.makeMenu().items.compactMap { $0.representedObject as? URL }
    }

    private func pick(_ url: URL, in app: AppDelegate) throws {
        let menu = app.recentItems.makeMenu()
        let index = try #require(menu.items.firstIndex { ($0.representedObject as? URL)?.path == url.path })
        menu.performActionForItem(at: index)
    }

    @Test func 首次升级按原顺序导入本地项目_清空后不再导入() throws {
        let env = DraftAndLaunchTests.Env()
        let a = env.dir.write("notes/a.md", "A")
        let b = env.dir.write("notes/b.md", "B")
        let folder = a.deletingLastPathComponent()
        let system = SystemRecents()
        system.recentDocumentURLs = [b, folder, URL(string: "https://example.org/")!, a, b]
        func launch() -> AppDelegate {
            AppDelegate(defaults: env.defaults, drafts: env.drafts, systemRecents: system)
        }
        let app = launch()
        #expect(entries(app) == [folder, b, a])
        #expect(entries(env.app()) == [folder, b, a])
        let menu = app.recentItems.makeMenu()
        let clear = try #require(menu.items.firstIndex { $0.title == "清空记录" })
        menu.performActionForItem(at: clear)
        #expect(system.cleared)
        #expect(entries(launch()).isEmpty)
    }

    @Test func 系统目录地址缺少尾斜杠_点选后按实际类型打开并归入文件夹() throws {
        let env = DraftAndLaunchTests.Env()
        let folder = env.dir.write("notes/a.md", "A").deletingLastPathComponent()
        let system = SystemRecents()
        let url = URL(fileURLWithPath: folder.path, isDirectory: false)
        try #require(!url.hasDirectoryPath)
        system.recentDocumentURLs = [url]
        let app = AppDelegate(defaults: env.defaults, drafts: env.drafts, systemRecents: system)
        defer { app.windows.forEach { $0.window?.close() } }
        app.recentItems.shouldRemoveMissing = { _ in
            Issue.record("实际存在的文件夹不应提示找不到")
            return false
        }
        try pick(url, in: app)
        #expect(app.windows.first?.workspace.root.path == folder.path)
        #expect(entries(env.app()) == [folder])
    }

    @Test func 项目失效后可以保留或移除_不影响其他记录() throws {
        let env = DraftAndLaunchTests.Env()
        let keep = env.dir.write("keep.md", "A")
        let missing = env.dir.write("moved.md", "B")
        let app = env.app()
        app.recentItems.note(keep, isDirectory: false)
        app.recentItems.note(missing, isDirectory: false)
        try FileManager.default.removeItem(at: missing)
        var prompts: [URL] = []
        app.recentItems.shouldRemoveMissing = { url in
            prompts.append(url)
            return prompts.count == 2
        }
        try pick(missing, in: app)
        #expect(entries(env.app()) == [missing, keep])
        try pick(missing, in: app)
        #expect(prompts == [missing, missing])
        #expect(app.windows.isEmpty)
        #expect(entries(app) == [keep])
        #expect(entries(env.app()) == [keep])
    }

    @Test func 旧版只有路径的记录可用_原目录变成文件后按文件打开() throws {
        let env = DraftAndLaunchTests.Env()
        let file = env.dir.write("notes/a.md", "A")
        let other = env.dir.write("other/b.md", "B")
        env.defaults.set(["folders": [file.path], "files": [other.path]], forKey: "recentItems")
        let app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.recentItems.shouldRemoveMissing = { _ in
            Issue.record("实际存在的文件不应提示找不到")
            return false
        }
        try pick(other, in: app)
        #expect(app.windows.first?.workspace.root.path == other.deletingLastPathComponent().path)
        try pick(file, in: app)
        #expect(app.windows.last?.docView.fileURL == file)
        #expect(entries(env.app()) == [file, other])
    }
}
