import Foundation
import Testing
@testable import Silk

@MainActor
@Suite struct ImageTemplateTests {
    private let builtins = ["雾蓝", "专业汇报", "新途径·汇报", "新途径·卡片", "新途径·通知", "暖笺", "素白"]
    private let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!

    @Test func readsBundledTemplatesInOrderWithoutCreatingConfig() throws {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        let templates = store.config.templates
        #expect(templates.map(\.name) == builtins)
        #expect(templates.compactMap { $0.sticker?.lastPathComponent } == ["xiaoxin-guide.png", "xiaoxin-heart.png"])
        #expect(templates.compactMap { $0.headerSticker?.lastPathComponent } == ["xiaoxin-jump.png"])
        for template in templates {
            for url in [template.sticker, template.headerSticker].compactMap({ $0 }) {
                let data = try ImageTemplate.assetData(url)
                #expect(!data.isEmpty)
            }
        }
    }

    @Test func withoutBuiltinsEvenAFamiliarNameUsesPlainDefaults() throws {
        let dir = TempDir()
        dir.write("config.toml", """
        [image-export]
        builtin-templates = false
        [[image-template]]
        name = "雾蓝"
        [[image-template]]
        name = "周报"
        layout = "report"
        font = "serif"
        font-size = 18
        line-height = 1.75
        padding = 48
        secondary-color = "#A0B0cf"
        accent-color = "#0054FF"
        """)
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config.templates.map(\.name) == ["雾蓝", "周报"])
        let plain = try #require(store.config.templates.first)
        #expect(plain.layout == "plain")
        #expect(plain.decoration == "none")
        #expect(plain.font == "sans")
        #expect(plain.variables.isEmpty)
        let report = try #require(store.config.templates.last)
        #expect(report.layout == "report")
        #expect(report.font == "serif")
        #expect(report.variables == [
            "--text-2": "#A0B0cf", "--accent": "#0054FF", "--font-size": "18px", "--line-height": "1.75", "--padding": "48px",
        ])
    }

    @Test func mergesFieldsKeepsFirstDuplicateAndRestoresBuiltinsWhenRemoved() throws {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        store.reload()
        let original = try #require(store.config.templates.first { $0.name == "新途径·汇报" })
        dir.write("config.toml", """
        [[image-template]]
        name = "新途径·汇报"
        accent-color = "#123456"
        [[image-template]]
        name = "素白"
        enabled = false
        [[image-template]]
        name = "乙"
        [[image-template]]
        name = "新途径·汇报"
        accent-color = "#654321"
        [[image-template]]
        name = "甲"
        """)
        store.reload()
        #expect(store.issues.count == 1)
        #expect(store.config.templates.map(\.name) == Array(builtins.dropLast()) + ["乙", "甲"])
        let custom = try #require(store.config.templates.first { $0.name == original.name })
        #expect(custom.layout == original.layout)
        #expect(custom.sticker == original.sticker)
        var variables = original.variables
        variables["--accent"] = "#123456"
        #expect(custom.variables == variables)
        try FileManager.default.removeItem(at: store.url)
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config.templates.map(\.name) == builtins)
        #expect(store.config.templates.first { $0.name == original.name }?.variables == original.variables)
    }

    @Test func invalidEntriesAreReportedIndividually() throws {
        let dir = TempDir()
        let png = dir.write("ok.png", bytes: Array(pngData))
        dir.write("bad.png", bytes: Array(pngData.prefix(8)))
        dir.write("text.png", "不是图片")
        try FileManager.default.createSymbolicLink(at: dir.url.appending(path: "link.png"), withDestinationURL: png)
        let invalid = [
            "layout = '<html>'", "font = 'custom'", "decoration = 'url(...)'",
            "font-size = 13", "font-size = 25", "line-height = 1.39", "line-height = 2.21",
            "padding = 23", "padding = 81", "padding = '48'",
            "text-color = '#123456; color:red'", "unknown-color = '#123456'",
            "sticker = 'missing.png'", "sticker = 'link.png'", "sticker = 'bad.png'",
            "header-sticker = 'text.png'", "header-sticker = 'missing.png'",
        ]
        let valid = """
        [image-export]
        builtin-templates = false
        [[image-template]]
        name = "下限"
        font-size = 14
        line-height = 1.4
        padding = 24
        [[image-template]]
        name = "上限"
        font-size = 24
        line-height = 2.2
        padding = 80
        """
        let entries = invalid.enumerated().map { index, field in
            "[[image-template]]\nname = '无效\(index)'\n\(field)"
        }
        dir.write("config.toml", ([valid] + entries + ["[[image-template]]\nname = '  '", "[[image-template]]"]).joined(separator: "\n"))
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.config.templates.map(\.name) == ["下限", "上限"])
        #expect(store.issues.count == invalid.count + 2)
        #expect(store.issues.allSatisfy { $0.location.file?.lastPathComponent == "config.toml" })
    }

    @Test func resolvesPathsAndRoundTripsCopiedTemplateInAnotherDirectory() throws {
        let dir = TempDir()
        let footer = dir.write("图.png", bytes: Array(pngData))
        let header = dir.write("顶.png", bytes: Array(pngData))
        let home = FileManager.default.homeDirectoryForCurrentUser
        // 临时目录一般不在用户主目录内，构造通向同一张图的 ~/ 路径。
        let relative = String(repeating: "../", count: home.pathComponents.count - 1) + String(footer.path.dropFirst())
        dir.write("config.toml", """
        [[image-template]]
        name = "新途径·卡片"
        sticker = "图.png"
        header-sticker = "\(header.path)"
        accent-color = "#123456"
        [[image-template]]
        name = '带"引号'
        sticker = "~/\(relative)"
        """)
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.issues.isEmpty)
        let card = try #require(store.config.templates.first { $0.name == "新途径·卡片" })
        let sticker = try #require(card.sticker)
        #expect(sticker.standardizedFileURL.path == footer.standardizedFileURL.path)
        #expect(try ImageTemplate.assetData(sticker) == pngData)
        #expect(card.headerSticker?.standardizedFileURL.path == header.standardizedFileURL.path)
        let quoted = try #require(store.config.templates.first { $0.name == "带\"引号" })
        #expect(quoted.sticker?.standardizedFileURL.path == footer.standardizedFileURL.path)

        let other = TempDir()
        let copy = ConfigStore(root: other.url)
        let copied = card.toml.replacingOccurrences(of: card.name, with: "我的卡片")
        other.write("config.toml", copied + "\n" + quoted.toml)
        copy.reload()
        #expect(copy.issues.isEmpty)
        let clone = try #require(copy.config.templates.first { $0.name == "我的卡片" })
        #expect(clone.layout == card.layout)
        #expect(clone.decoration == card.decoration)
        #expect(clone.font == card.font)
        #expect(clone.sticker?.standardizedFileURL.path == card.sticker?.standardizedFileURL.path)
        #expect(clone.headerSticker?.standardizedFileURL.path == card.headerSticker?.standardizedFileURL.path)
        #expect(clone.variables == card.variables)
        #expect(copy.config.templates.last?.name == quoted.name)
    }
}
