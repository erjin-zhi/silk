import AppKit
import Synchronization
import UniformTypeIdentifiers
import WebKit

enum HTMLExport {
    struct Body { var html: String; var title: String; var math: Bool }
    private struct StyleCache: Sendable { var styleMtime: Date?; var lightCSS: String?; var katexMtime: Date?; var fontsMtime: Date?; var katexCSS: String? }
    private static let styleCache = Mutex<[URL: StyleCache]>([:])

    static func document(_ body: Body, fallbackTitle: String, resources: URL? = Resources.previewDirectory, destination: URL? = nil, embedFiles: Bool = true) -> String {
        let title = body.title.isEmpty ? fallbackTitle : body.title
        var styles: [String] = []
        if body.math, let resources, let katex = cachedCSS(in: resources, katex: true) { styles.append(katex) }
        if let resources, let css = cachedCSS(in: resources, katex: false) { styles.append(css) }
        styles.append(extraCSS)
        let content = embedFiles ? embedLocalFiles(in: body.html, destination: destination) : body.html
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="generator" content="Silk">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <title>\(escape(title))</title>
        \(styles.map { "<style>\n\($0)\n</style>" }.joined(separator: "\n"))
        </head>
        <body data-mode="read"><main class="markdown-body">
        \(content)
        </main></body>
        </html>

        """
    }

    private static func cachedCSS(in res: URL, katex: Bool) -> String? {
        let file = res.appending(path: katex ? "katex/katex.min.css" : "style.css")
        let m = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let fm = katex ? (try? res.appending(path: "katex/fonts").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate : nil
        if let hit = styleCache.withLock({ $0[res] }) {
            if katex, let css = hit.katexCSS, hit.katexMtime == m, hit.fontsMtime == fm { return css }
            if !katex, let css = hit.lightCSS, hit.styleMtime == m { return css }
        }
        guard let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let css = katex ? embedFonts(in: raw, base: res.appending(path: "katex")) : lightStylesheet(raw)
        styleCache.withLock {
            var e = $0[res] ?? StyleCache(); if katex { e.katexMtime = m; e.fontsMtime = fm; e.katexCSS = css } else { e.styleMtime = m; e.lightCSS = css }; $0[res] = e
        }
        return css
    }

    static let contentSecurityPolicy = "default-src 'none'; script-src 'none'; object-src 'none'; frame-src 'none'; style-src 'unsafe-inline'; font-src data:; img-src * data: blob: file:; media-src * data: blob: file:"
    static let extraCSS = ":root { color-scheme: light; -webkit-print-color-adjust: exact; print-color-adjust: exact; }\n.markdown-body { padding: 48px 48px 72px; }\n.copy-btn { display: none; }\n@media print { .markdown-body { padding: 0; } h1, h2, h3, h4, h5, h6, .blk-h { break-after: avoid; } pre { white-space: pre-wrap; overflow: visible; } table, .katex-display { overflow: visible; } }"

    private static let lightPalette: [String: String] = {
        let colors: [String: NSColor] = [
            "label": .labelColor, "secondary-label": .secondaryLabelColor, "tertiary-label": .tertiaryLabelColor, "quaternary-label": .quaternaryLabelColor,
            "text-background": .textBackgroundColor, "text": .textColor, "separator": .separatorColor, "link": .linkColor, "control-accent": .systemBlue,
            "blue": .systemBlue, "green": .systemGreen, "purple": .systemPurple, "orange": .systemOrange, "red": .systemRed, "teal": .systemTeal,
            "indigo": .systemIndigo, "gray": .systemGray, "yellow": .systemYellow, "pink": .systemPink, "brown": .systemBrown, "mint": .systemMint, "cyan": .systemCyan,
        ]
        var out: [String: String] = [:]
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            for (name, c) in colors {
                guard let rgb = c.usingColorSpace(.sRGB) else { continue }
                let r = Int((rgb.redComponent * 255).rounded()), g = Int((rgb.greenComponent * 255).rounded()), b = Int((rgb.blueComponent * 255).rounded())
                out[name] = rgb.alphaComponent >= 0.999 ? String(format: "#%02x%02x%02x", r, g, b) : String(format: "rgba(%d, %d, %d, %.3f)", r, g, b, rgb.alphaComponent)
            }
        }
        return out
    }()

    static func lightStylesheet(_ css: String) -> String {
        var names: [String] = [], seen = Set<String>()
        let replaced = css.replacing(/-apple-system-([a-z][a-z-]*)/) { m in let n = String(m.1); if seen.insert(n).inserted { names.append(n) }; return "var(--sys-\(n))" }
        return ":root {\n" + names.map { "  --sys-\($0): \(lightPalette[$0] ?? "currentColor");" }.joined(separator: "\n") + "\n}\n" + removingDarkRules(replaced)
    }

    static func removingDarkRules(_ css: String) -> String {
        var res = css
        while let start = res.range(of: "@media (prefers-color-scheme: dark)") ?? res.range(of: "@media(prefers-color-scheme:dark)") {
            guard let open = res[start.upperBound...].firstIndex(of: "{") else { break }
            var depth = 0, idx = open, end: String.Index?
            while idx < res.endIndex {
                if res[idx] == "{" { depth += 1 } else if res[idx] == "}" { depth -= 1; if depth == 0 { end = res.index(after: idx); break } }
                idx = res.index(after: idx)
            }
            guard let end else { break }; res.removeSubrange(start.lowerBound..<end)
        }
        return res
    }

    private static func embedFonts(in css: String, base: URL) -> String {
        css.replacing(/url\((fonts\/[A-Za-z0-9_\-]+\.woff2)\)/) { m in
            guard let data = try? Data(contentsOf: base.appending(path: String(m.1))) else { return String(m.0) }
            return "url(data:font/woff2;base64,\(data.base64EncodedString()))"
        }
    }

    static func embedLocalFiles(in html: String, maxSize: Int = 25 << 20, destination: URL? = nil) -> String {
        var copy = html
        guard copy.withUTF8({ buf in buf.baseAddress.map { memmem($0, buf.count, "silk-file://", 12) != nil } ?? false }) else { return html }
        let needle = "silk-file://"; guard var hit = html.range(of: needle) else { return html }
        var out = String(); out.reserveCapacity(html.utf8.count); var cursor = html.startIndex, encoded: [String: String] = [:]
        while true {
            let attrStart: String.Index?, attr: String
            if let q = html.index(hit.lowerBound, offsetBy: -5, limitedBy: cursor), html[q..<hit.lowerBound] == "src=\"" { attrStart = q; attr = "src" }
            else if let q = html.index(hit.lowerBound, offsetBy: -6, limitedBy: cursor), html[q..<hit.lowerBound] == "href=\"" { attrStart = q; attr = "href" }
            else { attrStart = nil; attr = "" }
            if let attrStart, let close = html[hit.upperBound...].firstIndex(of: "\"") {
                out.append(contentsOf: html[cursor..<attrStart])
                let raw = String(html[hit.upperBound..<close]).replacingOccurrences(of: "&amp;", with: "&")
                if let url = URL(string: needle + raw), !url.path.isEmpty {
                    let file = URL(fileURLWithPath: url.path)
                    if attr == "src", let cached = encoded[file.path] { out.append("src=\"\(cached)\"") }
                    else if attr == "src", ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max) <= maxSize, let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
                        let uri = "data:\(UTType(filenameExtension: file.pathExtension.lowercased())?.preferredMIMEType ?? "application/octet-stream");base64,\(data.base64EncodedString())"
                        encoded[file.path] = uri; out.append("src=\"\(uri)\"")
                    } else {
                        var addr = destination.map { relativePath(from: $0.deletingLastPathComponent(), to: file) } ?? file.absoluteString
                        if let q = url.query(percentEncoded: true) { addr += "?" + q }; if let f = url.fragment(percentEncoded: true) { addr += "#" + f }
                        out.append("\(attr)=\"\(escape(addr))\"")
                    }
                } else { out.append(contentsOf: html[attrStart...close]) }
                cursor = html.index(after: close)
            } else { out.append(contentsOf: html[cursor..<hit.upperBound]); cursor = hit.upperBound }
            guard let next = html.range(of: needle, range: cursor..<html.endIndex) else { break }; hit = next
        }
        out.append(contentsOf: html[cursor...]); return out
    }

    static func relativePath(from directory: URL, to file: URL) -> String {
        let from = directory.standardizedFileURL.pathComponents, to = file.standardizedFileURL.pathComponents
        var common = 0; while common < min(from.count, to.count), from[common] == to[common] { common += 1 }
        var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "/?#;")
        let parts = Array(repeating: "..", count: from.count - common) + to[common...].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

@MainActor
final class PrintRenderer: NSObject, WKNavigationDelegate {
    private static var pool: [PrintRenderer] = []
    let webView: WKWebView
    private var loaded: CheckedContinuation<Void, any Error>?, loadedHTML: String?, crashed = false, activeNav: WKNavigation?
    var finished: ((Bool) -> Void)?

    static func warmPoolIfNeeded() { guard pool.isEmpty else { return }; let r = PrintRenderer(); r.webView.loadHTMLString("", baseURL: nil); pool.append(r) }
    static func checkout(preferHTML html: String? = nil) -> PrintRenderer {
        if let html, let idx = pool.firstIndex(where: { $0.loadedHTML == html }) { return pool.remove(at: idx) }
        return pool.isEmpty ? PrintRenderer() : pool.removeLast()
    }
    private static let defaultSize = NSSize(width: 820, height: 1100)
    static func recycle(_ r: PrintRenderer) {
        if !r.crashed, r.loaded == nil, pool.count < 2 {
            if r.webView.frame.size != defaultSize { r.webView.setFrameSize(defaultSize) }
            pool.append(r)
        }
    }

    override init() {
        let config = WKWebViewConfiguration(); config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 1100), configuration: config)
        webView.appearance = NSAppearance(named: .aqua); super.init(); webView.navigationDelegate = self
    }

    @discardableResult
    func load(_ html: String, template: ImageTemplate? = nil, paginated: Bool = true, reuseIfSame: Bool = false) async throws -> Int {
        try Task.checkCancellation()
        let fresh = !(reuseIfSame && loadedHTML == html && !crashed)
        if fresh {
            loadedHTML = nil
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in loaded = cont; activeNav = webView.loadHTMLString(html, baseURL: nil) }
            } onCancel: { Task { @MainActor in self.webView.stopLoading(); self.activeNav = nil; self.loaded?.resume(throwing: CancellationError()); self.loaded = nil } }
            try Task.checkCancellation(); loadedHTML = html
        }
        if let template { return try await ImageExport.apply(template, to: webView, paginated: paginated, waitMedia: fresh) }
        if fresh { _ = try? await webView.callAsyncJavaScript("for (const i of document.images) i.loading='eager'; await document.fonts.ready; await Promise.all([...document.images].map(i=>i.decode().catch(()=>{}))); return true;", contentWorld: .defaultClient) }
        else if reuseIfSame { _ = try? await ImageExport.clearTemplate(from: webView) }
        return 0
    }

    func a4PDF(html: String, template: ImageTemplate?, for window: NSWindow) async throws -> Data {
        try await load(html, template: template, paginated: true, reuseIfSame: true)
        let folder = FileManager.default.temporaryDirectory.appending(path: "Silk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "preview.pdf")
        let ok = await withCheckedContinuation { cont in run(for: window, pdf: url, paperSize: NSSize(width: 595, height: 842)) { cont.resume(returning: $0) } }
        try Task.checkCancellation(); guard ok else { throw CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: url)
    }

    func run(for window: NSWindow, pdf: URL?, paperSize: NSSize? = nil, done: @escaping (Bool) -> Void) {
        if webView.frame.size != Self.defaultSize { webView.setFrameSize(Self.defaultSize) }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        if let paperSize { info.orientation = .portrait; info.paperSize = paperSize }
        info.topMargin = 48; info.bottomMargin = 48; info.leftMargin = 48; info.rightMargin = 48; info.isVerticallyCentered = false
        if let pdf { info.jobDisposition = .save; info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdf }
        let op = webView.printOperation(with: info); op.view?.frame = webView.bounds; op.jobTitle = window.title
        if pdf != nil { op.showsPrintPanel = false; op.showsProgressPanel = false }
        finished = done; op.runModal(for: window, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    @objc nonisolated func printOperationDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) { DispatchQueue.main.async { MainActor.assumeIsolated { self.finished?(success); self.finished = nil } } }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { crashed = true; loadedHTML = nil; activeNav = nil; loaded?.resume(throwing: WKError(.webContentProcessTerminated)); loaded = nil }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { if n === activeNav { loaded?.resume(); loaded = nil } }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: any Error) { if n === activeNav { loaded?.resume(throwing: e); loaded = nil } }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: any Error) { if n === activeNav { loaded?.resume(throwing: e); loaded = nil } }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(a.navigationType == .other ? .allow : .cancel) }
}
