import AppKit
import PDFKit
import Testing
@testable import Silk

@MainActor
@Suite(.serialized) struct PDFExportSheetTests {
    private func withSheet(
        config: String, body: String = "<div class='blk'><p>Silk</p></div>",
        check: @MainActor (PDFExportSheet, TempDir, UserDefaults) async throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let suite = "silk-pdf-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("暖笺", forKey: "pdfTemplate")
        defaults.set("雾蓝", forKey: "imageTemplate")
        dir.write("config.toml", config)
        let store = ConfigStore(root: dir.url, defaults: defaults)
        store.reload()
        try #require(store.issues.isEmpty)
        let html = HTMLExport.document(.init(html: body, title: "", math: false), fallbackTitle: "文档")
        let sheet = PDFExportSheet(html: html, name: "文档", directory: dir.url, store: store)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 650),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = sheet.view
        sheet.viewDidAppear()
        defer {
            sheet.viewWillDisappear()
            window.contentView = nil
        }
        try await check(sheet, dir, defaults)
    }

    @Test func changingTemplatesCancelsPreviousLayoutAndSaveReusesPreview() async throws {
        try await withSheet(config: "") { sheet, dir, defaults in
            let styles = sheet.picker.styles
            #expect(styles.title == "暖笺")
            let oldTask = try #require(sheet.task)
            styles.selectItem(withTitle: "素白")
            try #require(styles.sendAction(styles.action, to: styles.target))
            #expect(oldTask.isCancelled)
            let task = try #require(sheet.task)
            await task.value
            await oldTask.value
            let data = try #require(sheet.data)
            let preview = try #require(sheet.preview.document)
            #expect(preview.pageCount == 1)
            #expect(preview.page(at: 0)?.bounds(for: .mediaBox).width == 720)
            #expect(sheet.dimensions.stringValue.hasPrefix("1 页 · 720 × "))
            let file = dir.url.appending(path: "文档.pdf")
            try await sheet.write(to: file)
            #expect(try Data(contentsOf: file) == data)
            #expect(sheet.task == task)
            #expect(sheet.preview.document === preview)
            #expect(defaults.string(forKey: "pdfTemplate") == "素白")
            #expect(defaults.string(forKey: "imageTemplate") == "雾蓝")
        }
    }

    @Test func configuredTemplateAndPageOverrideLastChoiceAndStandardForcesA4() async throws {
        try await withSheet(config: "[pdf-export]\ntemplate = '新途径·汇报'\npage = 'a4'") { sheet, _, _ in
            let styles = sheet.picker.styles
            #expect(styles.itemTitles.first == "标准")
            #expect(styles.title == "新途径·汇报")
            #expect(sheet.page.selectedSegment == 1)
            #expect(sheet.page.isEnabled(forSegment: 0))
            await sheet.task?.value
            #expect(sheet.dimensions.stringValue == "1 页 · A4")
            sheet.page.selectedSegment = 0
            try #require(sheet.page.sendAction(sheet.page.action, to: sheet.page.target))
            await sheet.task?.value
            #expect(sheet.preview.document?.page(at: 0)?.bounds(for: .mediaBox).width == 720)
            styles.selectItem(at: 0)
            try #require(styles.sendAction(styles.action, to: styles.target))
            #expect(sheet.page.selectedSegment == 1)
            #expect(!sheet.page.isEnabled(forSegment: 0))
            #expect(sheet.picker.manage.menu?.item(withTitle: "拷贝当前模板配置")?.isEnabled == false)
            await sheet.task?.value
            #expect(sheet.preview.document?.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 595, height: 842))
        }
    }

    @Test func overlongPreviewAutomaticallySwitchesToA4() async throws {
        let body = String(repeating: "<div class='blk'><p>Silk</p></div>", count: 400)
        try await withSheet(config: "[pdf-export]\ntemplate = '素白'", body: body) { sheet, _, _ in
            #expect(sheet.page.selectedSegment == 0)
            await sheet.task?.value
            #expect(sheet.page.selectedSegment == 1)
            #expect(!sheet.page.isEnabled(forSegment: 0))
            #expect(sheet.notice.stringValue == "文档太长，整页 PDF 放不下，请改用 A4 分页")
            let pdf = try #require(sheet.preview.document)
            #expect(pdf.pageCount > 1)
            #expect(sheet.dimensions.stringValue == "\(pdf.pageCount) 页 · A4")
        }
    }

    @Test func reloadingTemplateChangesPaperColorInOpenPreview() async throws {
        let config = "[pdf-export]\ntemplate = '素白'\n[[image-template]]\nname = '素白'\npaper-color = "
        try await withSheet(config: config + "'#FF0000'") { sheet, dir, _ in
            await sheet.task?.value
            let before = try paperColor(in: sheet)
            #expect(before.redComponent > 0.9 && before.blueComponent < 0.1)
            dir.write("config.toml", config + "'#0000FF'")
            let menu = try #require(sheet.picker.manage.menu)
            let reload = try #require(menu.items.firstIndex { $0.title == "重新载入配置" })
            menu.performActionForItem(at: reload)
            await sheet.task?.value
            let after = try paperColor(in: sheet)
            #expect(after.blueComponent > 0.9 && after.redComponent < 0.1)
        }
    }

    // 只绘制预览页左下角一小块，避开正文。
    private func paperColor(in sheet: PDFExportSheet) throws -> NSColor {
        let page = try #require(sheet.preview.document?.page(at: 0)?.pageRef)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.drawPDFPage(page)
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 8, y: 8))
    }
}
