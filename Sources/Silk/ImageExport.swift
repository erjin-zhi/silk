import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// 用独立的网页排版整篇文章。预览、拷贝和存储使用同一张位图。
enum ImageExport {
    enum Format: String, CaseIterable, Sendable {
        case png, jpeg

        var title: String { rawValue.uppercased() }
        var fileExtension: String { contentType.preferredFilenameExtension! }
        var contentType: UTType { self == .png ? .png : .jpeg }
    }

    enum Failure: LocalizedError {
        case tooTall, pdfTooTall, rendering, encoding

        var errorDescription: String? {
            switch self {
            case .tooTall: "文档过长，无法生成单张图片。请分段导出，或改用 PDF。"
            case .pdfTooTall: "文档太长，整页 PDF 放不下，请改用 A4 分页"
            case .rendering: "无法生成图片，请重新导出。"
            case .encoding: "无法写入图片数据。"
            }
        }
    }

    static let width = 720
    private static let maxBitmapHeight = 32768
    private static let maxPageHeight = 14400

    /// 限制位图的最大边和内存占用。普通文档以 2 倍清晰度输出，长文保留完整内容。
    static func scale(forHeight height: Int) throws -> Int {
        guard height > 0 else { throw Failure.rendering }
        guard height <= maxBitmapHeight else { throw Failure.tooTall }
        return height <= 16384 ? 2 : 1
    }

    @MainActor
    static func render(html: String, template: ImageTemplate) async throws -> CGImage {
        let (data, height) = try await layoutPDF(html: html, template: template, forBitmap: true)
        return try await rasterize(data, height: height, scale: scale(forHeight: height))
    }

    /// PDF 必须是一整页。只有转位图时才能接受 WebKit 分页，再由 rasterize 拼回。
    @MainActor
    static func layoutPDF(
        html: String, template: ImageTemplate, forBitmap: Bool = false
    ) async throws -> (data: Data, height: Int) {
        try Task.checkCancellation()
        let renderer = PrintRenderer()
        let web = renderer.webView
        web.setFrameSize(NSSize(width: width, height: 900))
        try await renderer.load(html)
        let height = try await apply(template, to: web)
        if !forBitmap && height > maxPageHeight { throw Failure.pdfTooTall }
        guard height <= maxBitmapHeight else { throw Failure.tooTall }

        // 用网页坐标绘制整篇，避开打印机的纸张分页和显示器的缩放比例。
        let config = WKPDFConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: width, height: height)
        let data = try await web.pdf(configuration: config)
        try Task.checkCancellation()
        return (data, height)
    }

    /// 图片、整页 PDF 和 A4 分页共享同一份样式、贴纸和宽表格处理。
    @MainActor
    static func apply(_ template: ImageTemplate, to web: WKWebView, paginated: Bool = false) async throws -> Int {
        try Task.checkCancellation()
        guard let resources = Resources.previewDirectory else { throw Failure.rendering }
        let css = try String(contentsOf: resources.appending(path: "image.css"), encoding: .utf8)
        func asset(_ name: URL?) throws -> String {
            try name.map { try ImageTemplate.assetData($0).base64EncodedString() } ?? ""
        }
        let sticker = try asset(template.sticker)
        let headerSticker = try asset(template.headerSticker)
        let value = try await web.callAsyncJavaScript(layout, arguments: [
            "css": css, "variables": template.variables, "sticker": sticker, "headerSticker": headerSticker,
            "layout": template.layout, "art": template.decoration, "font": template.font, "paginated": paginated,
        ], contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard let height = value as? Int, height > 0 else { throw Failure.rendering }
        return height
    }

    /// 先让代码、表格自然换行，仍超宽的表格和公式等比缩小。量 body 而非视口，短文不会多出一屏空白。
    private static let layout = """
    const sheet = document.createElement('style');
    sheet.textContent = css;
    document.head.append(sheet);
    const root = document.documentElement;
    Object.assign(root.dataset, {layout, art, font});
    for (const [key, value] of Object.entries(variables)) root.style.setProperty(key, value);
    const main = document.querySelector('main.markdown-body');
    async function place(data, tag, className, insert) {
      if (!data) return;
      const box = document.createElement(tag);
      box.className = className;
      const image = new Image();
      image.alt = '';
      image.src = 'data:image/png;base64,' + data;
      await image.decode();
      box.append(image);
      insert(box);
    }
    // 色带模板的文档以一级标题开头时，标题写进色带，贴纸跟着标题区，立在色带下沿。
    const title = art === 'band' ? main.querySelector(':scope > .blk:first-of-type:has(> h1)') : null;
    await place(headerSticker, 'header', 'image-header', box => (title ?? main).prepend(box));
    await place(sticker, 'footer', 'image-footer', box => main.append(box));
    // WebKit 打印会忽略 break-after: avoid。把标题和下一块、末段和贴纸放进同一个防拆分容器。
    // 从后往前处理，让连续的标题也能跟着正文走。保留首块的位置，供色带等装饰定位。
    if (paginated) {
      for (const block of [...main.querySelectorAll(':scope > .blk')].reverse()) {
        const next = block.nextElementSibling;
        if (!next || block === main.firstElementChild) continue;
        if (!block.querySelector(':scope > :is(h1,h2,h3,h4,h5,h6)') && !next.matches('.image-footer')) continue;
        const group = document.createElement('div');
        group.className = 'blk print-group';
        block.before(group);
        group.append(block, next);
      }
    }
    await document.fonts.ready;
    for (const node of document.querySelectorAll('table, .katex-display')) {
      const parent = node.parentElement;
      const style = getComputedStyle(parent);
      const available = parent.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
      const width = Math.max(node.offsetWidth, node.scrollWidth);
      if (available > 0 && width > available) node.style.zoom = available / width;
    }
    return Math.ceil(document.body.getBoundingClientRect().bottom);
    """

    @concurrent
    private static func rasterize(_ data: Data, height: Int, scale: Int) async throws -> CGImage {
        try Task.checkCancellation()
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), document.numberOfPages > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width * scale, height: height * scale,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.rendering }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // WebKit 每 14400pt 拆一页，按各页实际高度从上到下拼回，不能只画第一页。
        var y = CGFloat(height)
        for index in 1...document.numberOfPages {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { throw Failure.rendering }
            let box = page.getBoxRect(.mediaBox)
            guard box.width == CGFloat(width), box.height <= y else { throw Failure.rendering }
            y -= box.height
            context.saveGState()
            context.translateBy(x: -box.minX, y: y - box.minY)
            context.clip(to: box)
            context.drawPDFPage(page)
            context.restoreGState()
        }
        guard y == 0 else { throw Failure.rendering }
        guard let image = context.makeImage() else { throw Failure.rendering }
        return image
    }

    @concurrent
    static func encode(_ image: CGImage, format: Format) async throws -> Data {
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, format.contentType.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        let options = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil
        CGImageDestinationAddImage(output, image, options)
        guard CGImageDestinationFinalize(output) else { throw Failure.encoding }
        return data as Data
    }
}
