import AppKit
import ImageIO
import Testing
import WebKit
@testable import Silk

@MainActor
@Suite(.serialized) struct ImageExportTests {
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

    @Test func reportKeepsNumericValuesTogetherAndWrapsDescriptions() async throws {
        let html = document("""
        <div class="blk"><table><tbody>
        <tr><td>中台充值</td><td>用户通过微信购买新币的实付金额，未扣充值退款</td>
        <td><strong>4,101.09 元</strong></td><td>4,678.89 元</td><td>−12.35%</td></tr>
        <tr><td>小新商城</td><td>用户用新币支付商品款和运费，扣除退款后折算为人民币</td>
        <td>折合 3,062.80 元</td><td>2,435.30 元</td><td>+25.77%</td></tr>
        </tbody></table></div>
        """)
        let renderer = PrintRenderer()
        let web = renderer.webView
        web.setFrameSize(NSSize(width: 720, height: 900))
        _ = try await renderer.load(html, template: template("新途径·汇报"), paginated: false)
        let fits = try await web.evaluateJavaScript("""
        (() => {
          const table = document.querySelector('table');
          const lines = cell => {
            const range = document.createRange();
            range.selectNodeContents(cell);
            return range.getBoundingClientRect().height / parseFloat(getComputedStyle(cell).lineHeight);
          };
          return table.getBoundingClientRect().width <= table.parentElement.clientWidth + 1 &&
            [...table.rows].every(row => lines(row.cells[1]) > 1.2 &&
              [...row.cells].slice(2).every(cell => lines(cell) <= 1.2));
        })()
        """)
        #expect(fits as? Bool == true)
        try await ImageExport.clearTemplate(from: web)
        let remaining = try await web.evaluateJavaScript("document.querySelectorAll('[data-silk-atomic]').length")
        #expect(remaining as? Int == 0)
    }

    @Test func shortDocumentFitsContentAndBothFormatsRoundTrip() async throws {
        let html = document("<div class='blk'><p>短文 <mark>Silk</mark></p></div>")
        let image = try await ImageExport.render(html: html, template: template("雾蓝"))
        #expect(image.width == 1440)
        #expect((300...500).contains(image.height))
        for format in ImageExport.Format.allCases {
            let data = try await ImageExport.encode(image, format: format)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == format.contentType.identifier)
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width == image.width)
            #expect(decoded.height == image.height)
        }
    }

    @Test func capturesBothEndsAcrossWebKitPages() async throws {
        let html = document("""
        <div style="height:40px;background:#ff0000"></div>
        <div style="height:18000px"></div>
        <div style="height:40px;background:#0000ff"></div>
        """)
        let image = try await ImageExport.render(html: html, template: template("素白"))
        let bitmap = NSBitmapImageRep(cgImage: image)
        #expect(image.width == 720)
        #expect(image.height == 18080 + 100)
        let top = try #require(bitmap.colorAt(x: image.width / 2, y: 70))
        let bottom = try #require(bitmap.colorAt(x: image.width / 2, y: image.height - 70))
        #expect(top.redComponent > 0.9 && top.blueComponent < 0.1)
        #expect(bottom.blueComponent > 0.9 && bottom.redComponent < 0.1)
    }

    @Test func corporateReportKeepsStickerOutsideContent() async throws {
        let html = document("<div class='blk'><p>汇报</p></div>")
        let report = try await ImageExport.render(html: html, template: template("专业汇报"))
        let corporate = try await ImageExport.render(html: html, template: template("新途径·汇报"))
        #expect(corporate.height > report.height + 140)
        let pixels = NSBitmapImageRep(cgImage: corporate)
        // 文字行高有小数，整张图向上取整后，页尾分隔线可能相差一两个像素。
        #expect(corporate.colorSpace?.name == CGColorSpace.sRGB)
        let footer = (46...56).compactMap { pixels.colorAt(x: 150, y: corporate.height - $0) }
        #expect(footer.contains { $0.redComponent < 0.01 && abs($0.greenComponent - 84.0 / 255) < 0.01 && $0.blueComponent > 0.99 })
    }

    @Test func bandKeepsHeaderStickerAboveContent() async throws {
        let dir = TempDir()
        dir.write("config.toml", """
        [[image-template]]
        name = "色带"
        layout = "report"
        decoration = "band"
        header-sticker = "top.png"
        accent-color = "#0054FF"
        """)
        try FileManager.default.copyItem(at: ConfigStore.resource("xiaoxin-jump.png"), to: dir.url.appending(path: "top.png"))
        let store = ConfigStore(root: dir.url)
        store.reload()
        let band = try #require(store.config.templates.first { $0.name == "色带" })
        let html = document("<div class='blk'><p>通知</p></div>")
        let plain = try await ImageExport.render(html: html, template: template("素白"))
        let image = try await ImageExport.render(html: html, template: band)
        #expect(image.height > plain.height + 240)
        // 色带是不透明的企业色，不能因为 PDF 透明度处理变成黑色或白色。
        let pixels = NSBitmapImageRep(cgImage: image)
        let top = try #require(pixels.colorAt(x: 20, y: 20))
        #expect(top.redComponent < 0.05 && abs(top.greenComponent - 84.0 / 255) < 0.03 && top.blueComponent > 0.97)
        let below = try #require(pixels.colorAt(x: 20, y: 260))
        #expect(below.redComponent > 0.99 && below.greenComponent > 0.99 && below.blueComponent > 0.99)

        // 以一级标题开头时标题写进色带：色带跟着标题区，下面不再空出一段。
        let titled = document("<div class='blk blk-h'><h1>标题</h1></div><div class='blk'><p>通知</p></div>")
        let titledPlain = try await ImageExport.render(html: titled, template: template("素白"))
        let titledBand = try await ImageExport.render(html: titled, template: band)
        #expect(titledBand.height < titledPlain.height + 240)
        let bandPixels = NSBitmapImageRep(cgImage: titledBand)
        let inBand = try #require(bandPixels.colorAt(x: 20, y: 300))
        #expect(inBand.redComponent < 0.05 && inBand.blueComponent > 0.97)
        let afterBand = try #require(bandPixels.colorAt(x: 20, y: 380))
        #expect(afterBand.redComponent > 0.99 && afterBand.greenComponent > 0.99)

        // 长文档超出离屏网页高度时不能出现占宽的滚动条，否则色带右侧会露出一条白边。
        let long = document("<div class='blk blk-h'><h1>标题</h1></div><div style='height:3000px'></div>")
        let longBand = try await ImageExport.render(html: long, template: band)
        let edge = try #require(NSBitmapImageRep(cgImage: longBand).colorAt(x: longBand.width - 4, y: 100))
        #expect(edge.redComponent < 0.6 && edge.blueComponent > 0.97)
    }

    @Test func longDocumentsStayWithinBitmapBudget() throws {
        #expect(try ImageExport.scale(forHeight: 16384) == 2)
        #expect(try ImageExport.scale(forHeight: 16385) == 1)
        #expect(try ImageExport.scale(forHeight: 32768) == 1)
        #expect(throws: ImageExport.Failure.tooTall) { try ImageExport.scale(forHeight: 32769) }
    }

    @Test func sheetReloadsAddedAndRemovedTemplates() throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let suite = "silk-image-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        dir.write("config.toml", """
        [image-export]
        template = "暖笺"
        format = "jpeg"
        """)
        let store = ConfigStore(root: dir.url, defaults: defaults)
        store.reload()
        let sheet = ImageExportSheet(html: document("<p>内容</p>"), name: "文档", directory: nil, store: store)
        defer { sheet.viewWillDisappear() }
        let buttons = sheet.view.subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSPopUpButton }
        let styles = try #require(buttons.first { $0.itemTitles.contains("专业汇报") })
        let format = try #require(buttons.first { $0.itemTitles.contains("JPEG") })
        let manage = try #require(buttons.first { $0.pullsDown }?.menu)
        let index = try #require(manage.items.firstIndex { $0.title == "重新载入配置" })
        #expect(manage.item(withTitle: "拷贝当前模板配置") != nil)
        #expect(manage.item(withTitle: "打开配置文件") != nil)
        #expect(styles.title == "暖笺")
        #expect(format.title == "JPEG")
        styles.selectItem(withTitle: "专业汇报")
        let personal = dir.write("config.toml", "[[image-template]]\nname = '我的汇报'")
        manage.performActionForItem(at: index)
        #expect(styles.title == "专业汇报")
        #expect(styles.itemTitles.last == "我的汇报")
        styles.selectItem(withTitle: "我的汇报")
        try FileManager.default.removeItem(at: personal)
        manage.performActionForItem(at: index)
        #expect(!styles.itemTitles.contains("我的汇报"))
        #expect(styles.title == "雾蓝")
    }

    @Test func sharedPickerKeepsIndependentSelectionsAndReloadsPDFStyles() throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let suite = "silk-picker-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConfigStore(root: dir.url, defaults: defaults)
        store.reload()
        let image = TemplatePicker(store: store, kind: .image)
        image.load()
        image.styles.selectItem(withTitle: "素白")
        image.remember()

        let pdf = TemplatePicker(store: store, kind: .pdf)
        var changes = 0
        pdf.onChange = { changes += 1 }
        pdf.load()
        #expect(changes == 1)
        #expect(pdf.styles.itemTitles == ["标准"] + image.styles.itemTitles)
        #expect(pdf.selectedTemplate == nil)
        let menu = try #require(pdf.manage.menu)
        let copy = try #require(menu.item(withTitle: "拷贝当前模板配置"))
        let reload = try #require(menu.items.firstIndex { $0.title == "重新载入配置" })
        menu.update()
        #expect(!copy.isEnabled)

        pdf.styles.selectItem(withTitle: "暖笺")
        #expect(pdf.styles.sendAction(pdf.styles.action, to: pdf.styles.target))
        #expect(changes == 2)
        #expect(copy.isEnabled)
        pdf.remember()
        image.load()
        pdf.load()
        #expect(image.selectedTemplate?.name == "素白")
        #expect(pdf.selectedTemplate?.name == "暖笺")

        dir.write("config.toml", "[[image-template]]\nname = '暖笺'\naccent-color = '#123456'")
        menu.performActionForItem(at: reload)
        #expect(changes == 4)
        #expect(pdf.selectedTemplate?.variables["--accent"] == "#123456")
        dir.write("config.toml", "[[image-template]]\nname = '暖笺'\nenabled = false")
        menu.performActionForItem(at: reload)
        #expect(pdf.styles.title == "标准")
        #expect(!copy.isEnabled)
        #expect(!pdf.styles.itemTitles.contains("暖笺"))
    }
}
