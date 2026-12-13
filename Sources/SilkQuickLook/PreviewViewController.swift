import AppKit
import QuickLookUI
import UniformTypeIdentifiers
import WebKit

@objc(SilkPreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController, WKNavigationDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!, ready = false, waiters: [CheckedContinuation<Void, Never>] = []

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(SchemeHandler.app, forURLScheme: "silk")
        config.setURLSchemeHandler(SchemeHandler.file, forURLScheme: "silk-file")
        config.userContentController.add(WeakHandler(self), name: "silk")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        webView.navigationDelegate = self; webView.setValue(false, forKey: "drawsBackground"); view = webView
        webView.load(URLRequest(url: URL(string: "silk://app/index.html")!))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        _ = view; let text = try Self.read(url)
        if !ready {
            await withCheckedContinuation { cont in
                waiters.append(cont)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.markReady() } }
            }
        }
        var c = URLComponents(); c.scheme = "silk-file"; c.host = ""
        let dir = url.deletingLastPathComponent().path; c.path = dir.hasSuffix("/") ? dir : dir + "/"
        _ = try? await webView.callAsyncJavaScript("silk.setMode('read'); silk.setDocument(text, base, 0); return true",
                                                   arguments: ["text": text, "base": c.url?.absoluteString ?? "silk-file:///"], contentWorld: .page)
    }

    private func markReady() { ready = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
    static func read(_ url: URL) throws -> String { try TextFile.read(url).text }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["type"] as? String == "ready" { markReady() }
        else if body["type"] as? String == "copy", let t = body["text"] as? String { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(a.request.url?.scheme == "silk" ? .allow : .cancel) }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

@MainActor private final class SchemeHandler: NSObject, WKURLSchemeHandler {
    static let app = SchemeHandler(localFile: false), file = SchemeHandler(localFile: true)
    private static let roots: [URL] = [Bundle.main.resourceURL?.appending(path: "Preview"), Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Preview")].compactMap { $0?.standardizedFileURL }
    private let localFile: Bool
    private var cache: [String: (Data, String)] = [:]
    init(localFile: Bool) { self.localFile = localFile }

    func webView(_ w: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        if localFile {
            let f = URL(fileURLWithPath: url.path)
            guard let data = try? Data(contentsOf: f, options: .mappedIfSafe) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            return finish(task, url: url, contentType: mimeType(f), data: data)
        }
        if let hit = cache[url.path] { return finish(task, url: url, contentType: hit.1, data: hit.0) }
        for root in Self.roots {
            let f = root.appending(path: url.path).standardizedFileURL, prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard f.path.hasPrefix(prefix), let data = try? Data(contentsOf: f) else { continue }
            let ct = mimeType(f); cache[url.path] = (data, ct); return finish(task, url: url, contentType: ct, data: data)
        }
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
    func webView(_ w: WKWebView, stop task: any WKURLSchemeTask) {}

    private func mimeType(_ f: URL) -> String {
        let ext = f.pathExtension.lowercased()
        let m = ["js": "text/javascript", "css": "text/css", "html": "text/html", "svg": "image/svg+xml", "woff2": "font/woff2"][ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        return (m.hasPrefix("text/") || m == "image/svg+xml") ? "\(m); charset=utf-8" : m
    }
    private func finish(_ task: any WKURLSchemeTask, url: URL, contentType: String, data: Data) {
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType, "Content-Length": "\(data.count)"])!)
        task.didReceive(data); task.didFinish()
    }
}
