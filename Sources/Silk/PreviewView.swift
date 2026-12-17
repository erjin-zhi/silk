import AppKit
import UniformTypeIdentifiers
import WebKit

struct PreviewContext {
    let line: Int, selected: Bool, range: NSRange?
    init?(_ value: Any?, source: String) {
        guard let info = value as? [String: Any], let line = info["line"] as? Int, line >= 0, let selected = info["selected"] as? Bool else { return nil }
        self.line = line; self.selected = selected
        guard selected, let loc = info["location"] as? Int, let len = info["length"] as? Int, loc >= 0, len > 0, loc <= source.utf16.count - len else { range = nil; return }
        let cand = NSRange(location: loc, length: len)
        range = (Range(cand, in: source).map { $0.lowerBound.samePosition(in: source) != nil && $0.upperBound.samePosition(in: source) != nil } ?? false) ? cand : nil
    }
}

enum ViewMode: String { case read, split, source }

@MainActor
final class PreviewController: NSObject, WKNavigationDelegate {
    private static var spare: (webView: PreviewWebView, proxy: MessageProxy, ready: Bool)?
    let webView: PreviewWebView
    private let proxy: MessageProxy
    var onScroll: ((Double) -> Void)?, onClick: ((Int) -> Void)?, onSelection: ((_ selection: SelectionRects?, _ same: Bool) -> Void)?, onLink: ((URL, String?) -> Void)?, onReady: (() -> Void)?
    private(set) var ready = false
    private var pendingDocument: (text: String, base: URL, line: Double, hash: String?)?, lastDocument: (text: String, base: URL)?
    private var mode: ViewMode = .read, generation = 0, updateInFlight = false, pendingUpdate: String?, sentText: NSString?, scrollInFlight = false, pendingScroll: Double?, lastHighlightedLine: Int?

    override init() {
        let pooled = Self.spare; Self.spare = nil
        let (wv, p, r) = pooled ?? { let x = Self.makeWebView(); return (x.0, x.1, false) }()
        webView = wv; proxy = p; ready = r; p.onSpareReady = nil; super.init(); proxy.target = self; webView.navigationDelegate = self
    }

    private static func makeWebView() -> (PreviewWebView, MessageProxy) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(AppSchemeHandler.shared, forURLScheme: "silk"); config.setURLSchemeHandler(FileSchemeHandler.shared, forURLScheme: "silk-file")
        config.suppressesIncrementalRendering = false; config.preferences.isElementFullscreenEnabled = false
        let proxy = MessageProxy(); config.userContentController.add(proxy, name: "silk")
        let wv = PreviewWebView(frame: .zero, configuration: config)
        wv.allowsMagnification = true; wv.allowsBackForwardNavigationGestures = false; wv.setAccessibilityLabel("Markdown 预览")
        wv.load(URLRequest(url: URL(string: "silk://app/index.html")!)); return (wv, proxy)
    }

    private static func warmSpareIfNeeded() {
        guard spare == nil else { return }; let (wv, proxy) = makeWebView(); spare = (wv, proxy, false)
        proxy.onSpareReady = { [weak wv] in if let cur = spare, let wv, cur.webView === wv { spare = (cur.webView, cur.proxy, true) } }
    }

    func contextTarget(source: String, current: Bool = false, completion: @escaping (PreviewContext?) -> Void) {
        guard ready else { return completion(nil) }
        webView.callAsyncJavaScript(current ? "return silk.selectionTarget(source)" : "return silk.contextTarget(source)", arguments: ["source": source], in: nil, in: .page) { completion(PreviewContext(try? $0.get(), source: source)) }
    }

    func setDocument(_ text: String, base: URL, line: Double = 0, hash: String? = nil) {
        lastDocument = (text, base); generation += 1; pendingUpdate = nil; updateInFlight = false; lastHighlightedLine = nil
        guard ready else { pendingDocument = (text, base, line, hash); return }
        sentText = text as NSString; let started = CACurrentMediaTime()
        webView.callAsyncJavaScript("const s = silk.setDocument(text, base, line); if (hash) silk.scrollToId(hash); return s.ms",
                                    arguments: ["text": text, "base": Self.baseURL(for: base), "line": line, "hash": hash ?? NSNull()], in: nil, in: .page) { r in
            if DebugHooks.enabled { DebugHooks.log(String(format: "预览渲染：%d 字，JS %.1f ms，往返 %.1f ms", (text as NSString).length, (try? r.get() as? Double) ?? -1, (CACurrentMediaTime() - started) * 1000)) }
        }
    }

    func update(_ text: String) {
        lastDocument?.text = text; guard ready else { pendingDocument?.text = text; return }
        if updateInFlight { pendingUpdate = text; return }; updateInFlight = true; lastHighlightedLine = nil
        let gen = generation, started = CACurrentMediaTime(), new = text as NSString
        let (body, args): (String, [String: Any]) = if let old = sentText, let e = Self.difference(old, new) {
            ("return silk.edit(start, removed, inserted).ms", ["start": e.start, "removed": e.removed, "inserted": new.substring(with: e.inserted)])
        } else { ("return silk.update(text).ms", ["text": text]) }
        sentText = new
        webView.callAsyncJavaScript(body, arguments: args, in: nil, in: .page) { [weak self] r in
            if DebugHooks.enabled { DebugHooks.log(String(format: "增量更新：JS %.1f ms，往返 %.1f ms", (try? r.get() as? Double) ?? -1, (CACurrentMediaTime() - started) * 1000)) }
            if case .failure = r { self?.sentText = nil }; guard let self, gen == self.generation else { return }
            self.updateInFlight = false; if let next = self.pendingUpdate { self.pendingUpdate = nil; self.update(next) }
        }
    }

    @inline(__always) nonisolated private static func scanDiff<T: Equatable>(_ a: UnsafePointer<T>, _ b: UnsafePointer<T>, _ oldLen: Int, _ newLen: Int) -> (Int, Int)? {
        let limit = min(oldLen, newLen); var p = 0, s = 0
        while p < limit && a[p] == b[p] { p += 1 }
        if p == oldLen && p == newLen { return nil }
        while s < limit - p && a[oldLen - 1 - s] == b[newLen - 1 - s] { s += 1 }
        return (p, s)
    }

    nonisolated static func difference(_ old: NSString, _ new: NSString) -> (start: Int, removed: Int, inserted: NSRange)? {
        let oldLen = old.length, newLen = new.length, limit = min(oldLen, newLen)
        var prefix = 0, suffix = 0
        if let p1 = CFStringGetCharactersPtr(old as CFString), let p2 = CFStringGetCharactersPtr(new as CFString) {
            guard let (p, s) = scanDiff(p1, p2, oldLen, newLen) else { return nil }; prefix = p; suffix = s
        } else if let c1 = CFStringGetCStringPtr(old as CFString, CFStringBuiltInEncodings.macRoman.rawValue), let c2 = CFStringGetCStringPtr(new as CFString, CFStringBuiltInEncodings.macRoman.rawValue) {
            guard let (p, s) = scanDiff(c1, c2, oldLen, newLen) else { return nil }; prefix = p; suffix = s
        } else {
            let chunk = 4096
            withUnsafeTemporaryAllocation(of: unichar.self, capacity: chunk * 2) { buf in
                let a = buf.baseAddress!, b = a.advanced(by: chunk)
                scanP: while prefix < limit {
                    let n = min(chunk, limit - prefix)
                    old.getCharacters(a, range: NSRange(location: prefix, length: n)); new.getCharacters(b, range: NSRange(location: prefix, length: n))
                    if memcmp(a, b, n * 2) == 0 { prefix += n; continue }
                    for i in 0..<n where a[i] != b[i] { prefix += i; break scanP }
                }
                if prefix == oldLen && prefix == newLen { return }
                let maxSuf = limit - prefix
                scanS: while suffix < maxSuf {
                    let n = min(chunk, maxSuf - suffix)
                    old.getCharacters(a, range: NSRange(location: oldLen - suffix - n, length: n)); new.getCharacters(b, range: NSRange(location: newLen - suffix - n, length: n))
                    if memcmp(a, b, n * 2) == 0 { suffix += n; continue }
                    for i in stride(from: n - 1, through: 0, by: -1) where a[i] != b[i] { suffix += n - 1 - i; break scanS }
                }
            }
            if prefix == oldLen && prefix == newLen { return nil }
        }
        if prefix > 0, prefix < newLen, CFStringIsSurrogateLowCharacter(new.character(at: prefix)) { prefix -= 1 }
        if suffix > 0, newLen - suffix > prefix, CFStringIsSurrogateLowCharacter(new.character(at: newLen - suffix)) { suffix -= 1 }
        return (prefix, oldLen - prefix - suffix, NSRange(location: prefix, length: newLen - prefix - suffix))
    }

    func scrollToLine(_ line: Double) {
        guard ready else { return }; if scrollInFlight { pendingScroll = line; return }; scrollInFlight = true
        call("silk.scrollToLine(line)", ["line": line]) { [weak self] in guard let self else { return }; self.scrollInFlight = false; if let next = self.pendingScroll { self.pendingScroll = nil; self.scrollToLine(next) } }
    }
    func scrollToId(_ id: String) { if ready { call("silk.scrollToId(id)", ["id": id]) } }
    func reveal(line: Int) { if ready { call("silk.reveal(line)", ["line": line]) } }
    func setZoom(_ zoom: CGFloat) { webView.pageZoom = zoom }
    func highlightLine(_ line: Int) { guard ready, line != lastHighlightedLine else { return }; lastHighlightedLine = line; call("silk.highlightLine(line)", ["line": line]) }
    func setMode(_ mode: ViewMode) { self.mode = mode; lastHighlightedLine = nil; if ready { call("silk.setMode(mode)", ["mode": mode.rawValue]) } }
    func topLine(_ completion: @escaping (Double) -> Void) { guard ready else { return completion(0) }; webView.callAsyncJavaScript("return silk.topLine()", arguments: [:], in: nil, in: .page) { completion((try? $0.get() as? Double) ?? 0) } }

    func exportBody(_ completion: @escaping (Result<HTMLExport.Body, any Error>) -> Void) {
        guard ready else { return completion(.failure(CocoaError(.featureUnsupported))) }
        let latest = lastDocument?.text; if let latest { pendingUpdate = nil; sentText = latest as NSString }
        webView.callAsyncJavaScript("return await silk.exportHTML(text)", arguments: ["text": latest ?? NSNull()], in: nil, in: .page) { result in
            switch result {
            case .success(let val):
                guard let d = val as? [String: Any], let html = d["html"] as? String else { return completion(.failure(CocoaError(.coderReadCorrupt))) }
                completion(.success(HTMLExport.Body(html: html, title: d["title"] as? String ?? "", math: d["math"] as? Bool ?? false)))
            case .failure(let err): completion(.failure(err))
            }
        }
    }

    func exportWord(_ completion: @escaping (Result<WordExport.Payload, any Error>) -> Void) {
        guard ready else { return completion(.failure(CocoaError(.featureUnsupported))) }
        let latest = lastDocument?.text; if let latest { pendingUpdate = nil; sentText = latest as NSString }
        webView.callAsyncJavaScript("return await silk.wordDocument(text)", arguments: ["text": latest ?? NSNull()], in: nil, in: .page) { result in
            switch result {
            case .success(let value):
                guard let json = value as? String, let data = json.data(using: .utf8) else { return completion(.failure(CocoaError(.coderReadCorrupt))) }
                do { completion(.success(try JSONDecoder().decode(WordExport.Payload.self, from: data))) }
                catch { completion(.failure(error)) }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func call(_ body: String, _ arguments: [String: Any], completion: (() -> Void)? = nil) {
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { if case .failure(let e) = $0 { NSLog("Silk preview: \(e.localizedDescription)") }; completion?() }
    }
    static func baseURL(for directory: URL) -> String {
        var c = URLComponents(); c.scheme = "silk-file"; c.host = ""; c.path = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"; return c.url?.absoluteString ?? "silk-file:///"
    }

    fileprivate func receive(_ body: Any) {
        guard let msg = body as? [String: Any], let type = msg["type"] as? String else { return }
        switch type {
        case "ready":
            DebugHooks.log("预览页就绪"); ready = true; setMode(mode); onReady?()
            if let doc = pendingDocument { pendingDocument = nil; setDocument(doc.text, base: doc.base, line: doc.line, hash: doc.hash) }
            Self.warmSpareIfNeeded(); DispatchQueue.main.async { PrintRenderer.warmPoolIfNeeded() }
        case "scroll": if let line = msg["line"] as? Double { onScroll?(line) }
        case "click": if let line = msg["line"] as? Int { onClick?(line) }
        case "link": if let href = msg["href"] as? String, let url = URL(string: href) { onLink?(url, msg["wiki"] as? String) }
        case "selection":
            guard let x = msg["x"] as? Double, let y = msg["y"] as? Double, let h = msg["height"] as? Double else { onSelection?(nil, false); return }
            // 网页的视口从工具栏下沿（obscuredContentInsets）开始，换算成视图坐标要加上这段偏移。
            let z = webView.pageZoom, inset = webView.obscuredContentInsets, ox = inset.left, oy = inset.top
            let end = NSRect(x: ox + x * z - 1, y: oy + y * z, width: 1, height: h * z)
            let box = [msg["left"], msg["top"], msg["right"], msg["bottom"]].compactMap { $0 as? Double }
            let bounds = box.count == 4 ? NSRect(x: ox + box[0] * z, y: oy + box[1] * z, width: (box[2] - box[0]) * z, height: (box[3] - box[1]) * z) : end
            onSelection?(SelectionRects(end: end, bounds: bounds), msg["same"] as? Bool ?? false)
        case "copy": if let t = msg["text"] as? String { copyToPasteboard(t) }
        default: break
        }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(a.request.url?.scheme == "silk" ? .allow : .cancel) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { ready = false; sentText = nil; if let doc = lastDocument { pendingDocument = (doc.text, doc.base, 0, nil) }; w.reload() }
}

final class PreviewWebView: WKWebView {
    var onContextMenu: ((NSMenu) -> Void)?; private(set) var lastContextPoint: NSPoint?
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { super.willOpenMenu(menu, with: event); lastContextPoint = convert(event.locationInWindow, from: nil); onContextMenu?(menu) }
    override func mouseMoved(with e: NSEvent) { if SelectionAIButton.covers(self, at: e.locationInWindow) { return NSCursor.arrow.set() }; super.mouseMoved(with: e) }
    override func cursorUpdate(with e: NSEvent) { if SelectionAIButton.covers(self, at: e.locationInWindow) { return NSCursor.arrow.set() }; super.cursorUpdate(with: e) }
    func setContextPoint(_ point: NSPoint) { lastContextPoint = point }
    /// 去掉工具栏遮住的部分后、真正能看到网页内容的区域。
    var unobscuredBounds: NSRect {
        let i = obscuredContentInsets
        return NSRect(x: bounds.minX + i.left, y: bounds.minY + i.top, width: max(0, bounds.width - i.left - i.right), height: max(0, bounds.height - i.top - i.bottom))
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyBackground() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); applyBackground() }
    func applyBackground() { var c = NSColor.textBackgroundColor; effectiveAppearance.performAsCurrentDrawingAppearance { c = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? c }; underPageBackgroundColor = c }
}

@MainActor private final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: PreviewController?; var onSpareReady: (() -> Void)?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { if let target { target.receive(m.body) } else if (m.body as? [String: Any])?["type"] as? String == "ready" { onSpareReady?() } }
}

@MainActor private final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = AppSchemeHandler(); private var cache: [String: (Data, String)] = [:]
    func webView(_ w: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let root = Resources.previewDirectory else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        if let hit = cache[url.path] { return respond(task, url: url, contentType: hit.1, data: hit.0) }
        let file = root.appending(path: url.path).standardizedFileURL, rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard file.path.hasPrefix(rootPrefix), let data = try? Data(contentsOf: file) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let ct = contentType(for: file); cache[url.path] = (data, ct); respond(task, url: url, contentType: ct, data: data)
    }
    func webView(_ w: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor private final class FileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = FileSchemeHandler()
    func webView(_ w: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let file = URL(fileURLWithPath: url.path)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        respond(task, url: url, contentType: contentType(for: file), data: data)
    }
    func webView(_ w: WKWebView, stop task: any WKURLSchemeTask) {}
}

private func contentType(for file: URL) -> String {
    let ext = file.pathExtension.lowercased()
    let mime = ["js": "text/javascript", "css": "text/css", "html": "text/html", "svg": "image/svg+xml", "woff2": "font/woff2"][ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    return (mime.hasPrefix("text/") || mime == "image/svg+xml") ? "\(mime); charset=utf-8" : mime
}
@MainActor private func respond(_ task: any WKURLSchemeTask, url: URL, contentType: String, data: Data) {
    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType, "Content-Length": "\(data.count)"])!); task.didReceive(data); task.didFinish()
}

enum Resources {
    static let previewDirectory = directory("Preview")
    static func directory(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: nil) { return url.standardizedFileURL }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources").appending(path: name)
        return FileManager.default.fileExists(atPath: src.path) ? src.standardizedFileURL : nil
    }
}
