import AppKit

@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let outline = NSOutlineView(), scroll = NSScrollView(), emptyLabel = makeLabel(size: 12, color: .secondaryLabelColor), newButton = NSButton()
    private let recentButton = NSPopUpButton(title: "最近打开", pullDownMenu: NSMenu())
    private let recentArrow = RecentMenuArrow()
    private var root: FileNode?, expanded: Set<URL> = [], selected: URL?, reloading = false, modified: [String: Date] = [:], clock: Timer?
    private var newButtonHover: IconHover?
    var recentItems: RecentItems? {
        didSet {
            recentButton.menu = recentItems?.makeMenu()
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
        scroll.automaticallyAdjustsContentInsets = true; scroll.contentInsets.bottom = 56; view.addSubview(scroll); scroll.pin(to: view)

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
        newButton.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(newButton)

        emptyLabel.alignment = .center; emptyLabel.isHidden = true; view.addSubview(emptyLabel); emptyLabel.center(in: view)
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
        let first = root == nil || root?.url != tree.url
        root = tree; reloading = true; outline.reloadData()
        if first, tree.children.filter(\.isDirectory).count <= 6 { for n in tree.children where n.isDirectory { expanded.insert(n.url) } }
        func restore(_ nodes: [FileNode]) { for n in nodes where n.isDirectory && expanded.contains(n.url) { outline.expandItem(n); restore(n.children) } }
        restore(tree.children); reloading = false
        if let selected { select(selected) }
        emptyLabel.stringValue = "这个文件夹里没有 Markdown 文件"; emptyLabel.isHidden = !(scanned && tree.children.isEmpty)
    }

    func select(_ url: URL) {
        selected = url
        guard let root, let path = findPath(to: url, in: root.children) else { outline.deselectAll(nil); return }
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

@MainActor
private final class RecentMenuGlass: NSGlassEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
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
