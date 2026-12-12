import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct SilkConfigTests {
    @Test func 默认配置与常量一致() throws {
        let url = ConfigStore.resource("default-config.toml")
        let builtin = ConfigParser.parse(try String(contentsOf: url, encoding: .utf8), file: url)
        var issues = builtin.issues
        var config = SilkConfig.load(builtins: builtin, user: ParsedConfig(), issues: &issues)
        #expect(!builtin.fatal)
        #expect(issues.isEmpty)
        #expect(config.templates.count == 7)
        config.templates = []
        config.ai = AIConfig()
        #expect(config == SilkConfig())
        #expect(builtin.tables.filter { !$0.array }.reduce(0) { $0 + $1.fields.count } == 16)
    }

    @Test func 单项错误回退并指出位置() {
        let user = ConfigParser.parse("""
        mode = 'edit'
        zoom = 1.34
        editor-font-size = 29
        editor-font = 'NoSuchSilkFont123'
        editor-fontsize = 17
        appearance = 'dark'
        [recent]
        files = 3
        folders = -1
        [link]
        browser = 'NoSuchSilkBrowser123'
        [image-export]
        format = 1
        builtin-templates = false
        [keybind]
        quick-open = "ctrl+a"
        """)
        var issues = user.issues
        let result = SilkConfig.load(builtins: ParsedConfig(), user: user, issues: &issues)
        #expect(result.mode == "last")
        #expect(result.appearance == "dark")
        #expect(result.zoom == 1.35)
        #expect(result.editorFontSize == 15 && result.editorFont.isEmpty)
        #expect(result.recent == RecentConfig(folders: 5, files: 3))
        #expect(result.link.browser == nil)
        #expect(result.imageExport == ImageExportConfig(builtinTemplates: false))
        #expect(issues.map(\.location.line).sorted() == [1, 2, 3, 4, 5, 9, 11, 13, 15])
        #expect(issues.contains { $0.message == "未知配置项 editor-fontsize" })
        #expect(issues.last?.message.contains("之后的版本支持") == true)
    }

    @Test func 配置菜单() {
        _ = NSApplication.shared
        let app = MainMenu.make(recentMenu: NSMenu()).items.first?.submenu
        #expect(app?.item(withTitle: "打开配置文件")?.keyEquivalent == ",")
        #expect(app?.item(withTitle: "重新载入配置")?.keyEquivalent == "<")
        #expect(app?.item(withTitle: "查看默认配置") != nil)
        #expect(app?.item(withTitle: "配置问题…")?.isHidden == true)
    }
}

extension SilkConfigTests {
    @Test func 链接按目标类型分别打开() {
        let markdown = URL(filePath: "/tmp/文档.md")
        let image = URL(filePath: "/tmp/照片.png")
        let web = URL(string: "https://example.org")!
        let app = URL(filePath: "/Applications/Safari.app")
        #expect(LinkConfig().destination(for: markdown) == .silk)
        #expect(LinkConfig().destination(for: image) == .system)
        #expect(LinkConfig().destination(for: web) == .system)
        let custom = LinkConfig(markdown: "system", file: "finder", browser: app)
        #expect(custom.destination(for: markdown) == .system)
        #expect(custom.destination(for: image) == .finder)
        #expect(custom.destination(for: web) == .browser(app))
        #expect(custom.destination(for: URL(string: "mailto:user@example.org")!) == .system)
    }

    @Test func 最近文件立即截短且可隐藏分组() {
        let env = DraftAndLaunchTests.Env()
        let recent = env.app().recentItems
        recent.note(env.dir.url, isDirectory: true)
        for i in 1...6 { recent.note(env.dir.write("\(i).md", "内容"), isDirectory: false) }
        recent.apply(RecentConfig(folders: 0, files: 3))
        recent.note(env.dir.url, isDirectory: true)
        let menu = env.app().recentItems.makeMenu()
        #expect(menu.items.compactMap { ($0.representedObject as? URL)?.lastPathComponent } == ["6.md", "5.md", "4.md"])
    }
}
