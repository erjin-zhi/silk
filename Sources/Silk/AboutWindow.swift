import AppKit

@MainActor
final class AboutWindowController: NSWindowController, NSWindowDelegate {
    static let shared = AboutWindowController()
    static let credits: [(name: String, url: String)] = [
        ("markdown-it", "https://github.com/markdown-it/markdown-it"), ("KaTeX", "https://katex.org"),
        ("Mermaid", "https://mermaid.js.org"), ("highlight.js", "https://highlightjs.org"), ("Sparkle", "https://sparkle-project.org"),
        ("Kubai Icons", "https://icons.kubai.design/"),
    ]
    private let updater: Updater, bundle: Bundle
    let versionLabel = makeLabel(size: 12, color: .secondaryLabelColor), statusLabel = makeLabel(size: 11, color: .tertiaryLabelColor)
    let autoCheckBox = NSButton(checkboxWithTitle: "自动检查更新", target: nil, action: nil), autoDownloadBox = NSButton(checkboxWithTitle: "自动下载并安装更新", target: nil, action: nil)
    let checkButton = NSButton(title: "检查更新…", target: nil, action: nil)
    private var observer: (any NSObjectProtocol)?

    init(updater: Updater = .shared, bundle: Bundle = .main) {
        self.updater = updater; self.bundle = bundle
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        win.titlebarAppearsTransparent = true; win.titleVisibility = .hidden; win.isMovableByWindowBackground = true; win.isReleasedWhenClosed = false; win.title = "关于 Silk"
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true; win.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: win); win.delegate = self; win.contentView = makeContent(); win.center()
        observer = NotificationCenter.default.addObserver(forName: Updater.didFinishCheck, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func show() { refresh(); showWindow(nil); window?.makeKeyAndOrderFront(nil) }

    static func versionText(_ bundle: Bundle) -> String {
        let v = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        return (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { $0.isEmpty ? nil : "版本 \(v)（\($0)）" } ?? "版本 \(v)"
    }
    static func lastCheckText(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "还没有检查过更新" }
        let cal = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDate(date, inSameDayAs: now) { return "上次检查：今天 \(time)" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "上次检查：昨天 \(time)" }
        return "上次检查：\(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func makeContent() -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)!); icon.imageScaling = .scaleProportionallyUpOrDown
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 112), icon.heightAnchor.constraint(equalToConstant: 112)])
        versionLabel.isSelectable = true
        let header = makeStack([icon, makeLabel("Silk", size: 26, weight: .semibold), versionLabel, makeLabel("Markdown, smooth as silk.", size: 13, color: .secondaryLabelColor)], .vertical, alignment: .centerX, spacing: 4)
        header.setCustomSpacing(12, after: icon); header.setCustomSpacing(8, after: versionLabel)

        autoCheckBox.target = self; autoCheckBox.action = #selector(toggleAutoCheck(_:)); autoDownloadBox.target = self; autoDownloadBox.action = #selector(toggleAutoDownload(_:))
        checkButton.target = self; checkButton.action = #selector(checkForUpdates(_:)); checkButton.bezelStyle = .push; checkButton.controlSize = .large; statusLabel.alignment = .center
        let updates = makeStack([checkButton, statusLabel, makeStack([autoCheckBox, autoDownloadBox], .vertical, alignment: .leading, spacing: 6)], .vertical, alignment: .centerX, spacing: 6)
        updates.setCustomSpacing(12, after: statusLabel)

        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineSpacing = 2
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]
        let out = NSMutableAttributedString(string: "感谢 ", attributes: base)
        for (i, c) in Self.credits.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: i == Self.credits.count - 1 ? " 和 " : "、", attributes: base)) }
            out.append(NSAttributedString(string: c.name, attributes: base.merging([.link: URL(string: c.url) as Any]) { _, n in n }))
        }
        out.append(NSAttributedString(string: " 等开源项目", attributes: base))
        let credits = NSTextField(labelWithAttributedString: out); credits.isSelectable = true; credits.allowsEditingTextAttributes = true; credits.alignment = .center; credits.maximumNumberOfLines = 0; credits.preferredMaxLayoutWidth = 300
        credits.lineBreakMode = .byWordWrapping

        let sep: () -> NSView = { let b = NSBox(); b.boxType = .separator; b.widthAnchor.constraint(equalToConstant: 260).isActive = true; return b }
        let stack = makeStack([header, sep(), updates, sep(), credits], .vertical, alignment: .centerX, spacing: 18, insets: NSEdgeInsets(top: 40, left: 30, bottom: 24, right: 30))
        let content = NSView(); content.addSubview(stack); stack.pin(to: content); content.widthAnchor.constraint(equalToConstant: 360).isActive = true; return content
    }

    func refresh() {
        versionLabel.stringValue = Self.versionText(bundle); let ok = updater.isAvailable
        checkButton.isEnabled = ok && updater.canCheckForUpdates; autoCheckBox.isEnabled = ok; autoCheckBox.state = updater.automaticallyChecks ? .on : .off
        autoDownloadBox.isHidden = ok && !updater.allowsAutomaticDownloads; autoDownloadBox.isEnabled = ok && updater.automaticallyChecks; autoDownloadBox.state = updater.automaticallyDownloads ? .on : .off
        statusLabel.stringValue = ok ? Self.lastCheckText(updater.lastCheckDate) : (updater.unavailableReason ?? "无法检查更新")
    }
    @objc func checkForUpdates(_ sender: Any?) { updater.checkForUpdates(); refresh() }
    @objc private func toggleAutoCheck(_ sender: NSButton) { updater.automaticallyChecks = sender.state == .on; refresh() }
    @objc private func toggleAutoDownload(_ sender: NSButton) { updater.automaticallyDownloads = sender.state == .on; refresh() }
    func windowDidBecomeKey(_ notification: Notification) { refresh() }
}
