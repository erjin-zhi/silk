import AppKit

@MainActor
final class ConfigIssuesWindow: NSWindowController {
    private let openConfig: () -> Void
    private let text = NSTextView()

    init(openConfig: @escaping () -> Void) {
        self.openConfig = openConfig
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentMinSize = NSSize(width: 380, height: 180)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let note = NSTextField(labelWithString: "这些项已忽略，其余设置照常生效")
        note.textColor = .secondaryLabelColor
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.font = .systemFont(ofSize: 13)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.documentView = text
        let open = NSButton(title: "打开配置文件", target: self, action: #selector(openTapped))
        let ok = NSButton(title: "好", target: self, action: #selector(dismissTapped))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView(views: [open, NSView(), ok])
        let root = NSStackView(views: [note, scroll, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            ok.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
        ])
        window.contentView = root
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ problems: [String]) {
        window?.title = "配置文件有 \(problems.count) 处问题"
        text.string = problems.joined(separator: "\n\n")
        text.scrollToBeginningOfDocument(nil)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openTapped() { openConfig() }
    @objc private func dismissTapped() { close() }
}
