import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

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
    static let maxBitmapHeight = 32768
    private static let maxPageHeight = 14400
    @MainActor private static var cachedImageCSS: (mtime: Date?, css: String)?

    static func scale(forHeight height: Int) throws -> Int {
        guard height > 0 else { throw Failure.rendering }; guard height <= maxBitmapHeight else { throw Failure.tooTall }
        return height <= 16384 ? 2 : 1
    }

    @MainActor static func render(html: String, template: ImageTemplate) async throws -> CGImage {
        let (data, height) = try await layoutPDF(html: html, template: template, forBitmap: true)
        return try await rasterize(data, height: height, scale: CGFloat(scale(forHeight: height)))
    }

    @MainActor static func layoutPDF(html: String, template: ImageTemplate, forBitmap: Bool = false) async throws -> (data: Data, height: Int) {
        try Task.checkCancellation()
        let renderer = PrintRenderer.checkout(preferHTML: html); defer { PrintRenderer.recycle(renderer) }
        let web = renderer.webView; if web.frame.size != NSSize(width: width, height: 900) { web.setFrameSize(NSSize(width: width, height: 900)) }
        let height = try await renderer.load(html, template: template, paginated: false, reuseIfSame: true)
        if !forBitmap && height > maxPageHeight { throw Failure.pdfTooTall }; guard height <= maxBitmapHeight else { throw Failure.tooTall }
        let config = WKPDFConfiguration(); config.rect = CGRect(x: 0, y: 0, width: width, height: height)
        let data = try await web.pdf(configuration: config); try Task.checkCancellation(); return (data, height)
    }

    @MainActor private static func imageCSS() throws -> String {
        guard let file = Resources.previewDirectory?.appending(path: "image.css") else { throw Failure.rendering }
        let m = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let hit = cachedImageCSS, hit.mtime == m { return hit.css }
        let css = try String(contentsOf: file, encoding: .utf8); cachedImageCSS = (m, css); return css
    }

    @MainActor static func clearTemplate(from web: WKWebView) async throws {
        _ = try await web.callAsyncJavaScript("document.getElementById('silk-tpl-style')?.remove(); const r = document.documentElement; delete r.dataset.layout; delete r.dataset.art; delete r.dataset.font; r.style.cssText = ''; for (const c of document.querySelectorAll('[data-silk-atomic]')) c.removeAttribute('data-silk-atomic'); for (const n of document.querySelectorAll('.image-header, .image-footer')) n.remove(); for (const g of document.querySelectorAll('.print-group')) g.replaceWith(...g.childNodes); for (const n of document.querySelectorAll('table, .katex-display')) n.style.zoom = ''; return true;", contentWorld: .defaultClient)
    }

    @MainActor static func apply(_ template: ImageTemplate, to web: WKWebView, paginated: Bool = false, waitMedia: Bool = false) async throws -> Int {
        try Task.checkCancellation()
        let value = try await web.callAsyncJavaScript(layout, arguments: [
            "css": try imageCSS(), "variables": template.variables, "sticker": try template.sticker.map(ImageTemplate.assetBase64) ?? "",
            "headerSticker": try template.headerSticker.map(ImageTemplate.assetBase64) ?? "", "layout": template.layout, "art": template.decoration,
            "font": template.font, "paginated": paginated, "waitMedia": waitMedia,
        ], contentWorld: .defaultClient)
        try Task.checkCancellation(); guard let height = value as? Int, height > 0 else { throw Failure.rendering }; return height
    }

    private static let layout = """
    if (waitMedia) for (const i of document.images) i.loading = 'eager';
    let s = document.getElementById('silk-tpl-style'); if (!s) { s = document.createElement('style'); s.id = 'silk-tpl-style'; document.head.append(s); }
    s.textContent = css; const root = document.documentElement; root.style.cssText = ''; Object.assign(root.dataset, {layout, art, font});
    for (const [k, v] of Object.entries(variables)) root.style.setProperty(k, v);
    const main = document.querySelector('main.markdown-body');
    for (const n of main.querySelectorAll('.image-header, .image-footer')) n.remove();
    for (const g of [...main.querySelectorAll('.print-group')]) g.replaceWith(...g.childNodes);
    for (const n of main.querySelectorAll('table, .katex-display')) n.style.zoom = '';
    const place = async (data, tag, cls, insert) => { if (!data) return; const b = document.createElement(tag); b.className = cls; const i = new Image(); i.alt = ''; i.src = 'data:image/png;base64,' + data; await i.decode(); b.append(i); insert(b); };
    const title = art === 'band' ? main.querySelector(':scope > .blk:first-of-type:has(> :is(h1,h2))') : null;
    await Promise.all([place(headerSticker, 'header', 'image-header', b => (title ?? main).prepend(b)), place(sticker, 'footer', 'image-footer', b => main.append(b)), document.fonts.ready, ...(waitMedia ? [...document.images].map(i => i.decode().catch(() => {})) : [])]);
    if (paginated) for (const blk of [...main.querySelectorAll(':scope > .blk')].reverse()) {
      const next = blk.nextElementSibling; if (!next || blk === main.firstElementChild || (!blk.querySelector(':scope > :is(h1,h2,h3,h4,h5,h6)') && !next.matches('.image-footer'))) continue;
      const g = document.createElement('div'); g.className = 'blk print-group'; blk.before(g); g.append(blk, next);
    }
    // Reserve intrinsic width for compact values before measuring table zoom.
    // Keep arbitrary prose and long identifiers breakable.
    const amount = /^(?:折合|约|≈)?[+−-]?[¥￥$€£]?[0-9][0-9,.]*(?:%|％|元|万元|亿元|新币|人|次|笔|件|个|张|份|秒|万|亿|个百分点|[KMGT]B?|ms|MiB|GB)?$/i;
    const date = /^[0-9]{4}[-./][0-9]{1,2}[-./][0-9]{1,2}$/;
    for (const cell of main.querySelectorAll('th,td')) {
      const value = cell.textContent.replace(/\\s+/g, '');
      const compact = value.length <= 20 && (amount.test(value) || date.test(value));
      const label = value.length <= 5 && /^[一-鿿]+$/.test(value);
      cell.toggleAttribute('data-silk-atomic', (compact || label) && !cell.querySelector('br,img,pre,table,.katex'));
    }
    for (const n of document.querySelectorAll('table, .katex-display')) {
      const p = n.parentElement, st = getComputedStyle(p), avail = p.clientWidth - parseFloat(st.paddingLeft) - parseFloat(st.paddingRight), w = Math.max(n.offsetWidth, n.scrollWidth);
      if (avail > 0 && w > avail) n.style.zoom = avail / w;
    }
    return Math.ceil(document.body.getBoundingClientRect().bottom);
    """

    @concurrent static func rasterize(_ data: Data, height: Int, scale: CGFloat) async throws -> CGImage {
        try Task.checkCancellation()
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider), doc.numberOfPages > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(CGFloat(width) * scale), height: Int(ceil(CGFloat(height) * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw Failure.rendering }
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale)); ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var y = CGFloat(height)
        for index in 1...doc.numberOfPages {
            try Task.checkCancellation(); guard let page = doc.page(at: index) else { throw Failure.rendering }
            let box = page.getBoxRect(.mediaBox); guard box.width == CGFloat(width), box.height <= y else { throw Failure.rendering }
            y -= box.height; ctx.saveGState(); ctx.translateBy(x: -box.minX, y: y - box.minY); ctx.clip(to: box); ctx.drawPDFPage(page); ctx.restoreGState()
        }
        guard y == 0, let image = ctx.makeImage() else { throw Failure.rendering }; return image
    }

    @concurrent static func encode(_ image: CGImage, format: Format) async throws -> Data {
        try Task.checkCancellation(); let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, format.contentType.identifier as CFString, 1, nil) else { throw Failure.encoding }
        let opts: CFDictionary = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: 0x10]] as CFDictionary
        CGImageDestinationAddImage(out, image, opts); guard CGImageDestinationFinalize(out) else { throw Failure.encoding }; return data as Data
    }
}
