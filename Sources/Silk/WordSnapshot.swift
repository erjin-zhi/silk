import AppKit
import WebKit

/// 把导出 HTML 里的公式（KaTeX）和 Mermaid 图单独截成高清 PNG，
/// 供 Word 文档内嵌使用。快照在离屏 WKWebView 里完成。
@MainActor
enum WordSnapshotRenderer {
    private struct Geometry: Decodable {
        var math: [Rect]
        var mermaid: [Rect]
    }

    private struct Rect: Decodable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    static func render(html: String, math: Int, mermaid: Int) async throws -> (math: [WordExport.SnapshotImage], mermaid: [WordExport.SnapshotImage]) {
        guard math > 0 || mermaid > 0 else { return ([], []) }
        let renderer = Renderer()
        return try await renderer.run(html: html, math: math, mermaid: mermaid)
    }

    @MainActor
    private final class Renderer: NSObject, WKNavigationDelegate {
        private let webView: WKWebView
        private var continuation: CheckedContinuation<Void, any Error>?

        override init() {
            let configuration = WKWebViewConfiguration()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = true
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 1100), configuration: configuration)
            webView.appearance = NSAppearance(named: .aqua)
            super.init()
            webView.navigationDelegate = self
        }

        func run(html: String, math: Int, mermaid: Int) async throws -> (math: [WordExport.SnapshotImage], mermaid: [WordExport.SnapshotImage]) {
            try await load(html)
            let height = (try? await webView.callAsyncJavaScript(
                "await document.fonts.ready; for (const i of document.images) i.loading = 'eager'; await Promise.all([...document.images].map((i) => i.decode().catch(() => {}))); return Math.ceil(document.body.getBoundingClientRect().bottom);",
                arguments: [:], contentWorld: .defaultClient)) as? Double ?? 1100
            webView.setFrameSize(NSSize(width: 820, height: min(max(900, height), 30_000)))
            let script = """
            const rect = (el) => { const r = el.getBoundingClientRect(); return { x: r.x + scrollX, y: r.y + scrollY, w: r.width, h: r.height }; };
            return JSON.stringify({ math: [...document.querySelectorAll('.katex')].map(rect), mermaid: [...document.querySelectorAll('.mermaid-block svg')].map(rect) });
            """
            let json = (try? await webView.callAsyncJavaScript(script, arguments: [:], contentWorld: .defaultClient)) as? String ?? "{\"math\":[],\"mermaid\":[]}"
            let geometry = (try? JSONDecoder().decode(Geometry.self, from: Data(json.utf8))) ?? Geometry(math: [], mermaid: [])
            var mathImages: [WordExport.SnapshotImage] = []
            var mermaidImages: [WordExport.SnapshotImage] = []
            for rect in geometry.math.prefix(math) { if let image = await snapshot(rect) { mathImages.append(image) } else { mathImages.append(placeholder(rect)) } }
            for rect in geometry.mermaid.prefix(mermaid) { if let image = await snapshot(rect) { mermaidImages.append(image) } else { mermaidImages.append(placeholder(rect)) } }
            try Task.checkCancellation()
            return (mathImages, mermaidImages)
        }

        private func placeholder(_ rect: Rect) -> WordExport.SnapshotImage {
            // 截图失败时给 1×1 透明图，调用处会退回文字。
            WordExport.SnapshotImage(data: Data(), width: rect.w, height: rect.h)
        }

        private func snapshot(_ rect: Rect) async -> WordExport.SnapshotImage? {
            try? Task.checkCancellation()
            guard rect.w >= 0.5, rect.h >= 0.5, rect.w <= 6000, rect.h <= 6000 else { return nil }
            let configuration = WKSnapshotConfiguration()
            configuration.rect = NSRect(x: rect.x, y: rect.y, width: rect.w, height: rect.h)
            configuration.snapshotWidth = NSNumber(value: min(rect.w * 1.5, 4000))
            guard let image = try? await webView.takeSnapshot(configuration: configuration),
                  let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]), !png.isEmpty else { return nil }
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return WordExport.SnapshotImage(data: png, width: rect.w, height: rect.h)
            }
            let bounds = Self.inkBounds(full)
            let cropped = bounds.flatMap { full.cropping(to: $0) } ?? full
            let output = Self.png(from: cropped) ?? png
            let scaleX = Double(cropped.width) / Double(full.width)
            let scaleY = Double(cropped.height) / Double(full.height)
            return WordExport.SnapshotImage(data: output, width: rect.w * scaleX, height: rect.h * scaleY)
        }

        /// 找截图里真正有内容的部分，去掉显示公式两侧的空白。
        private static func inkBounds(_ image: CGImage) -> CGRect? {
            guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
            let width = image.width, height = image.height
            let bytesPerPixel = image.bitsPerPixel / 8, stride = image.bytesPerRow
            guard bytesPerPixel >= 1, bytesPerPixel <= 4, width > 0, height > 0 else { return nil }
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                let row = bytes + y * stride
                for x in 0..<width {
                    let pixel = row + x * bytesPerPixel
                    let r = Int(pixel[0]), g = bytesPerPixel >= 3 ? Int(pixel[1]) : r, b = bytesPerPixel >= 3 ? Int(pixel[2]) : r
                    let alpha = bytesPerPixel == 4 ? Int(pixel[3]) : 255
                    guard alpha > 16, r < 245 || g < 245 || b < 245 else { continue }
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                }
            }
            guard maxX >= minX, maxY >= minY else { return nil }
            let padding = 3
            let left = max(0, minX - padding), top = max(0, minY - padding)
            let right = min(width, maxX + 1 + padding), bottom = min(height, maxY + 1 + padding)
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        private static func png(from image: CGImage) -> Data? {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }

        private func load(_ html: String) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.continuation = continuation
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume(); continuation = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            continuation?.resume(throwing: error); continuation = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            continuation?.resume(throwing: error); continuation = nil
        }
    }
}
