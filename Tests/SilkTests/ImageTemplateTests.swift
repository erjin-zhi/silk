import Foundation
import Testing
@testable import Silk

@Suite struct ImageTemplateTests {
    private func library(in dir: TempDir) -> ImageTemplateLibrary {
        ImageTemplateLibrary(bundled: dir.url.appending(path: "built"), directory: dir.url.appending(path: "mine"))
    }

    @Test func readsDefaultsWithoutCreatingThePersonalFolder() throws {
        let dir = TempDir()
        dir.write("built/simple.json", #"{"id":"simple","name":"基础"}"#)
        let library = library(in: dir)
        let result = library.load()
        #expect(result.issues.isEmpty)
        let template = try #require(result.templates.first)
        #expect(template.layout == "plain")
        #expect(template.decoration == "none")
        #expect(template.font == "sans")
        #expect(template.variables.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: library.directory.path))
    }

    @Test func switchesBackToBuiltInAfterRemovingAnOverride() throws {
        let dir = TempDir()
        let library = library(in: dir)
        dir.write("built/report.json", #"{"id":"report","name":"汇报","order":10}"#)
        dir.write("built/plain.json", #"{"id":"plain","name":"素白"}"#)
        dir.write("mine/z.json", #"{"id":"report","name":"重复"}"#)
        dir.write("mine/nested/hidden.json", #"{"id":"nested","name":"子目录"}"#)
        let custom = dir.write("mine/custom.JSON", ##"""
        {"id":"report","name":"周报","order":200,"layout":"report","font":"serif",
         "fontSize":18,"lineHeight":1.75,"padding":48,"colors":{"secondary":"#A0B0cf","accent":"#0054FF"}}
        """##)
        let result = library.load()
        #expect(result.issues.count == 1)
        #expect(result.issues.first?.contains("z.json") == true)
        #expect(result.templates.map(\.name) == ["素白", "周报"])
        let report = try #require(result.templates.last)
        #expect(report.layout == "report")
        #expect(report.font == "serif")
        #expect(report.variables == [
            "--text-2": "#A0B0cf", "--accent": "#0054FF", "--font-size": "18px", "--line-height": "1.75", "--padding": "48px",
        ])
        try FileManager.default.removeItem(at: custom)
        try FileManager.default.removeItem(at: dir.url.appending(path: "mine/z.json"))
        #expect(library.load().templates.map(\.name) == ["汇报", "素白"])
    }

    @Test func invalidFilesAreReportedIndividually() throws {
        let dir = TempDir()
        dir.write("built/simple.json", #"{"id":"simple","name":"基础"}"#)
        dir.write("mine/broken.json", "{")
        let invalid = [
            #""layout":"<html>""#, #""font":"custom""#, #""decoration":"url(...)""#,
            #""fontSize":99"#, #""lineHeight":0"#, #""padding":-1"#,
            ##""colors":{"text":"#123456; color:red"}"##, ##""colors":{"bad":"#123456"}"##,
            #""sticker":"../file.png""#, #""sticker":"a\\file.png""#, #""sticker":".png""#,
            #""sticker":"missing.png""#, #""sticker":"link.png""#, #""sticker":"bad.png""#,
            #""headerSticker":"../file.png""#, #""headerSticker":"missing.png""#,
        ]
        for (i, field) in invalid.enumerated() {
            dir.write("mine/test-\(i).json", #"{"id":"id\#(i)","name":"无效",\#(field)}"#)
        }
        let png = dir.write("built/ok.png", bytes: Array(pngData))
        dir.write("mine/bad.png", bytes: Array(pngData.prefix(8)))
        try FileManager.default.createSymbolicLink(at: dir.url.appending(path: "mine/link.png"), withDestinationURL: png)
        let result = library(in: dir).load()
        #expect(result.templates.map(\.id) == ["simple"])
        #expect(result.issues.count == invalid.count + 1)
        #expect(result.issues.allSatisfy { $0.contains(".json") })
    }

    private let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!

    @Test func copiesIncludeAnIndependentStickerAndNeverOverwriteFiles() throws {
        let dir = TempDir()
        let library = library(in: dir)
        dir.write("built/card.json", #"""
        {"id":"card","name":"卡片","layout":"card","decoration":"band","sticker":"图.png","headerSticker":"顶.png"}
        """#)
        dir.write("built/图.png", bytes: Array(pngData))
        dir.write("built/顶.png", bytes: Array(pngData))
        dir.write("mine/card-copy.png", "保留")
        let original = try #require(library.load().templates.first)
        let first = try library.makeCopy(of: original)
        let second = try library.makeCopy(of: original)
        #expect(first != second)
        #expect(dir.read("mine/card-copy.png") == "保留")
        let result = library.load()
        #expect(result.issues.isEmpty)
        #expect(Set(result.templates.map(\.name)).count == 3)
        let copy = try #require(result.templates.first { $0.id == first.deletingPathExtension().lastPathComponent })
        #expect(copy.layout == "card")
        #expect(copy.decoration == "band")
        #expect(copy.headerSticker == copy.id + "-header.png")
        #expect(copy.directory.path == library.directory.path)
        let file = try #require(copy.sticker)
        #expect(try ImageTemplateLibrary.assetData(file, in: copy.directory) == pngData)
        let json = try String(contentsOf: first, encoding: .utf8)
        #expect(!json.contains(dir.url.path))
    }
}
