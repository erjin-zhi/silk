import AppKit
import PDFKit
import Testing
import WebKit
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

    private func printWindow() -> NSWindow {
        _ = NSApplication.shared
        return NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    }

    private var report: String {
        document("<div class='blk blk-h'><h1>FirstPage</h1></div>"
            + String(repeating: "<div class='blk'><p>Silk report</p></div>", count: 50)
            + "<div class='blk'><p>LastPage</p></div>")
    }

    @Test func a4CardPaginatesAndInsertsOneFooter() async throws {
        let renderer = PrintRenderer()
        let data = try await renderer.a4PDF(html: report, template: template("新途径·卡片"), for: printWindow())
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount > 1)
        for index in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: index))
            #expect(page.bounds(for: .mediaBox).size == CGSize(width: 595, height: 842))
        }
        #expect(pdf.page(at: 0)?.string?.contains("FirstPage") == true)
        #expect(pdf.page(at: pdf.pageCount - 1)?.string?.contains("LastPage") == true)
        let count = try await renderer.webView.callAsyncJavaScript(
            "return document.querySelectorAll('main .image-footer img').length", contentWorld: .defaultClient)
        #expect(count as? Int == 1)
    }

    @Test func standardA4MatchesDirectPrintExport() async throws {
        let window = printWindow()
        let dir = TempDir()
        let direct = dir.url.appending(path: "direct.pdf")
        let original = PrintRenderer()
        let html = report
        try await original.load(html)
        let ok = await withCheckedContinuation { continuation in
            original.run(for: window, pdf: direct, paperSize: NSSize(width: 595, height: 842)) {
                continuation.resume(returning: $0)
            }
        }
        try #require(ok)
        let reference = try #require(PDFDocument(url: direct))
        let data = try await PrintRenderer().a4PDF(html: html, template: nil, for: window)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == reference.pageCount)
        #expect(pdf.string?.contains("FirstPage") == true)
        #expect(pdf.string == reference.string)
    }

    @Test func a4KeepsHeadingsWithTheirCodeBlocks() async throws {
        let body = (1...12).map { index in
            """
            <div class="blk blk-h"><h2>Section-\(index)-</h2></div>
            <div class="blk"><div class="code-block"><pre>Start-\(index)-
            line two
            line three
            line four
            line five
            End-\(index)-</pre></div></div>
            """
        }.joined()
        let data = try await PrintRenderer().a4PDF(html: document(body), template: template("雾蓝"), for: printWindow())
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount > 1)
        for index in 1...12 {
            let title = try #require(pdf.findString("Section-\(index)-", withOptions: []).first)
            let page = try #require(title.pages.first?.string)
            #expect(page.contains("Start-\(index)-"))
            #expect(page.contains("End-\(index)-"))
        }
    }
}
