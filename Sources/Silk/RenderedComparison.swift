import AppKit
import WebKit

/// 用同一个预览页面对齐两份完整文档，保留列表编号、引用链接、表格和选区两侧的格式。
@MainActor
final class RenderedComparison: NSView {
    struct Content {
        let before: String?
        let after: String
        let base: URL
        let titles: [String]

        static func rewrite(_ document: String, range: NSRange, result: String, base: URL) -> Content {
            let after = (document as NSString).replacingCharacters(in: range, with: result)
            return Content(before: document, after: after, base: base, titles: ["改写前", "改写后"])
        }
    }

    static var sheetSize: NSSize {
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1100, height: 850)
        return NSSize(width: min(1000, max(780, screen.width - 80)), height: min(740, max(560, screen.height - 110)))
    }

    private let preview = PreviewController()
    private let message = NSTextField(labelWithString: "")
    private(set) var content: Content?
    private var generation = 0
    var webView: WKWebView { preview.webView }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        message.textColor = .secondaryLabelColor
        addSubview(webView)
        addSubview(message)
        for child in [webView, message] { child.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        webView.setAccessibilityLabel("排版对比")
        preview.onReady = { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    func show(_ content: Content) {
        self.content = content
        generation += 1
        message.stringValue = "正在排版…"
        webView.isHidden = true
        if preview.ready { render() }
    }

    private func render() {
        guard let content else { return }
        let generation = generation
        webView.callAsyncJavaScript(
            "silk.showComparison(before, after, base, titles, single)",
            arguments: [
                "before": content.before as Any? ?? NSNull(), "after": content.after,
                "base": PreviewController.baseURL(for: content.base), "titles": content.titles,
                "single": resultOnly || content.before == nil,
            ], in: nil, in: .page
        ) { [weak self] outcome in
            guard let self, generation == self.generation else { return }
            switch outcome {
            case .success:
                message.stringValue = ""
                webView.isHidden = false
            case .failure:
                message.stringValue = "排版预览失败，请切换到源码差异查看"
            }
        }
    }

    var resultOnly = false {
        didSet {
            guard oldValue != resultOnly, content != nil, preview.ready else { return }
            webView.callAsyncJavaScript("silk.showResultOnly(single)", arguments: ["single": resultOnly],
                                        in: nil, in: .page, completionHandler: nil)
        }
    }
}
