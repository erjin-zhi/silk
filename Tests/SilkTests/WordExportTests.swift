import AppKit
import Foundation
import Testing
import WebKit
@testable import Silk

@MainActor
@Suite(.serialized) struct WordExportTests {
    // MARK: 工具

    private func run(_ path: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "WordExportTests", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
        }
        return data
    }

    private func unzip(_ data: Data, name: String) throws -> [String: Data] {
        let dir = TempDir()
        let file = dir.url.appending(path: name)
        try data.write(to: file)
        let output = dir.url.appending(path: "out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = try run("/usr/bin/tar", ["-xf", file.path, "-C", output.path])
        var entries: [String: Data] = [:]
        let base = output.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(at: output, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let entry as URL in enumerator {
            guard try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let relative = String(entry.standardizedFileURL.path.dropFirst(base.count + 1))
            entries[relative] = try Data(contentsOf: entry)
        }
        return entries
    }

    private func text(_ entries: [String: Data], _ name: String) throws -> String {
        String(decoding: try #require(entries[name]), as: UTF8.self)
    }

    private func load(_ source: String) async throws -> PreviewController {
        _ = NSApplication.shared
        let preview = PreviewController()
        preview.webView.frame = NSRect(x: 0, y: 0, width: 760, height: 560)
        preview.setDocument(source, base: FileManager.default.temporaryDirectory)
        for _ in 0..<600 where !preview.ready { try await Task.sleep(for: .milliseconds(20)) }
        try #require(preview.ready)
        return preview
    }

    private func payload(_ preview: PreviewController) async throws -> WordExport.Payload {
        try await withCheckedThrowingContinuation { continuation in
            preview.exportWord { continuation.resume(with: $0) }
        }
    }

    // MARK: 基础结构

    @Test func buildsValidDocxWithNativeFormats() async throws {
        let json = #"""
        {"html":"<p>占位</p>","model":{"title":"测试文档","blocks":[
          {"k":"h","level":1,"runs":[{"t":"一级标题"}],"id":"yiji"},
          {"k":"h","level":2,"runs":[{"t":"二级标题"}],"id":"erji"},
          {"k":"p","runs":[{"t":"粗体","b":true},{"t":"斜体","i":true},{"t":"删除","s":true},{"t":"行内码","code":true},{"t":"高亮","mark":true},{"t":"官网","link":"https://www.apple.com"}]},
          {"k":"p","runs":[{"t":"跳到二级","link":"#erji"}]},
          {"k":"list","ordered":true,"start":3,"items":[{"blocks":[{"k":"p","runs":[{"t":"甲"}]}]},{"blocks":[{"k":"p","runs":[{"t":"乙"}]}]}]},
          {"k":"list","ordered":false,"start":1,"items":[{"checked":true,"blocks":[{"k":"p","runs":[{"t":"做完"}]}]},{"checked":false,"blocks":[{"k":"p","runs":[{"t":"没做"}]}]}]},
          {"k":"table","rows":[
            {"cells":[{"header":true,"align":"center","blocks":[{"k":"p","runs":[{"t":"名称"}]}]},{"header":true,"blocks":[{"k":"p","runs":[{"t":"数量"}]}]}]},
            {"cells":[{"align":"center","blocks":[{"k":"p","runs":[{"t":"苹果"}]}]},{"blocks":[{"k":"p","runs":[{"t":"2"}]}]}]}]},
          {"k":"code","label":"Swift","runs":[{"t":"let x = 1\n","color":"CF222E"}]},
          {"k":"image","src":"data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSI0MCIgaGVpZ2h0PSIzMCI+PHJlY3Qgd2lkdGg9IjQwIiBoZWlnaHQ9IjMwIiBmaWxsPSJyZWQiLz48L3N2Zz4=","alt":"红色方块"},
          {"k":"quote","blocks":[{"k":"p","runs":[{"t":"引用一句"}]}]},
          {"k":"callout","kind":"tip","title":[{"t":"提示"}],"blocks":[{"k":"p","runs":[{"t":"提示正文"}]}]},
          {"k":"rule"}
        ]}}
        """#
        let payload = try JSONDecoder().decode(WordExport.Payload.self, from: Data(json.utf8))
        let data = try await WordExport.data(for: payload, base: nil)
        let entries = try unzip(data, name: "formats.docx")

        // 所有 XML 部件必须能被解析，否则 Word 会提示修复。
        for (name, part) in entries where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            _ = try XMLDocument(data: part, options: [])
        }
        let document = try text(entries, "word/document.xml")
        #expect(document.contains("<w:pStyle w:val=\"Heading1\"/>"))
        #expect(document.contains("<w:pStyle w:val=\"Heading2\"/>"))
        #expect(document.contains("<w:b/>"))
        #expect(document.contains("<w:i/>"))
        #expect(document.contains("<w:strike/>"))
        #expect(document.contains("<w:highlight w:val=\"yellow\"/>"))
        #expect(document.contains("w:fill=\"F2F2F2\""))
        #expect(document.contains("<w:hyperlink r:id="))
        #expect(document.contains("<w:hyperlink w:anchor="))
        #expect(document.contains("<w:numPr>"))
        #expect(document.contains("<w:tblHeader/>"))
        #expect(document.contains("☑"))
        #expect(document.contains("☐"))
        #expect(document.contains("<w:pStyle w:val=\"Quote\"/>"))
        #expect(document.contains("提示正文"))
        #expect(document.contains("<w:br/>"))
        #expect(document.contains("<w:drawing>"))
        #expect(document.contains("descr=\"红色方块\""))
        #expect(entries.keys.contains { $0.hasPrefix("word/media/") && $0.hasSuffix(".png") })

        // 编号从 3 开始。
        let numbering = try text(entries, "word/numbering.xml")
        #expect(numbering.contains("<w:startOverride w:val=\"3\"/>"))

        // 系统工具能识别并读出文字。
        let dir = TempDir()
        let file = dir.url.appending(path: "formats.docx")
        try data.write(to: file)
        let plain = String(decoding: try run("/usr/bin/textutil", ["-convert", "txt", "-stdout", file.path]), as: UTF8.self)
        for word in ["一级标题", "粗体", "苹果", "引用一句", "提示正文"] { #expect(plain.contains(word), "textutil 没读出 \(word)") }
    }

    // MARK: 完整 Markdown

    @Test func fullMarkdownShowcaseKeepsEveryFeature() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "fixtures/showcase.md")
        let source = try String(contentsOf: fixture, encoding: .utf8)
        let preview = try await load(source)
        let model = try await payload(preview)
        #expect(!model.model.blocks.isEmpty)
        let data = try await WordExport.data(for: model, base: nil)
        let entries = try unzip(data, name: "showcase.docx")

        let document = try text(entries, "word/document.xml")
        #expect(document.contains("Silk 格式样例"))
        #expect(document.contains("Heading1"))
        #expect(document.contains("Heading2"))
        #expect(document.contains("<w:tbl>"))
        #expect(document.contains("w:fill=\"F2F2F2\""))
        // 标题之间的内部链接（双链）与外部链接都保留。
        #expect(document.contains("<w:hyperlink"))
        // 脚注变成真正的 Word 脚注。
        #expect(document.contains("<w:footnoteReference"))
        let footnotes = try text(entries, "word/footnotes.xml")
        #expect(footnotes.contains("脚注内容在文末"))
        // 公式与 Mermaid 图导出为内嵌图片。
        let media = entries.keys.filter { $0.hasPrefix("word/media/") }
        #expect(media.count >= 4, "公式 3 个 + Mermaid 1 个应各有图片，实际 \(media.count)")
        let rels = try text(entries, "word/_rels/document.xml.rels")
        #expect(rels.contains("relationships/image"))
        #expect(rels.contains("TargetMode=\"External\""))

        // Word 的 zip 必须完整。
        let dir = TempDir()
        let file = dir.url.appending(path: "showcase.docx")
        try data.write(to: file)
        _ = try run("/usr/bin/unzip", ["-t", file.path])
        let plain = String(decoding: try run("/usr/bin/textutil", ["-convert", "txt", "-stdout", file.path]), as: UTF8.self)
        #expect(plain.contains("Mermaid") || plain.contains("AI 生成 Markdown"))
        #expect(!plain.contains("<w:"), "正文里不应该漏出 XML")
    }

    @Test func softLineBreaksBecomeSingleBreak() async throws {
        let preview = try await load("第一行\n第二行\n\n第三段")
        let model = try await payload(preview)
        let runs = model.model.blocks.first?.runs ?? []
        #expect(runs.filter { $0.br == true }.count == 1)
        #expect(!runs.contains { ($0.t ?? "").contains("\n") })
        let data = try await WordExport.data(for: model, base: nil)
        let document = try text(try unzip(data, name: "breaks.docx"), "word/document.xml")
        #expect(document.components(separatedBy: "<w:br/>").count - 1 == 1)
    }

    @Test func emptyDocumentIsRejected() async throws {
        let payload = try JSONDecoder().decode(WordExport.Payload.self, from: Data(#"{"html":"","model":{"title":"","blocks":[]}}"#.utf8))
        await #expect(throws: WordExport.Failure.self) {
            _ = try await WordExport.data(for: payload, base: nil)
        }
    }
}
