import AppKit
import Compression
import Foundation

/// 把 Markdown 渲染后的 HTML 模型写成真正的 .docx（OOXML）。
/// 文档结构走 Word 原生段落 / 表格 / 编号 / 脚注 / 图片，保持可编辑。
enum WordExport {
    // MARK: - 中间模型（由 web/src/word.js 生成）

    struct Payload: Decodable, Sendable {
        var html: String
        var model: Model
    }

    struct Model: Decodable, Sendable {
        var title: String?
        var blocks: [Block]
    }

    struct Block: Decodable, Sendable {
        var k: String
        var level: Int?
        var runs: [Run]?
        var id: String?
        var align: String?
        var blocks: [Block]?
        var ordered: Bool?
        var start: Int?
        var items: [Item]?
        var kind: String?
        var title: [Run]?
        var label: String?
        var rows: [Row]?
        var src: String?
        var alt: String?
        var image: Int?
        var display: Bool?
        var tex: String?
        var summary: [Run]?
        var front: Bool?
        var source: String?
    }

    struct Item: Decodable, Sendable {
        var id: String?
        var blocks: [Block]
        var checked: Bool?
    }

    struct Row: Decodable, Sendable {
        var cells: [Cell]
    }

    struct Cell: Decodable, Sendable {
        var header: Bool?
        var align: String?
        var blocks: [Block]
    }

    struct Run: Decodable, Sendable {
        var t: String?
        var b: Bool?
        var i: Bool?
        var s: Bool?
        var u: Bool?
        var code: Bool?
        var mark: Bool?
        var chip: Bool?
        var sup: Bool?
        var sub: Bool?
        var br: Bool?
        var link: String?
        var color: String?
        var bg: String?
        var img: String?
        var alt: String?
        var title: String?
        var math: Int?
        var display: Bool?
        var tex: String?
        var footnote: String?
    }

    enum Failure: LocalizedError {
        case emptyDocument
        case rendering

        var errorDescription: String? {
            switch self {
            case .emptyDocument: "没有可以导出的内容。"
            case .rendering: "生成 Word 文档失败，请重新导出。"
            }
        }
    }

    struct SnapshotImage: Sendable {
        var data: Data
        var width: Double   // CSS 像素
        var height: Double
    }

    struct LoadedImage: Sendable {
        var data: Data
        var ext: String
        var width: Double   // point
        var height: Double
    }

    // MARK: - 入口

    @MainActor
    static func data(for payload: Payload, base: URL?) async throws -> Data {
        guard !payload.model.blocks.isEmpty || !payload.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.emptyDocument
        }
        var mathCount = 0, mermaidCount = 0
        countMedia(in: payload.model.blocks, math: &mathCount, mermaid: &mermaidCount)
        // 快照需要和导出同样式的页面（KaTeX 字体、Mermaid 尺寸都靠样式表）。
        let styled = HTMLExport.document(.init(html: payload.html, title: payload.model.title ?? "", math: mathCount > 0),
                                         fallbackTitle: payload.model.title ?? "Silk", embedFiles: false)
        let snapshots = try await WordSnapshotRenderer.render(html: styled, math: mathCount, mermaid: mermaidCount)
        let sources = imageSources(in: payload.model.blocks)
        let images = await loadImages(sources, base: base)
        return DocxBuilder(model: payload.model, images: images, mathImages: snapshots.math, mermaidImages: snapshots.mermaid).build()
    }

    private static func countMedia(in blocks: [Block], math: inout Int, mermaid: inout Int) {
        for block in blocks {
            switch block.k {
            case "math": math += 1
            case "mermaid": mermaid += 1
            default: break
            }
            if let runs = block.runs { math += runs.filter { $0.math != nil }.count }
            if let title = block.title { math += title.filter { $0.math != nil }.count }
            if let summary = block.summary { math += summary.filter { $0.math != nil }.count }
            if let nested = block.blocks { countMedia(in: nested, math: &math, mermaid: &mermaid) }
            if let items = block.items { for item in items { countMedia(in: item.blocks, math: &math, mermaid: &mermaid) } }
            if let rows = block.rows { for row in rows { for cell in row.cells { countMedia(in: cell.blocks, math: &math, mermaid: &mermaid) } } }
        }
    }

    static func imageSources(in blocks: [Block]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        func walk(_ blocks: [Block]) {
            for block in blocks {
                if let src = block.src, !src.isEmpty, seen.insert(src).inserted { out.append(src) }
                for run in block.runs ?? [] { if let src = run.img, !src.isEmpty, seen.insert(src).inserted { out.append(src) } }
                walk(block.blocks ?? [])
                for item in block.items ?? [] { walk(item.blocks) }
                for row in block.rows ?? [] { for cell in row.cells { walk(cell.blocks) } }
            }
        }
        walk(blocks)
        return out
    }

    // MARK: - 图片读取

    private static func loadImages(_ sources: [String], base: URL?) async -> [String: LoadedImage] {
        var out: [String: LoadedImage] = [:]
        for src in sources {
            if let image = await load(src, base: base) { out[src] = image }
        }
        return out
    }

    private static func load(_ src: String, base: URL?) async -> LoadedImage? {
        if src.hasPrefix("data:") { return fromData(dataURL: src) }
        var url = URL(string: src)
        if url?.scheme == nil, let base { url = URL(string: src, relativeTo: base)?.absoluteURL }
        guard let url else { return nil }
        let data: Data
        if url.isFileURL || url.scheme == "silk-file" {
            let file = url.isFileURL ? url : URL(fileURLWithPath: url.path)
            guard (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max <= 25 << 20,
                  let loaded = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            data = loaded
        } else if url.scheme == "http" || url.scheme == "https" {
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            guard let (loaded, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            data = loaded
        } else {
            return nil
        }
        return fromData(data: data, fileExtension: url.pathExtension.lowercased())
    }

    private static func fromData(dataURL: String) -> LoadedImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let header = String(dataURL[dataURL.index(dataURL.startIndex, offsetBy: 5)..<comma])
        let body = String(dataURL[dataURL.index(after: comma)...])
        guard header.contains(";base64"), let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters) else { return nil }
        let mime = header.split(separator: ";").first.map(String.init) ?? ""
        let ext = mime.split(separator: "/").last.map(String.init) ?? ""
        return fromData(data: data, fileExtension: ext)
    }

    private static func fromData(data: Data, fileExtension ext: String) -> LoadedImage? {
        guard !data.isEmpty else { return nil }
        let kind = detect(data, ext: ext)
        guard let image = NSImage(data: data) else { return nil }
        var width = image.size.width, height = image.size.height
        if width <= 0 || height <= 0 { return nil }
        if kind == "png" || kind == "jpeg" || kind == "gif" {
            return LoadedImage(data: data, ext: kind, width: width, height: height)
        }
        guard let png = rasterize(image) else { return nil }
        if let rep = NSBitmapImageRep(data: png) { width = Double(rep.pixelsWide); height = Double(rep.pixelsHigh) }
        return LoadedImage(data: png, ext: "png", width: width, height: height)
    }

    private static func detect(_ data: Data, ext: String) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        switch ext.lowercased() {
        case "png": return "png"
        case "jpg", "jpeg": return "jpeg"
        case "gif": return "gif"
        default: return "raster"
        }
    }

    private static func rasterize(_ image: NSImage) -> Data? {
        let width = Int(max(1, image.size.width.rounded())), height = Int(max(1, image.size.height.rounded()))
        guard width <= 4000, height <= 4000,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - OOXML

    private final class DocxBuilder {
        private static let contentWidth = 9026 // A4，左右各 1440 twips 页边距
        private static let calloutColors: [String: (fill: String, line: String)] = [
            "note": ("EAF2FD", "2F6FEB"), "tip": ("EAF7EE", "2FA84F"), "important": ("F1EBFD", "8250DF"),
            "warning": ("FDF3E7", "D97706"), "caution": ("FDECEC", "D14343"), "success": ("EAF7EE", "2FA84F"),
            "question": ("E6F6F6", "199CA8"), "example": ("EDEDFB", "5B5BD6"), "quote": ("F2F2F2", "8E8E93"),
        ]

        private let model: Model
        private let images: [String: LoadedImage]
        private let mathImages: [SnapshotImage]
        private let mermaidImages: [SnapshotImage]

        private var rels: [(id: String, type: String, target: String, external: Bool)] = []
        private var mediaFiles: [(name: String, data: Data)] = []
        private var mediaNames: [String: String] = [:]
        private var mediaRelIds: [String: String] = [:]
        private var linkRelIds: [String: String] = [:]
        private var nextRel = 1
        private var nextDrawing = 1
        private var nextBookmark = 1
        private var nextBookmarkId = 1
        private var anchorNames: [String: String] = [:]

        private var numbering: [(numId: Int, abstractId: Int, start: Int)] = []
        private var nextNumId = 1

        private var footnotes: [(id: String, number: Int, blocks: [Block])] = []
        private var footnoteNumbers: [String: Int] = [:]

        init(model: Model, images: [String: LoadedImage], mathImages: [SnapshotImage], mermaidImages: [SnapshotImage]) {
            self.model = model
            self.images = images
            self.mathImages = mathImages
            self.mermaidImages = mermaidImages
            collectAnchors(model.blocks)
            collectFootnotes(model.blocks)
            _ = addRel(type: "styles", target: "styles.xml")
            _ = addRel(type: "numbering", target: "numbering.xml")
            _ = addRel(type: "settings", target: "settings.xml")
            if !footnotes.isEmpty { _ = addRel(type: "footnotes", target: "footnotes.xml") }
        }

        // MARK: 预扫描

        private func collectAnchors(_ blocks: [Block]) {
            for block in blocks {
                if block.k == "h", let id = block.id, !id.isEmpty, anchorNames[id] == nil {
                    anchorNames[id] = "_bk\(nextBookmark)"
                    nextBookmark += 1
                }
                collectAnchors(block.blocks ?? [])
                for item in block.items ?? [] { collectAnchors(item.blocks) }
                for row in block.rows ?? [] { for cell in row.cells { collectAnchors(cell.blocks) } }
            }
        }

        private func collectFootnotes(_ blocks: [Block]) {
            for block in blocks {
                if block.k == "footnotes" {
                    for item in block.items ?? [] {
                        let number = footnotes.count + 1
                        let id = (item.id?.isEmpty == false) ? item.id! : "note-\(number)"
                        guard footnoteNumbers[id] == nil else { continue }
                        footnoteNumbers[id] = number
                        footnotes.append((id, number, item.blocks))
                    }
                }
                collectFootnotes(block.blocks ?? [])
                for item in block.items ?? [] { collectFootnotes(item.blocks) }
                for row in block.rows ?? [] { for cell in row.cells { collectFootnotes(cell.blocks) } }
            }
        }

        // MARK: 构建

        func build() -> Data {
            var body = ""
            emitBlocks(model.blocks, into: &body, context: Context())
            if body.isEmpty { body = paragraph(runs: "") }
            body += """
            <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/><w:cols w:space="708"/><w:docGrid w:linePitch="312"/></w:sectPr>
            """

            var parts: [(name: String, data: Data)] = []
            parts.append(("[Content_Types].xml", Data(contentTypes().utf8)))
            parts.append(("_rels/.rels", Data(packageRels().utf8)))
            parts.append(("docProps/core.xml", Data(coreProps().utf8)))
            parts.append(("docProps/app.xml", Data(appProps().utf8)))
            parts.append(("word/document.xml", Data(documentXML(body: body).utf8)))
            parts.append(("word/styles.xml", Data(Self.stylesXML.utf8)))
            parts.append(("word/numbering.xml", Data(numberingXML().utf8)))
            parts.append(("word/settings.xml", Data(Self.settingsXML.utf8)))
            parts.append(("word/fontTable.xml", Data(Self.fontTableXML.utf8)))
            if !footnotes.isEmpty { parts.append(("word/footnotes.xml", Data(footnotesXML().utf8))) }
            parts.append(("word/_rels/document.xml.rels", Data(documentRels().utf8)))
            for media in mediaFiles { parts.append(("word/media/\(media.name)", media.data)) }
            return ZipArchive.archive(parts)
        }

        private func documentXML(body: String) -> String {
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"><w:body>\(body)</w:body></w:document>
            """
        }

        private func contentTypes() -> String {
            var overrides = """
            <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/><Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/><Override PartName="/word/fontTable.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.fontTable+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
            """
            if !footnotes.isEmpty { overrides += "<Override PartName=\"/word/footnotes.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml\"/>" }
            let exts = Set(mediaFiles.map { $0.name.split(separator: ".").last.map(String.init) ?? "png" })
            var defaults = ""
            for ext in exts.sorted() {
                let type = ext == "png" ? "image/png" : ext == "jpeg" ? "image/jpeg" : ext == "gif" ? "image/gif" : "application/octet-stream"
                defaults += "<Default Extension=\"\(ext)\" ContentType=\"\(type)\"/>"
            }
            return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\(defaults)\(overrides)</Types>"
        }

        private func packageRels() -> String {
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>
            """
        }

        private func documentRels() -> String {
            var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            for rel in rels {
                let mode = rel.external ? " TargetMode=\"External\"" : ""
                xml += "<Relationship Id=\"\(rel.id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/\(rel.type)\" Target=\"\(escape(rel.target))\"\(mode)/>"
            }
            xml += "</Relationships>"
            return xml
        }

        private func coreProps() -> String {
            let title = model.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let formatter = ISO8601DateFormatter()
            let now = formatter.string(from: Date())
            return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?><cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\(title.isEmpty ? "" : "<dc:title>\(escape(title))</dc:title>")<dc:creator>Silk</dc:creator><cp:lastModifiedBy>Silk</cp:lastModifiedBy><dcterms:created xsi:type="dcterms:W3CDTF">\(now)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(now)</dcterms:modified></cp:coreProperties>
            """
        }

        private func appProps() -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\" xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\"><Application>Silk</Application></Properties>"
        }

        private func footnotesXML() -> String {
            var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:footnotes xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            xml += "<w:footnote w:type=\"separator\" w:id=\"-1\"><w:p><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:r><w:separator/></w:r></w:p></w:footnote>"
            xml += "<w:footnote w:type=\"continuationSeparator\" w:id=\"0\"><w:p><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>"
            for note in footnotes {
                var content = ""
                emitBlocks(note.blocks, into: &content, context: Context(compact: true, paragraphStyle: "FootnoteText"))
                if content.isEmpty { content = paragraph(runs: "", style: "FootnoteText") }
                let marker = "<w:r><w:rPr><w:rStyle w:val=\"FootnoteReference\"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space=\"preserve\"> </w:t></w:r>"
                if let firstEnd = content.range(of: "</w:pPr>") {
                    content.insert(contentsOf: marker, at: firstEnd.upperBound)
                } else {
                    content = paragraph(runs: marker, style: "FootnoteText") + content
                }
                xml += "<w:footnote w:id=\"\(note.number)\">\(content)</w:footnote>"
            }
            xml += "</w:footnotes>"
            return xml
        }

        private func numberingXML() -> String {
            var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:numbering xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            let bullets = ["•", "◦", "▪"]
            xml += "<w:abstractNum w:abstractNumId=\"0\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
            for level in 0..<9 {
                let left = 720 * (level + 1)
                xml += "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"bullet\"/><w:lvlText w:val=\"\(bullets[level % bullets.count])\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(left)\" w:hanging=\"360\"/></w:pPr><w:rPr><w:rFonts w:ascii=\"Arial\" w:hAnsi=\"Arial\"/></w:rPr></w:lvl>"
            }
            xml += "</w:abstractNum>"
            xml += "<w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"multilevel\"/>"
            for level in 0..<9 {
                let left = 720 * (level + 1)
                let text = "%\(level + 1)."
                xml += "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"decimal\"/><w:lvlText w:val=\"\(text)\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(left)\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }
            xml += "</w:abstractNum>"
            for entry in numbering {
                xml += "<w:num w:numId=\"\(entry.numId)\"><w:abstractNumId w:val=\"\(entry.abstractId)\"/>"
                if entry.start != 1 { xml += "<w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"\(entry.start)\"/></w:lvlOverride>" }
                xml += "</w:num>"
            }
            xml += "</w:numbering>"
            return xml
        }

        // MARK: 段落 / 文本

        private struct Context {
            var indent: Int = 0
            var compact = false
            var inCell = false
            var paragraphStyle: String?
            var runColor: String?
            var listLevel = 0
        }

        private func newNumId(ordered: Bool, start: Int) -> Int {
            let id = nextNumId
            nextNumId += 1
            numbering.append((id, ordered ? 1 : 0, max(1, start)))
            return id
        }

        private func paragraph(
            runs: String,
            style: String? = nil,
            align: String = "",
            before: Int? = nil,
            after: Int? = nil,
            line: Int? = nil,
            shading: String? = nil,
            border: String? = nil,
            leftIndent: Int? = nil,
            rightIndent: Int? = nil,
            hanging: Int? = nil,
            firstLine: Int? = nil,
            num: (id: Int, level: Int)? = nil,
            keepNext: Bool = false
        ) -> String {
            var pPr = "<w:pPr>"
            if let style { pPr += "<w:pStyle w:val=\"\(style)\"/>" }
            if keepNext { pPr += "<w:keepNext/><w:keepLines/>" }
            if let num { pPr += "<w:numPr><w:ilvl w:val=\"\(num.level)\"/><w:numId w:val=\"\(num.id)\"/></w:numPr>" }
            if let border { pPr += "<w:pBdr>\(border)</w:pBdr>" }
            if let shading { pPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shading)\"/>" }
            var spacing = ""
            if let before { spacing += " w:before=\"\(before)\"" }
            if let after { spacing += " w:after=\"\(after)\"" }
            if let line { spacing += " w:line=\"\(line)\" w:lineRule=\"auto\"" }
            if !spacing.isEmpty { pPr += "<w:spacing\(spacing)/>" }
            var ind = ""
            if let leftIndent { ind += " w:left=\"\(leftIndent)\"" }
            if let rightIndent { ind += " w:right=\"\(rightIndent)\"" }
            if let hanging { ind += " w:hanging=\"\(hanging)\"" }
            if let firstLine { ind += " w:firstLine=\"\(firstLine)\"" }
            if !ind.isEmpty { pPr += "<w:ind\(ind)/>" }
            if !align.isEmpty { pPr += "<w:jc w:val=\"\(align)\"/>" }
            pPr += "</w:pPr>"
            return "<w:p>\(pPr)\(runs)</w:p>"
        }

        private func runsXML(_ runs: [Run], color: String? = nil) -> String {
            runs.map { run in
                let inner = runXML(run, forceColor: color)
                guard let link = run.link, !link.isEmpty else { return inner }
                if link.hasPrefix("#") {
                    let anchor = String(link.dropFirst()).removingPercentEncoding ?? String(link.dropFirst())
                    guard let name = anchorNames[anchor] else { return inner }
                    return "<w:hyperlink w:anchor=\"\(escape(name))\" w:history=\"1\">\(inner)</w:hyperlink>"
                }
                let id = linkRel(link)
                return "<w:hyperlink r:id=\"\(id)\" w:history=\"1\">\(inner)</w:hyperlink>"
            }.joined()
        }

        private func runXML(_ run: Run, forceColor: String? = nil) -> String {
            if run.br == true { return "<w:r><w:br/></w:r>" }
            if let src = run.img, !src.isEmpty { return imageRunXML(src: src, alt: run.alt ?? "") ?? plainRun("[图片：\(run.alt ?? src)]", gray: true) }
            if let index = run.math { return mathRunXML(index: index, display: run.display ?? false, tex: run.tex ?? "") }
            if let footnote = run.footnote {
                if let number = footnoteNumbers[footnote] {
                    return "<w:r><w:rPr><w:rStyle w:val=\"FootnoteReference\"/></w:rPr><w:footnoteReference w:id=\"\(number)\"/></w:r>"
                }
                return plainRun("[\(footnote)]", superscript: true, gray: true)
            }
            let text = run.t ?? ""
            guard !text.isEmpty else { return "" }
            var props = ""
            if run.code == true { props += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>" }
            if run.b == true { props += "<w:b/><w:bCs/>" }
            if run.i == true { props += "<w:i/><w:iCs/>" }
            if run.s == true { props += "<w:strike/>" }
            if let color = run.color ?? forceColor ?? (run.link == nil ? nil : "0066CC") { props += "<w:color w:val=\"\(color)\"/>" }
            if run.code == true { props += "<w:sz w:val=\"20\"/><w:szCs w:val=\"20\"/>" }
            if run.mark == true { props += "<w:highlight w:val=\"yellow\"/>" }
            if run.u == true || (run.link != nil && run.color == nil) { props += "<w:u w:val=\"single\"/>" }
            if let bg = run.bg {
                props += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(bg)\"/>"
            } else if run.code == true {
                props += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>"
            } else if run.chip == true {
                props += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EDEDF0\"/>"
            }
            if run.sup == true { props += "<w:vertAlign w:val=\"superscript\"/>" }
            if run.sub == true { props += "<w:vertAlign w:val=\"subscript\"/>" }
            let rPr = props.isEmpty ? "" : "<w:rPr>\(props)</w:rPr>"
            let parts = text.components(separatedBy: "\n")
            var out = ""
            for (index, part) in parts.enumerated() {
                if index > 0 { out += "<w:r><w:br/></w:r>" }
                guard !part.isEmpty else { continue }
                out += "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(escape(part))</w:t></w:r>"
            }
            return out.isEmpty ? "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r>" : out
        }

        private func plainRun(_ text: String, bold: Bool = false, italic: Bool = false, superscript: Bool = false, gray: Bool = false, color: String? = nil, size: Int? = nil) -> String {
            var props = ""
            if bold { props += "<w:b/>" }
            if italic { props += "<w:i/>" }
            if let color { props += "<w:color w:val=\"\(color)\"/>" } else if gray { props += "<w:color w:val=\"8E8E93\"/>" }
            if let size { props += "<w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/>" }
            if superscript { props += "<w:vertAlign w:val=\"superscript\"/>" }
            let rPr = props.isEmpty ? "" : "<w:rPr>\(props)</w:rPr>"
            return "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r>"
        }

        private func boldened(_ runs: [Run]) -> [Run] {
            runs.map { var run = $0; run.b = true; return run }
        }

        // MARK: 图片

        private func addRel(type: String, target: String, external: Bool = false) -> String {
            let id = "rId\(nextRel)"
            nextRel += 1
            rels.append((id, type, target, external))
            return id
        }

        private func linkRel(_ href: String) -> String {
            if let id = linkRelIds[href] { return id }
            let id = addRel(type: "hyperlink", target: href, external: true)
            linkRelIds[href] = id
            return id
        }

        private func mediaName(for src: String) -> String? {
            if let name = mediaNames[src] { return name }
            guard let image = images[src] else { return nil }
            let name = "image\(mediaFiles.count + 1).\(image.ext)"
            mediaFiles.append((name, image.data))
            mediaNames[src] = name
            return name
        }

        private func mediaRelId(for src: String) -> String? {
            if let id = mediaRelIds[src] { return id }
            guard let name = mediaName(for: src) else { return nil }
            let id = addRel(type: "image", target: "media/\(name)")
            mediaRelIds[src] = id
            return id
        }

        private func imageRunXML(src: String, alt: String) -> String? {
            guard let image = images[src], let rel = mediaRelId(for: src) else { return nil }
            return drawingRun(rel: rel, name: src, widthPt: image.width, heightPt: image.height, alt: alt)
        }

        private func snapshotRunXML(_ image: SnapshotImage, index: Int, alt: String) -> String? {
            guard !image.data.isEmpty, image.width >= 1, image.height >= 1 else { return nil }
            let key = "snapshot:\(index)"
            var rel = mediaRelIds[key]
            if rel == nil {
                let name = "image\(mediaFiles.count + 1).png"
                mediaFiles.append((name, image.data))
                mediaNames[key] = name
                rel = addRel(type: "image", target: "media/\(name)")
                mediaRelIds[key] = rel
            }
            guard let rel else { return nil }
            return drawingRun(rel: rel, name: key, widthPt: image.width * 0.75, heightPt: image.height * 0.75, alt: alt)
        }

        private func drawingRun(rel: String, name: String, widthPt: Double, heightPt: Double, alt: String) -> String {
            let maxWidth = 451.0
            var width = max(1, widthPt), height = max(1, heightPt)
            if width > maxWidth { height *= maxWidth / width; width = maxWidth }
            let cx = Int((width * 12700).rounded()), cy = Int((height * 12700).rounded())
            let id = nextDrawing
            nextDrawing += 1
            return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/><wp:effectExtent l="0" t="0" r="0" b="0"/><wp:docPr id="\(id)" name="图片 \(id)" descr="\(escape(alt))"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="\(escape(name))"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="\(rel)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
            """
        }

        private func mathRunXML(index: Int, display: Bool, tex: String) -> String {
            if index >= 0, index < mathImages.count, let run = snapshotRunXML(mathImages[index], index: index, alt: tex) { return run }
            let text = tex.trimmingCharacters(in: .whitespacesAndNewlines)
            return plainRun(text.isEmpty ? "公式" : text, italic: true, gray: text.isEmpty)
        }

        // MARK: 块

        private func emitBlocks(_ blocks: [Block], into out: inout String, context: Context) {
            for block in blocks { emit(block, into: &out, context: context) }
        }

        private func emit(_ block: Block, into out: inout String, context: Context) {
            switch block.k {
            case "h":
                emitHeading(block, into: &out, context: context)
            case "p":
                let indent = context.indent > 0 ? context.indent : nil
                out += paragraph(
                    runs: runsXML(block.runs ?? [], color: context.runColor),
                    style: context.paragraphStyle,
                    align: block.align ?? "",
                    after: context.compact || context.inCell ? 40 : 160,
                    line: context.compact || context.inCell ? 300 : nil,
                    leftIndent: indent
                )
            case "list":
                emitList(block, into: &out, context: context, level: context.listLevel)
            case "quote":
                var inner = Context()
                inner.indent = context.indent
                inner.compact = context.compact
                inner.inCell = context.inCell
                inner.paragraphStyle = "Quote"
                inner.runColor = "6E6E73"
                emitBlocks(block.blocks ?? [], into: &out, context: inner)
            case "callout":
                emitCallout(block, into: &out, context: context)
            case "code":
                emitCode(block, into: &out)
            case "table":
                emitTable(block, into: &out, context: context)
            case "rule":
                out += paragraph(runs: "", before: 180, after: 180, border: "<w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"D0D7DE\"/>")
            case "details":
                emitDetails(block, into: &out, context: context)
            case "image":
                emitImage(block, into: &out)
            case "math":
                var runs = ""
                if let index = block.image, index >= 0, index < mathImages.count, let run = snapshotRunXML(mathImages[index], index: index, alt: block.tex ?? "") {
                    runs = run
                } else {
                    let tex = (block.tex ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    runs = plainRun(tex.isEmpty ? "公式" : tex, italic: true)
                }
                out += paragraph(runs: runs, align: (block.display ?? true) ? "center" : "", before: 80, after: 80)
            case "mermaid":
                if let index = block.image, index >= 0, index < mermaidImages.count, let run = snapshotRunXML(mermaidImages[index], index: 100_000 + index, alt: "图表") {
                    out += paragraph(runs: run, align: "center", before: 80, after: 80)
                } else {
                    let source = (block.source ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    out += paragraph(runs: plainRun(source.isEmpty ? "[图表]" : source, italic: true, gray: true), before: 80, after: 80)
                }
            case "footnotes":
                break
            default:
                if let runs = block.runs, !runs.isEmpty {
                    out += paragraph(runs: runsXML(runs), after: context.compact ? 40 : 160)
                } else if let nested = block.blocks {
                    emitBlocks(nested, into: &out, context: context)
                }
            }
        }

        private func emitHeading(_ block: Block, into out: inout String, context: Context) {
            let level = min(max(block.level ?? 1, 1), 6)
            var bookmark = ""
            if let id = block.id, let name = anchorNames[id] {
                let bookmarkId = nextBookmarkId
                nextBookmarkId += 1
                bookmark = "<w:bookmarkStart w:id=\"\(bookmarkId)\" w:name=\"\(name)\"/><w:bookmarkEnd w:id=\"\(bookmarkId)\"/>"
            }
            let before = [360, 320, 280, 240, 200, 200][level - 1]
            out += paragraph(
                runs: bookmark + runsXML(block.runs ?? [], color: context.runColor),
                style: "Heading\(level)",
                before: before,
                after: 140,
                keepNext: true
            )
        }

        private func emitList(_ block: Block, into out: inout String, context: Context, level: Int) {
            let ordered = block.ordered ?? false
            let numId = newNumId(ordered: ordered, start: block.start ?? 1)
            let items = block.items ?? []
            for item in items {
                if let checked = item.checked {
                    let mark = checked ? "☑ " : "☐ "
                    let blocks = item.blocks
                    var first = true
                    for child in blocks {
                        if child.k == "p", first {
                            out += paragraph(
                                runs: plainRun(mark) + runsXML(child.runs ?? []),
                                align: child.align ?? "",
                                after: context.compact ? 40 : 60,
                                leftIndent: 720 * (level + 1),
                                hanging: 360
                            )
                            first = false
                        } else if child.k == "list" {
                            emitList(child, into: &out, context: context, level: level + 1)
                        } else {
                            emit(child, into: &out, context: context)
                            first = false
                        }
                    }
                    if blocks.isEmpty { out += paragraph(runs: plainRun(mark), leftIndent: 720 * (level + 1), hanging: 360) }
                } else {
                    var first = true
                    for child in item.blocks {
                        if child.k == "list" {
                            emitList(child, into: &out, context: context, level: level + 1)
                            continue
                        }
                        if child.k == "p", first {
                            out += paragraph(
                                runs: runsXML(child.runs ?? []),
                                align: child.align ?? "",
                                after: context.compact ? 40 : 60,
                                num: (numId, level),
                                keepNext: false
                            )
                            first = false
                        } else if child.k == "p" {
                            out += paragraph(runs: runsXML(child.runs ?? []), after: context.compact ? 40 : 60, leftIndent: 720 * (level + 1))
                        } else {
                            emit(child, into: &out, context: context)
                            first = false
                        }
                    }
                    if item.blocks.isEmpty { out += paragraph(runs: "", num: (numId, level)) }
                }
            }
        }

        private func emitCode(_ block: Block, into out: inout String) {
            let label = (block.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var cell = ""
            if !label.isEmpty {
                cell += paragraph(runs: plainRun(label, color: "6E7781", size: 20), before: 40, after: 20, line: 240)
            }
            cell += paragraph(runs: runsXML(block.runs ?? []), before: label.isEmpty ? 40 : 0, after: 40, line: 240)
            out += tableXML(rows: [[cell]], fills: ["F2F2F2"], leftBorder: nil, headerFill: nil, bordered: false, cellPadding: 140)
            out += paragraph(runs: "", before: 0, after: 80, line: 240)
        }

        private func emitDetails(_ block: Block, into out: inout String, context: Context) {
            let summary = block.summary ?? []
            if !summary.isEmpty {
                out += paragraph(runs: runsXML(summary, color: "6E6E73"), after: 60, keepNext: true)
            }
            var inner = context
            inner.indent = context.indent + 200
            emitBlocks(block.blocks ?? [], into: &out, context: inner)
        }

        private func emitImage(_ block: Block, into out: inout String) {
            guard let src = block.src, !src.isEmpty else { return }
            if let run = imageRunXML(src: src, alt: block.alt ?? "") {
                out += paragraph(runs: run, align: "center", before: 80, after: 80)
            } else {
                out += paragraph(runs: plainRun("[图片：\(block.alt?.isEmpty == false ? block.alt! : src)]", italic: true, gray: true), align: "center")
            }
        }

        private func emitCallout(_ block: Block, into out: inout String, context: Context) {
            let kind = block.kind ?? "note"
            let colors = Self.calloutColors[kind] ?? Self.calloutColors["note"]!
            var cell = ""
            let title = block.title ?? []
            cell += paragraph(
                runs: runsXML(boldened(title), color: colors.line),
                before: 40,
                after: 60,
                line: 300,
                keepNext: true
            )
            var inner = context
            inner.compact = true
            inner.inCell = true
            inner.indent = 0
            emitBlocks(block.blocks ?? [], into: &cell, context: inner)
            out += tableXML(
                rows: [[cell]],
                fills: [colors.fill],
                leftBorder: colors.line,
                headerFill: nil
            )
            out += paragraph(runs: "", after: 60, line: 240)
        }

        private func emitTable(_ block: Block, into out: inout String, context: Context) {
            let rows = block.rows ?? []
            guard !rows.isEmpty else { return }
            var cells: [[String]] = []
            var fills: [String?] = []
            for (rowIndex, row) in rows.enumerated() {
                var rendered: [String] = []
                for cell in row.cells {
                    var content = ""
                    var inner = context
                    inner.compact = true
                    inner.inCell = true
                    inner.indent = 0
                    if cell.blocks.isEmpty {
                        content = paragraph(runs: "", after: 40, line: 300)
                    } else {
                        var blocks = cell.blocks
                        for index in blocks.indices {
                            var child = blocks[index]
                            if child.k == "p" {
                                if (child.align ?? "").isEmpty, let align = cell.align, !align.isEmpty { child.align = align }
                                if cell.header == true { child.runs = boldened(child.runs ?? []) }
                            }
                            blocks[index] = child
                        }
                        emitBlocks(blocks, into: &content, context: inner)
                    }
                    if content.isEmpty { content = paragraph(runs: "") }
                    rendered.append(content)
                }
                cells.append(rendered)
                let isHeader = row.cells.contains { $0.header == true }
                fills.append(isHeader ? "F2F2F2" : (rowIndex % 2 == 1 ? "FAFAFA" : nil))
            }
            out += tableXML(rows: cells, fills: fills, leftBorder: nil, headerFill: nil)
            out += paragraph(runs: "", after: 80, line: 240)
        }

        private func tableXML(rows: [[String]], fills: [String?], leftBorder: String?, headerFill: String?, bordered: Bool = true, cellPadding: Int = 120) -> String {
            let columns = max(1, rows.map(\.count).max() ?? 1)
            let width = Self.contentWidth / columns
            var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblLayout w:type=\"autofit\"/>"
            if let leftBorder {
                xml += "<w:tblBorders><w:left w:val=\"single\" w:sz=\"18\" w:space=\"0\" w:color=\"\(leftBorder)\"/><w:top w:val=\"nil\"/><w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/><w:insideH w:val=\"nil\"/><w:insideV w:val=\"nil\"/></w:tblBorders>"
            } else if bordered {
                xml += "<w:tblBorders><w:top w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/><w:left w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/><w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/><w:right w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/><w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/><w:insideV w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/></w:tblBorders>"
            } else {
                xml += "<w:tblBorders><w:top w:val=\"nil\"/><w:left w:val=\"nil\"/><w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/><w:insideH w:val=\"nil\"/><w:insideV w:val=\"nil\"/></w:tblBorders>"
            }
            xml += "<w:tblCellMar><w:top w:w=\"\(cellPadding)\" w:type=\"dxa\"/><w:left w:w=\"\(cellPadding)\" w:type=\"dxa\"/><w:bottom w:w=\"\(cellPadding)\" w:type=\"dxa\"/><w:right w:w=\"\(cellPadding)\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr>"
            xml += "<w:tblGrid>" + Array(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns).joined() + "</w:tblGrid>"
            for (rowIndex, row) in rows.enumerated() {
                xml += "<w:tr>"
                if rowIndex == 0 { xml += "<w:trPr><w:tblHeader/><w:cantSplit/></w:trPr>" }
                else { xml += "<w:trPr><w:cantSplit/></w:trPr>" }
                for cell in row {
                    var tcPr = "<w:tcW w:w=\"0\" w:type=\"auto\"/>"
                    if let fill = fills.indices.contains(rowIndex) ? fills[rowIndex] : headerFill {
                        tcPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/>"
                    }
                    tcPr += "<w:vAlign w:val=\"top\"/>"
                    xml += "<w:tc><w:tcPr>\(tcPr)</w:tcPr>\(cell)</w:tc>"
                }
                xml += "</w:tr>"
            }
            xml += "</w:tbl>"
            return xml
        }

        private func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }

        // MARK: 固定样式

        private static let settingsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:zoom w:percent="100"/><w:defaultTabStop w:val="720"/><w:characterSpacingControl w:val="doNotCompress"/><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
        """

        private static let fontTableXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:fonts xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:font w:name="PingFang SC"><w:altName w:val="苹方"/><w:charset w:val="86"/><w:family w:val="swiss"/><w:pitch w:val="variable"/></w:font><w:font w:name="Menlo"><w:charset w:val="00"/><w:family w:val="modern"/><w:pitch w:val="fixed"/></w:font></w:fonts>
        """

        private static let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="PingFang SC" w:hAnsi="PingFang SC" w:eastAsia="PingFang SC" w:cs="Arial"/><w:sz w:val="24"/><w:szCs w:val="24"/><w:color w:val="1D1D1F"/><w:lang w:val="en-US" w:eastAsia="zh-CN"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="360" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="360" w:after="140"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="48"/><w:szCs w:val="48"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:pBdr><w:bottom w:val="single" w:sz="4" w:space="4" w:color="D0D7DE"/></w:pBdr><w:spacing w:before="320" w:after="140"/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="280" w:after="120"/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="30"/><w:szCs w:val="30"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading4"><w:name w:val="heading 4"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="240" w:after="100"/><w:outlineLvl w:val="3"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading5"><w:name w:val="heading 5"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="200" w:after="80"/><w:outlineLvl w:val="4"/></w:pPr><w:rPr><w:b/><w:bCs/><w:color w:val="6E6E73"/><w:sz w:val="23"/><w:szCs w:val="23"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading6"><w:name w:val="heading 6"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="200" w:after="80"/><w:outlineLvl w:val="5"/></w:pPr><w:rPr><w:b/><w:bCs/><w:color w:val="6E6E73"/><w:sz w:val="23"/><w:szCs w:val="23"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="10" w:color="D0D7DE"/></w:pBdr><w:spacing w:before="100" w:after="100"/><w:ind w:left="240"/></w:pPr><w:rPr><w:color w:val="6E6E73"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="FootnoteText"><w:name w:val="footnote text"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="40" w:line="260" w:lineRule="auto"/></w:pPr><w:rPr><w:sz w:val="20"/><w:szCs w:val="20"/><w:color w:val="6E6E73"/></w:rPr></w:style><w:style w:type="character" w:styleId="FootnoteReference"><w:name w:val="footnote reference"/><w:rPr><w:vertAlign w:val="superscript"/></w:rPr></w:style><w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0066CC"/><w:u w:val="single"/></w:rPr></w:style></w:styles>
        """
    }
}

/// 最小 ZIP 写入器：仅支持 deflate / store，足够写 docx。
enum ZipArchive {
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value & 1) != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var value: UInt32 = 0xFFFF_FFFF
        for byte in data { value = crcTable[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        return value ^ 0xFFFF_FFFF
    }

    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        let capacity = data.count + max(1024, data.count / 64)
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { destination -> Int in
            guard let dst = destination.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return data.withUnsafeBytes { source -> Int in
                guard let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        output.count = written
        return output.count < data.count ? output : nil
    }

    static func archive(_ entries: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        var offset = 0
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = 0x5A21 // 2025-01-01

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let compressed = deflate(entry.data)
            let method: UInt16 = compressed == nil ? 0 : 8
            let payload = compressed ?? entry.data
            let flags: UInt16 = 0x0800
            let size = UInt32(entry.data.count)
            let compressedSize = UInt32(payload.count)

            append(&output, UInt32(0x0403_4B50))
            append(&output, UInt16(20))
            append(&output, flags)
            append(&output, method)
            append(&output, dosTime)
            append(&output, dosDate)
            append(&output, crc)
            append(&output, compressedSize)
            append(&output, size)
            append(&output, UInt16(name.count))
            append(&output, UInt16(0))
            output.append(name)
            output.append(payload)

            append(&central, UInt32(0x0201_4B50))
            append(&central, UInt16(20))
            append(&central, UInt16(20))
            append(&central, flags)
            append(&central, method)
            append(&central, dosTime)
            append(&central, dosDate)
            append(&central, crc)
            append(&central, compressedSize)
            append(&central, size)
            append(&central, UInt16(name.count))
            append(&central, UInt16(0))
            append(&central, UInt16(0))
            append(&central, UInt16(0))
            append(&central, UInt16(0))
            append(&central, UInt32(0))
            append(&central, UInt32(offset))
            central.append(name)

            offset += 30 + name.count + payload.count
        }

        let centralOffset = UInt32(output.count)
        output.append(central)
        append(&output, UInt32(0x0605_4B50))
        append(&output, UInt16(0))
        append(&output, UInt16(0))
        append(&output, UInt16(entries.count))
        append(&output, UInt16(entries.count))
        append(&output, UInt32(central.count))
        append(&output, centralOffset)
        append(&output, UInt16(0))
        return output
    }

    private static func append<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
