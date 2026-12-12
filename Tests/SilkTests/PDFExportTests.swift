import PDFKit
import Testing
@testable import Silk

@MainActor
@Suite(.serialized) struct PDFExportTests {
    private func template(_ name: String) throws -> ImageTemplate {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        store.reload()
        #expect(store.issues.isEmpty)
        return try #require(store.config.templates.first { $0.name == name })
    }

    private func document(_ body: String) -> String {
        HTMLExport.document(.init(html: body, title: "", math: false), fallbackTitle: "未命名")
    }

    @Test func longPDFKeepsLayoutSizeAndSearchableText() async throws {
        let html = document("<div class='blk'><p>SilkVector</p></div>")
        let result = try await ImageExport.layoutPDF(html: html, template: template("雾蓝"))
        let pdf = try #require(PDFDocument(data: result.data))
        #expect(pdf.pageCount == 1)
        let page = try #require(pdf.page(at: 0))
        #expect(page.bounds(for: .mediaBox).size == CGSize(width: 720, height: result.height))
        #expect(pdf.string?.contains("SilkVector") == true)
        #expect(pdf.findString("SilkVector", withOptions: []).first?.string == "SilkVector")
    }

    @Test func longPDFLimitIncludesTemplatePadding() async throws {
        // 素白模板上下各留 50pt，正文 14300pt 时恰好一页。
        let plain = try template("素白")
        let html = document("<div style='height:14300px'>Silk</div>")
        let result = try await ImageExport.layoutPDF(html: html, template: plain)
        #expect(result.height == 14400)
        let pdf = try #require(PDFDocument(data: result.data))
        #expect(pdf.pageCount == 1)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).height == 14400)

        let overflow = document("<div style='height:14301px'>Silk</div>")
        await #expect(throws: ImageExport.Failure.pdfTooTall) {
            try await ImageExport.layoutPDF(html: overflow, template: plain)
        }
    }
}
