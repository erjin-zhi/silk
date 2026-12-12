import Foundation
import Testing
@testable import Silk

@MainActor
@Suite struct ConfigStoreTests {
    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func 默认目录和开发配置隔离() {
        let home = URL(filePath: "/Users/example")
        #expect(ConfigStore.directory(environment: [:], home: home).path == "/Users/example/.config/silk")
        #expect(ConfigStore.directory(environment: ["SILK_PROFILE": "demo"], home: home).path
                == "/Users/example/.config/silk/profiles/demo")
        #expect(ConfigStore.directory(environment: ["XDG_CONFIG_HOME": "/custom"]).path == "/custom/silk")
    }

    @Test func 首次仅读取默认配置_写入的骨架只有注释且权限正确() throws {
        let dir = TempDir()
        let root = dir.url.appending(path: "silk")
        let store = ConfigStore(root: root)
        store.reload()
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(store.config.mode == "last")
        #expect(store.issues.isEmpty)
        let previous = store.config
        try store.ensureConfig()
        #expect(try mode(root) == 0o700)
        #expect(try mode(store.url) == 0o600)
        let parsed = ConfigParser.parse(dir.read("silk/config.toml"))
        #expect(parsed.issues.isEmpty)
        #expect(parsed.tables.count == 1 && parsed.tables.first?.fields.isEmpty == true)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config == previous)
    }

    @Test func 权限过宽自动收紧_重新打开不覆盖原内容() throws {
        let dir = TempDir()
        let original = "mode = 'read'\n"
        let file = dir.write("config.toml", original)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.url.path)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(try mode(file) == 0o600)
        #expect(try mode(dir.url) == 0o700)
        try store.ensureConfig()
        #expect(dir.read("config.toml") == original)
    }

    @Test func 未闭合时启动用默认值_重新载入保留上次成功配置() {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        let broken = "mode = 'read'\neditor-font = \"\"\"未写完"
        dir.write("config.toml", broken)
        store.reload()
        #expect(store.config.mode == "last")
        #expect(store.issues.first?.location.line == 2)
        dir.write("config.toml", "mode = 'split'")
        store.reload()
        #expect(store.config.mode == "split")
        #expect(store.issues.isEmpty)
        dir.write("config.toml", broken)
        store.reload()
        #expect(store.config.mode == "split")
        #expect(store.issues.first?.location.line == 2)
    }

    @Test func 追加保留原始字节_默认配置副本只读() throws {
        let dir = TempDir()
        let original = "\u{FEFF}# 保留原文\r\nmode = 'source'"
        dir.write("config.toml", original)
        let store = ConfigStore(root: dir.url)
        try store.append("[recent]\nfiles = 3")
        #expect(try Data(contentsOf: store.url) == Data((original + "\n\n[recent]\nfiles = 3\n").utf8))
        #expect(store.config.mode == "source")
        #expect(store.issues.isEmpty)
        let copy = try store.defaultCopy()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(try mode(copy) == 0o444)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: ConfigStore.resource("default-config.toml")))
    }

    @Test(arguments: [false, true])
    func 启动时配置目录不存在_首次保存模型和后续原子替换均自动生效(先创建骨架: Bool) async throws {
        // 手动建目录这一组同时覆盖 /private/tmp 在文件创建前后的路径规范化差异。
        let parent = 先创建骨架 ? FileManager.default.temporaryDirectory : URL(filePath: "/private/tmp")
        let dir = parent.appending(component: "silk-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appending(path: ".config/silk")
        let store = ConfigStore(root: root)
        store.start()
        defer { store.stop() }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(store.config.ai.providers.isEmpty)

        @MainActor final class Receipt { var model: String? }
        let receipt = Receipt()
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .silkConfigDidChange, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { receipt.model = store.config.ai.providers.first?.model }
        }
        defer { center.removeObserver(observer) }

        if 先创建骨架 {
            try store.ensureConfig()
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        for model in ["first", "second"] {
            let config = """
            [[ai.provider]]
            name = "测试模型"
            protocol = "openai"
            base-url = "http://localhost:11434/v1"
            model = "\(model)"
            """
            try config.write(to: store.url, atomically: 先创建骨架 || model == "second", encoding: .utf8)
            for _ in 0..<80 where receipt.model != model { try await Task.sleep(for: .milliseconds(50)) }
            try #require(receipt.model == model)
            #expect(store.config.ai.providers.map(\.model) == [model])
            #expect(store.issues.isEmpty)
        }
    }

    @Test func 原子替换文件后收到配置通知() async throws {
        let dir = TempDir()
        dir.write("config.toml", "mode = 'read'")
        let store = ConfigStore(root: dir.url)
        store.start()
        defer { store.stop() }
        #expect(store.config.mode == "read")
        @MainActor final class Receipt { var notified = false }
        let receipt = Receipt()
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .silkConfigDidChange, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { receipt.notified = store.config.mode == "split" }
        }
        defer { center.removeObserver(observer) }
        dir.write("config.toml", "mode = 'split'")
        for _ in 0..<60 where !receipt.notified { try await Task.sleep(for: .milliseconds(50)) }
        #expect(receipt.notified)
    }

    @Test func 引用按定义处目录和深度优先展开_支持主目录与绝对路径() {
        let source = [
            "/cfg/main": "config-file = ['sub/a', '~/c', '/shared/d']\n[[ai.provider]]\nname = '主'",
            "/cfg/sub/a": "config-file = 'b'\n[[ai.provider]]\nname = '甲'",
            "/cfg/sub/b": "[[ai.provider]]\nname = '乙'",
            "/home/demo/c": "[[ai.provider]]\nname = '丙'",
            "/shared/d": "[[ai.provider]]\nname = '丁'",
        ]
        let loaded = ConfigIncludes.load(URL(filePath: "/cfg/main"), home: URL(filePath: "/home/demo"), resolve: { $0 }) { file in
            source[file.path].map { ConfigParser.parse($0, file: file) }
        }
        #expect(loaded.config.issues.isEmpty)
        let names = loaded.config.tables.compactMap { $0.fields["name"]?.value }
        #expect(names == ["主", "甲", "乙", "丙", "丁"].map(ConfigValue.string))
        #expect(loaded.config.tables.first { $0.fields["name"]?.value == .string("乙") }?.location.file?.path == "/cfg/sub/b")
    }

    @Test func 必需和可选文件缺失_表中引用和错误类型都被忽略() {
        let dir = TempDir()
        dir.write("config.toml", "config-file = ['no.toml', '?maybe.toml']\n[recent]\nconfig-file = 'other.toml'\nfiles = 8")
        dir.write("other.toml", "mode = 'read'")
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.config.mode == "last")
        #expect(store.config.recent.files == 8)
        #expect(store.issues.count == 2)
        #expect(store.issues.contains { $0.location.line == 1 && $0.message.contains("no.toml") })
        #expect(store.issues.contains { $0.location.line == 3 && $0.message.contains("顶层") })
        dir.write("config.toml", "config-file = 10")
        store.reload()
        #expect(store.issues.count == 1)
        #expect(store.issues.first?.message.contains("字符串数组") == true)
    }

    @Test func 跨文件相同设置保留首次_问题含相对文件名和行号() {
        let dir = TempDir()
        dir.write("config.toml", "mode = 'read'\nconfig-file = 'sub/extra.toml'\n[link]\nfile = 'finder'")
        dir.write("sub/extra.toml", "# 注释\nmode = 'split'\n[link]\nfile = 'system'\nmarkdown = 'system'")
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.config.mode == "read")
        #expect(store.config.link.file == "finder")
        #expect(store.config.link.markdown == "system")
        let problems = store.issues.map { $0.text(relativeTo: store.url) }
        #expect(problems.count == 2)
        #expect(problems.first?.hasPrefix("sub/extra.toml 第 2 行") == true)
        #expect(problems.last?.hasPrefix("sub/extra.toml 第 4 行") == true)
    }

    @Test func 引用上限三层_识别符号链接循环() throws {
        let dir = TempDir()
        let main = dir.write("config.toml", "config-file = 'a'")
        dir.write("a", "config-file = 'b'")
        dir.write("b", "config-file = 'c'")
        dir.write("c", "config-file = 'd'\nmode = 'split'")
        dir.write("d", "appearance = 'dark'")
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.config.mode == "split")
        #expect(store.config.appearance == "system")
        #expect(store.issues.count == 1)
        #expect(store.issues.first?.message.contains("3 层") == true)
        try FileManager.default.createSymbolicLink(at: dir.url.appending(path: "again"), withDestinationURL: main)
        dir.write("a", "config-file = 'again'\nmode = 'source'")
        store.reload()
        #expect(store.config.mode == "source")
        #expect(store.issues.count == 1)
        #expect(store.issues.first?.message.contains("循环") == true)
    }

    @Test func 引用文件损坏时保留整份上次配置_只收紧配置目录与文件权限() throws {
        let dir = TempDir()
        let secret = dir.write("shared/secret.toml", "mode = 'split'")
        let external = secret.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: external.path)
        let main = dir.write("cfg/config.toml", "config-file = '../shared/secret.toml'\nappearance = 'dark'")
        let store = ConfigStore(root: main.deletingLastPathComponent())
        store.reload()
        #expect(store.config.mode == "split")
        #expect(store.issues.isEmpty)
        #expect(try mode(secret) == 0o600)
        #expect(try mode(external) == 0o755)
        dir.write("cfg/config.toml", "config-file = '../shared/secret.toml'\nappearance = 'light'")
        dir.write("shared/secret.toml", "editor-font = \"\"\"")
        store.reload()
        #expect(store.config.mode == "split")
        #expect(store.config.appearance == "dark")
        #expect(store.issues.first?.location.file?.lastPathComponent == "secret.toml")
        dir.write("cfg/config.toml", "config-file = '../shared'")
        store.reload()
        #expect(store.issues.first?.message.contains("普通文件") == true)
        #expect(try mode(external) == 0o755)
    }

    @Test func 新引用的其他目录文件被原子替换后自动重读() async throws {
        let dir = TempDir()
        let main = dir.write("cfg/config.toml", "mode = 'read'")
        let store = ConfigStore(root: main.deletingLastPathComponent())
        store.start()
        defer { store.stop() }
        dir.write("extras/mode.toml", "mode = 'source'")
        dir.write("cfg/config.toml", "config-file = '../extras/mode.toml'")
        for _ in 0..<60 where store.config.mode != "source" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(store.config.mode == "source")
        dir.write("extras/mode.toml", "mode = 'split'")
        for _ in 0..<60 where store.config.mode != "split" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(store.config.mode == "split")
    }
}

extension ConfigStoreTests {
    @Test func 引用模板使用定义处的相对路径() throws {
        let dir = TempDir()
        dir.write("config.toml", "config-file = 'templates/custom.toml'")
        dir.write("templates/custom.toml", "[[image-template]]\nname = '贴纸'\nsticker = 'guide.png'")
        let target = dir.url.appending(path: "templates/guide.png")
        try FileManager.default.copyItem(at: ConfigStore.resource("xiaoxin-guide.png"), to: target)
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config.templates.last?.sticker?.path == target.path)
    }
}

extension ConfigStoreTests {
    @Test func 任意段拆分与主文件效果一致且不展开目录或通配符() throws {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        let templates = """
        [[image-template]]
        name = "部门周报"
        layout = "report"
        accent-color = "#15675C"
        sticker = "logo.png"
        [[image-template]]
        name = "新途径·汇报"
        accent-color = "#15675C"
        """
        let ai = """
        [ai]
        default-provider = "演示"
        [[ai.action]]
        name = "提炼结论"
        prompt = "只列结论。"
        [[ai.style]]
        name = "周报"
        prompt = "按项目分段。"
        """
        let secrets = """
        [[ai.provider]]
        name = "演示"
        protocol = "openai"
        base-url = "https://example.org/v1"
        model = "demo"
        api-key = "env:SILK_TEST_KEY"
        """
        try FileManager.default.copyItem(at: ConfigStore.resource("xiaoxin-guide.png"),
                                         to: dir.url.appending(path: "logo.png"))
        dir.write("config.toml", ["mode = 'split'", templates, ai, secrets].joined(separator: "\n"))
        store.reload()
        #expect(store.issues.isEmpty)
        let inline = store.config
        dir.write("config.toml", "config-file = ['?templates.toml', '?ai.toml', 'secrets.toml']\nmode = 'split'")
        dir.write("templates.toml", templates)
        dir.write("ai.toml", ai)
        dir.write("secrets.toml", secrets)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config == inline)
        #expect(store.config.templates.last?.name == "部门周报")
        #expect(store.config.ai.actions.last?.name == "提炼结论")
        #expect(store.config.ai.styles.last?.name == "周报")
        #expect(store.config.ai.providers.first?.name == "演示")

        dir.write("templates/sub.toml", "mode = 'source'")
        dir.write("config.toml", "config-file = ['templates/', 'templates/*.toml']")
        store.reload()
        #expect(store.config.mode == "last")
        #expect(store.issues.count == 2)
        #expect(store.issues.contains { $0.message.contains("通配符") })
    }
}
