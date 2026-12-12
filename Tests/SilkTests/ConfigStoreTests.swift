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
}
