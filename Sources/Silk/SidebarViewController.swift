import AppKit

@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    struct OpenDocument: Equatable {
        let id: ObjectIdentifier
        let title: String
        let url: URL?
        let isDraft: Bool
    }

    private let documentTable = NSTableView(), documentScroll = NSScrollView()
    private let documentHeading = makeLabel("已打开", size: 12, weight: .semibold, color: .secondaryLabelColor)
    private let folderHeading = makeLabel("文件夹", size: 12, weight: .semibold, color: .secondaryLabelColor)
    private lazy var documentHeadingHeight = documentHeading.heightAnchor.constraint(equalToConstant: 0)
    private lazy var folderHeadingHeight = folderHeading.heightAnchor.constraint(equalToConstant: 0)
    private lazy var documentHeight = documentScroll.heightAnchor.constraint(equalToConstant: 0)
    private lazy var documentLimit = documentScroll.heightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.heightAnchor, multiplier: 0.4)
    private lazy var hideFolder = scroll.heightAnchor.constraint(equalToConstant: 0)
    private var documents: [OpenDocument] = [], currentDocument: ObjectIdentifier?, duplicateTitles: Set<String> = []
    private var updatingDocuments = false, folderEmpty = false
    var onActivateDocument: ((ObjectIdentifier) -> Void)?, onCloseDocument: ((ObjectIdentifier) -> Void)?

    private let outline = NSOutlineView(), scroll = NSScrollView(), emptyLabel = makeLabel(size: 12, color: .secondaryLabelColor), newButton = NSButton()
    private let recentButton = NSPopUpButton(title: "最近打开", pullDownMenu: NSMenu())
    private let recentArrow = RecentMenuArrow()
    private var root: FileNode?, expanded: Set<URL> = [], selected: URL?, reloading = false, modified: [String: Date] = [:], clock: Timer?
    private var newButtonHover: IconHover?
    var recentItems: RecentItems? {
        didSet {
            recentButton.menu = recentItems?.makeMenu(fromSidebar: true)
            recentButton.isEnabled = recentItems != nil
            recentArrow.observe(recentButton.menu)
        }
    }
    var onSelect: ((URL) -> Void)?, onNew: (() -> Void)?

    override func loadView() {
        view = NSView()
        let col = NSTableColumn(identifier: .init("name")); col.isEditable = false
        outline.addTableColumn(col); outline.outlineTableColumn = col; outline.headerView = nil; outline.style = .sourceList
        outline.rowSizeStyle = .default; outline.floatsGroupRows = false; outline.autoresizesOutlineColumn = true; outline.indentationPerLevel = 13
        outline.dataSource = self; outline.delegate = self; outline.target = self; outline.action = #selector(clicked); outline.setAccessibilityLabel("文件")
        scroll.documentView = outline; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        recentButton.bezelStyle = .glass; recentButton.controlSize = .large; recentButton.preferredEdge = .maxY
        recentButton.toolTip = "最近打开的文件夹和文件"; recentButton.isEnabled = recentItems != nil
        // 下拉按钮的 .glass 仍会透出列表文字，用系统玻璃承载按钮，和「新建」一样模糊背景。
        let recentGlass = RecentMenuGlass()
        recentGlass.cornerRadius = recentButton.intrinsicContentSize.height / 2
        recentGlass.effectIsInteractive = true
        // 先保留系统箭头的空间，收窄侧栏时仍允许按钮适当压缩。
        let width = recentGlass.widthAnchor.constraint(equalToConstant: recentButton.intrinsicContentSize.width)
        width.priority = .defaultHigh
        (recentButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        recentButton.alignment = .natural
        recentGlass.contentView = recentButton
        recentGlass.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(recentGlass)
        recentArrow.translatesAutoresizingMaskIntoConstraints = false; recentButton.addSubview(recentArrow)

        newButton.title = "新建"; newButton.image = ToolbarIcon.sidebarDraft.image
        newButtonHover = IconHover(newButton, icons: [.sidebarDraft])
        newButton.imagePosition = .imageLeading; newButton.imageHugsTitle = true; newButton.bezelStyle = .glass; newButton.controlSize = .large
        newButton.toolTip = "新建草稿（⌘N）"; newButton.target = self; newButton.action = #selector(newTapped)
        newButton.setContentHuggingPriority(.required, for: .vertical)
        newButton.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(newButton)

        configureSections()
        emptyLabel.alignment = .center; emptyLabel.isHidden = true; view.addSubview(emptyLabel); emptyLabel.center(in: scroll)
        NSLayoutConstraint.activate([
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            width, recentArrow.widthAnchor.constraint(equalToConstant: 14), recentArrow.heightAnchor.constraint(equalToConstant: 14),
            recentArrow.trailingAnchor.constraint(equalTo: recentButton.trailingAnchor, constant: -8), recentArrow.centerYAnchor.constraint(equalTo: recentButton.centerYAnchor),
            recentGlass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14), recentGlass.centerYAnchor.constraint(equalTo: newButton.centerYAnchor),
            recentGlass.heightAnchor.constraint(equalTo: newButton.heightAnchor), recentGlass.trailingAnchor.constraint(lessThanOrEqualTo: newButton.leadingAnchor, constant: -8),
            newButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14), newButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])
        clock = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshVisibleDates() } }
    }

    isolated deinit { clock?.invalidate() }

    override func viewWillLayout() {
        super.viewWillLayout()
        // 侧栏最窄只有 180 pt，优先保留“最近打开”的完整标题。
        let position: NSControl.ImagePosition = view.bounds.width < 220 ? .imageOnly : .imageLeading
        if newButton.imagePosition != position { newButton.imagePosition = position }
    }

    @objc private func newTapped() { onNew?() }

    func filesDidChange(_ paths: Set<String>) {
        var changed = false
        for p in paths {
            if modified.removeValue(forKey: p) != nil { changed = true }
            if p.hasPrefix("/private/"), modified.removeValue(forKey: String(p.dropFirst(8))) != nil { changed = true }
        }
        if changed { refreshVisibleDates() }
    }

    private func refreshVisibleDates() {
        let rows = outline.rows(in: outline.visibleRect)
        if rows.length > 0 { outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)), columnIndexes: [0]) }
    }

    private func modificationDate(_ url: URL) -> Date? {
        if let d = modified[url.path] { return d }
        let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let d { modified[url.path] = d }; return d
    }

    nonisolated static func timeLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "刚刚" }; if s < 3600 { return "\(Int(s / 60)) 分钟前" }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return "昨天" }
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return p.year == calendar.component(.year, from: now) ? "\(p.month!)月\(p.day!)日" : "\(p.year!)/\(p.month!)/\(p.day!)"
    }

    func setTree(_ tree: FileNode, scanned: Bool) {
        guard root !== tree else { return }
        let first = root == nil || root?.url != tree.url
        root = tree; reloading = true; outline.reloadData()
        if first, tree.children.filter(\.isDirectory).count <= 6 { for n in tree.children where n.isDirectory { expanded.insert(n.url) } }
        func restore(_ nodes: [FileNode]) { for n in nodes where n.isDirectory && expanded.contains(n.url) { outline.expandItem(n); restore(n.children) } }
        restore(tree.children); reloading = false
        if let selected { select(selected) }
        folderEmpty = scanned && tree.children.isEmpty
        emptyLabel.stringValue = "这个文件夹里没有 Markdown 文件"; emptyLabel.isHidden = scroll.isHidden || !folderEmpty
    }

    func select(_ url: URL?) {
        selected = url
        guard let url, let root, let path = findPath(to: url, in: root.children) else { outline.deselectAll(nil); return }
        reloading = true
        for n in path.dropLast() { expanded.insert(n.url); outline.expandItem(n) }
        let row = outline.row(forItem: path.last)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
        reloading = false
    }

    private func findPath(to url: URL, in nodes: [FileNode]) -> [FileNode]? {
        for n in nodes {
            if n.url.path == url.path { return [n] }
            if n.isDirectory, url.path.hasPrefix(n.url.path + "/"), let rest = findPath(to: url, in: n.children) { return [n] + rest }
        }
        return nil
    }

    @objc private func clicked() {
        guard outline.clickedRow >= 0, let n = outline.item(atRow: outline.clickedRow) as? FileNode, n.isDirectory else { return }
        if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
    }

    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? FileNode) ?? root)?.children.count ?? 0 }
    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? FileNode) ?? root)!.children[index] }
    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FileNode)?.isDirectory ?? false }

    func outlineView(_ ov: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell"), cell = ov.makeView(withIdentifier: id, owner: nil) as? FileCell ?? makeCell(id)
        let lower = node.name.lowercased()
        cell.textField?.stringValue = node.isDirectory ? node.name : ([".md", ".markdown"].first { lower.hasSuffix($0) && lower.count > $0.count }.map { String(node.name.dropLast($0.count)) } ?? node.name)
        if !node.isDirectory, let d = modificationDate(node.url) { cell.date.stringValue = Self.timeLabel(for: d); cell.toolTip = "\(node.name)\n修改于 \(d.formatted(date: .long, time: .shortened))" }
        else { cell.date.stringValue = ""; cell.toolTip = node.name }
        cell.imageView?.image = NSImage(systemSymbolName: node.isDirectory ? "folder" : "doc.text", accessibilityDescription: nil)
        return cell
    }

    private final class FileCell: NSTableCellView { let date = makeLabel(color: .secondaryLabelColor) }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> FileCell {
        let cell = FileCell(); cell.identifier = id
        let img = NSImageView(); img.contentTintColor = .secondaryLabelColor
        let txt = makeLabel(); txt.lineBreakMode = .byTruncatingMiddle; txt.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let d = cell.date; d.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); d.alignment = .right
        d.setContentCompressionResistancePriority(.required, for: .horizontal); d.setContentHuggingPriority(.required, for: .horizontal)
        for v in [img, txt, d] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        cell.imageView = img; cell.textField = txt
        NSLayoutConstraint.activate([
            img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), img.centerYAnchor.constraint(equalTo: cell.centerYAnchor), img.widthAnchor.constraint(equalToConstant: 16),
            txt.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6), txt.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            d.leadingAnchor.constraint(greaterThanOrEqualTo: txt.trailingAnchor, constant: 6), d.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), d.firstBaselineAnchor.constraint(equalTo: txt.firstBaselineAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ n: Notification) { guard !reloading, let node = outline.item(atRow: outline.selectedRow) as? FileNode, !node.isDirectory else { return }; selected = node.url; onSelect?(node.url) }
    func outlineViewItemDidExpand(_ n: Notification) { if let node = n.userInfo?["NSObject"] as? FileNode { expanded.insert(node.url) } }
    func outlineViewItemDidCollapse(_ n: Notification) { if !reloading, let node = n.userInfo?["NSObject"] as? FileNode { expanded.remove(node.url) } }
}

extension SidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    private func configureSections() {
        let column = NSTableColumn(identifier: .init("openDocument")); column.isEditable = false
        documentTable.addTableColumn(column); documentTable.headerView = nil; documentTable.style = .sourceList
        documentTable.identifier = .init("openDocuments"); documentTable.setAccessibilityLabel("已打开")
        documentTable.delegate = self; documentTable.dataSource = self
        documentScroll.documentView = documentTable; documentScroll.drawsBackground = false
        documentScroll.hasVerticalScroller = true; documentScroll.autohidesScrollers = true
        documentScroll.automaticallyAdjustsContentInsets = false
        for subview in [documentHeading, documentScroll, folderHeading, scroll] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(subview)
            subview.isHidden = subview !== scroll
        }
        // 两个列表独立滚动。文件夹模式为目录树留出空间，单文件模式可用整个侧栏。
        documentHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            documentHeading.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            documentHeading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), documentHeadingHeight,
            documentScroll.topAnchor.constraint(equalTo: documentHeading.bottomAnchor), documentHeight, documentLimit,
            documentScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), documentScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            folderHeading.topAnchor.constraint(equalTo: documentScroll.bottomAnchor),
            folderHeading.leadingAnchor.constraint(equalTo: documentHeading.leadingAnchor), folderHeadingHeight,
            scroll.topAnchor.constraint(equalTo: folderHeading.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: newButton.topAnchor, constant: -8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    func setOpenDocuments(_ documents: [OpenDocument], current: ObjectIdentifier?, showFolder: Bool) {
        _ = view
        let folderVisible = !scroll.isHidden
        guard self.documents != documents || currentDocument != current || folderVisible != showFolder else { return }
        self.documents = documents; currentDocument = current
        documentHeading.isHidden = documents.isEmpty; documentScroll.isHidden = documents.isEmpty
        folderHeading.isHidden = !showFolder || documents.isEmpty
        documentHeadingHeight.constant = documentHeading.isHidden ? 0 : 30
        folderHeadingHeight.constant = folderHeading.isHidden ? 0 : 30
        scroll.isHidden = !showFolder; emptyLabel.isHidden = !showFolder || !folderEmpty
        // 只有目录树可见时才按行数限制列表高度；隐藏后由列表占满底部按钮上方的空间。
        if folderVisible != showFolder {
            if showFolder {
                hideFolder.isActive = false
                NSLayoutConstraint.activate([documentHeight, documentLimit])
            } else {
                NSLayoutConstraint.deactivate([documentHeight, documentLimit])
                hideFolder.isActive = true
            }
        }

        updatingDocuments = true
        defer { updatingDocuments = false }
        var seen = Set<String>()
        duplicateTitles = Set(documents.map(\.title).filter { !seen.insert($0).inserted })
        documentTable.reloadData()
        documentHeight.constant = documents.isEmpty ? 0 : documentTable.rect(ofRow: documents.count - 1).maxY + 4
        if let row = documents.firstIndex(where: { $0.id == current }) {
            documentTable.selectRowIndexes([row], byExtendingSelection: false)
            documentTable.scrollRowToVisible(row)
        } else { documentTable.deselectAll(nil) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { documents.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        duplicateTitles.contains(documents[row].title) ? 40 : 26
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("openDocumentCell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? OpenDocumentCell ?? OpenDocumentCell(id)
        let document = documents[row]
        cell.configure(document, current: currentDocument == document.id, showPath: duplicateTitles.contains(document.title))
        cell.onClose = { [weak self] in self?.onCloseDocument?(document.id) }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingDocuments, notification.object as? NSTableView === documentTable else { return }
        let row = documentTable.selectedRow
        if documents.indices.contains(row), documents[row].id != currentDocument { onActivateDocument?(documents[row].id) }
        // 激活另一个窗口后，本窗口仍然显示原来的文档。
        updatingDocuments = true
        if let current = documents.firstIndex(where: { $0.id == currentDocument }) {
            documentTable.selectRowIndexes([current], byExtendingSelection: false)
        } else { documentTable.deselectAll(nil) }
        updatingDocuments = false
    }

    private final class OpenDocumentCell: NSTableCellView {
        private let title = makeLabel(), path = makeLabel(size: 11, color: .secondaryLabelColor)
        private let close = NSButton(image: sfSymbol("xmark", "关闭")!, target: nil, action: nil)
        private var current = false
        var onClose: (() -> Void)?

        init(_ id: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero); identifier = id
            let icon = NSImageView(); icon.contentTintColor = .secondaryLabelColor
            title.lineBreakMode = .byTruncatingMiddle; path.lineBreakMode = .byTruncatingHead
            for label in [title, path] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            let labels = makeStack([title, path], .vertical, alignment: .leading, spacing: 0)
            close.identifier = .init("closeDocument"); close.isBordered = false; close.bezelStyle = .regularSquare
            close.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            close.target = self; close.action = #selector(closeTapped)
            for subview in [icon, labels, close] as [NSView] { subview.translatesAutoresizingMaskIntoConstraints = false; addSubview(subview) }
            imageView = icon; textField = title
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 16),
                labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), labels.centerYAnchor.constraint(equalTo: centerYAnchor),
                labels.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -4),
                close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), close.centerYAnchor.constraint(equalTo: centerYAnchor),
                close.widthAnchor.constraint(equalToConstant: 22), close.heightAnchor.constraint(equalToConstant: 22),
            ])
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func configure(_ document: OpenDocument, current: Bool, showPath: Bool) {
            self.current = current
            title.stringValue = document.title
            imageView?.image = sfSymbol(document.isDraft ? "square.and.pencil" : "doc.text")
            let url = document.isDraft ? nil : document.url
            path.stringValue = url.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? ""
            path.isHidden = !showPath || url == nil
            toolTip = url?.path ?? document.title
            close.toolTip = "关闭 \(document.title)"; close.setAccessibilityLabel(close.toolTip)
            updateClose(hovering: false)
        }

        private func updateClose(hovering: Bool) {
            close.isHidden = !current && !hovering && !NSWorkspace.shared.isVoiceOverEnabled
        }
        override func mouseEntered(with event: NSEvent) { updateClose(hovering: true) }
        override func mouseExited(with event: NSEvent) { updateClose(hovering: false) }
        @objc private func closeTapped() { onClose?() }
    }
}

@MainActor
private final class RecentMenuGlass: NSGlassEffectView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 窗口与系统外观一致时，首次挂载可能没有外观变化通知。
        updateTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        // 文件名恰好滚到按钮标题下方时，给玻璃加一层随外观切换的底色。
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        tintColor = (dark ? NSColor.black : .white).withAlphaComponent(0.45)
    }
}

/// 保留系统下拉按钮的鼠标、键盘和辅助功能行为，箭头只跟随这个菜单的实际开合。
@MainActor
final class RecentMenuArrow: NSView {
    let chevron = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        // AppKit 会重置视图自身图层的锚点，用独立图层绕箭头中心旋转。
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 2, y: 8), CGPoint(x: 6, y: 4), CGPoint(x: 10, y: 8)])
        chevron.path = path; chevron.fillColor = nil; chevron.lineWidth = 1.8
        chevron.lineJoin = .round; chevron.lineCap = .round
        chevron.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        layer?.addSublayer(chevron)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { chevron.strokeColor = NSColor.labelColor.cgColor }
    override func layout() {
        super.layout()
        chevron.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func observe(_ menu: NSMenu?) {
        let center = NotificationCenter.default
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let menu { center.addObserver(self, selector: #selector(trackingChanged), name: name, object: menu) }
        }
        setExpanded(false, animated: false)
    }

    @objc private func trackingChanged(_ note: Notification) {
        setExpanded(note.name == NSMenu.didBeginTrackingNotification, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        let angle: CGFloat = expanded ? .pi : 0
        let current = (chevron.presentation() ?? chevron).affineTransform()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        if animated {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = abs(atan2(current.b, current.a)); turn.toValue = angle
            turn.duration = 0.15; turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            chevron.add(turn, forKey: "turn")
        } else { chevron.removeAnimation(forKey: "turn") }
        CATransaction.commit()
    }
}
