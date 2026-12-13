import AppKit
import WebKit

@MainActor
final class RenderedComparison: NSView {
    struct Content {
        let before: String?, after: String, base: URL, titles: [String]
        /// 只显示改动和前后各几段，其余折叠；nil 表示整篇都显示。
        var context: Int? = nil
        static func rewrite(_ document: String, range: NSRange, result: String, base: URL) -> Content {
            Content(before: document, after: (document as NSString).replacingCharacters(in: range, with: result), base: base, titles: ["改写前", "改写后"], context: 1)
        }
    }
    static var sheetSize: NSSize {
        let s = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1100, height: 850)
        return NSSize(width: min(1000, max(780, s.width - 80)), height: min(740, max(560, s.height - 110)))
    }

    private let preview = PreviewController(), message = makeLabel(color: .secondaryLabelColor)
    private(set) var content: Content?
    private var generation = 0
    var webView: WKWebView { preview.webView }

    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; layer?.borderWidth = 1; layer?.cornerRadius = 7; layer?.masksToBounds = true
        addSubview(webView); addSubview(message); webView.pin(to: self); message.center(in: self)
        webView.setAccessibilityLabel("排版对比"); preview.onReady = { [weak self] in self?.render() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.borderColor = NSColor.separatorColor.cgColor; layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }

    func show(_ content: Content) { self.content = content; generation += 1; message.stringValue = "正在排版…"; webView.isHidden = true; if preview.ready { render() } }

    private func render() {
        guard let content else { return }; let gen = generation
        webView.callAsyncJavaScript("silk.showComparison(before, after, base, titles, single, context)", arguments: [
            "before": content.before as Any? ?? NSNull(), "after": content.after, "base": PreviewController.baseURL(for: content.base),
            "titles": content.titles, "single": resultOnly || content.before == nil, "context": content.context.map { $0 as Any } ?? NSNull(),
        ], in: nil, in: .page) { [weak self] outcome in
            guard let self, gen == self.generation else { return }
            if case .success = outcome { message.stringValue = ""; webView.isHidden = false } else { message.stringValue = "排版预览失败，请切换到源码差异查看" }
        }
    }

    var resultOnly = false {
        didSet { if oldValue != resultOnly, content != nil, preview.ready { webView.callAsyncJavaScript("silk.showResultOnly(single)", arguments: ["single": resultOnly], in: nil, in: .page, completionHandler: nil) } }
    }
}
