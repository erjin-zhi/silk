import AppKit

/// Kubai Icons 的单色帧由 scripts/export-toolbar-icons.cjs 生成。首帧就是静态图，
/// 所有窗口共用模板图，颜色、禁用状态和深浅外观都交给 AppKit。
@MainActor
enum ToolbarIcon: CaseIterable {
    case sidebar, read, split, source, editHistory, search, newDraft, sidebarDraft

    private var asset: (name: String, symbol: String, label: String) {
        switch self {
        case .sidebar: ("sidebar", "sidebar.left", "切换侧栏")
        case .read: ("book-open", "book", "阅读")
        case .split: ("columns-2", "rectangle.split.2x1", "对照")
        case .source: ("code", "chevron.left.forwardslash.chevron.right", "源码")
        case .editHistory: ("history", "clock.arrow.circlepath", "编辑历史")
        case .search: ("search", "magnifyingglass", "快速打开")
        case .newDraft, .sidebarDraft: ("square-pen", "square.and.pencil", "新建草稿")
        }
    }

    private static var cache: [ToolbarIcon: [NSImage]] = [:]
    private static var restingImages: [ToolbarIcon: NSImage] = [:]
    // 模板图只读透明度。常态淡一些，悬停和选中时恢复原始笔画。
    var image: NSImage {
        if let resting = Self.restingImages[self] { return resting }
        let first = frames[0]
        guard frames.count > 1 else { return first }
        let resting = NSImage(size: first.size, flipped: false) { rect in
            first.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.67)
            return true
        }
        resting.isTemplate = true
        resting.accessibilityDescription = first.accessibilityDescription
        Self.restingImages[self] = resting
        return resting
    }
    var frames: [NSImage] {
        if let images = Self.cache[self] { return images }
        let (name, symbol, label) = asset
        var images: [NSImage] = []
        if let url = Resources.directory("ToolbarIcons")?.appending(path: name + ".png"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let strip = CGImageSourceCreateImageAtIndex(source, 0, nil),
           strip.height == 48, strip.width.isMultiple(of: strip.height) {
            let size: CGFloat = self == .sidebarDraft ? 19 : 24
            for x in stride(from: 0, to: strip.width, by: strip.height) {
                guard let frame = strip.cropping(to: CGRect(x: x, y: 0, width: strip.height, height: strip.height)) else { continue }
                let image = NSImage(cgImage: frame, size: NSSize(width: size, height: size))
                image.isTemplate = true
                image.accessibilityDescription = label
                images.append(image)
            }
        }
        if images.isEmpty { images = [sfSymbol(symbol, label)!] }
        Self.cache[self] = images
        return images
    }
}

/// 仅在指针进入按钮或切到另一段时播放一次。保留系统控件、菜单、键盘和辅助功能行为。
@MainActor
final class IconHover: NSResponder {
    private(set) weak var control: NSControl?
    private let icons: [ToolbarIcon]
    private var hovered: Int?
    private var playback: Task<Void, Never>?

    init(_ control: NSControl, icons: [ToolbarIcon]) {
        self.control = control
        self.icons = icons
        super.init()
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        if icons.count > 1 { options.insert(.mouseMoved) }
        control.addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // NSToolbarItem 的系统按钮没有公开的 item.view。用自有图片识别实际控件，
    // 不依赖私有类名、工具栏顺序或窗口坐标，也不接管点击。
    static func install(in window: NSWindow, keeping existing: [IconHover]) -> [IconHover] {
        guard let toolbar = window.accessibilityChildren()?.compactMap({ $0 as? NSView }).first(where: { $0.accessibilityRole() == .toolbar }) else { return existing }
        var result: [IconHover] = []
        func visit(_ view: NSView) {
            if let previous = existing.first(where: { $0.control === view }) {
                result.append(previous)
            } else if let button = view as? NSButton,
                      let icon = [ToolbarIcon.sidebar, .editHistory, .search, .newDraft].first(where: { $0.image === button.image }) {
                result.append(IconHover(button, icons: [icon]))
            } else if let picker = view as? NSSegmentedControl, picker.segmentCount == 3,
                      picker.image(forSegment: 0) === ToolbarIcon.read.image || picker.image(forSegment: 0) === ToolbarIcon.read.frames[0] {
                result.append(IconHover(picker, icons: [.read, .split, .source]))
            } else {
                view.subviews.forEach(visit)
            }
        }
        visit(toolbar)
        result.forEach { $0.refreshSelection() }
        for old in existing where !result.contains(where: { $0 === old }) {
            old.stop()
            if let control = old.control, let area = control.trackingAreas.first(where: { $0.owner === old }) {
                control.removeTrackingArea(area)
            }
        }
        return result
    }

    override func mouseEntered(with event: NSEvent) { update(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { update(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { stop() }

    func update(at location: NSPoint, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        guard let control, control.isEnabled, !control.isHiddenOrHasHiddenAncestor, !reduceMotion else { return stop() }
        let point = control.convert(location, from: nil)
        guard control.bounds.contains(point) else { return stop() }
        let column = Int((point.x - control.bounds.minX) * CGFloat(icons.count) / control.bounds.width)
        let index = control.userInterfaceLayoutDirection == .rightToLeft ? icons.count - 1 - column : column
        guard icons.indices.contains(index), index != hovered else { return }
        stop()
        hovered = index
        let frames = icons[index].frames
        guard frames.count > 1 else { return }
        playback = Task { [weak self] in
            let start = CACurrentMediaTime()
            var indexInStrip = 0
            while indexInStrip < frames.count {
                let next = start + Double(indexInStrip + 1) / 60
                do { try await Task.sleep(for: .seconds(max(0, next - CACurrentMediaTime()))) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.control?.window?.isVisible == true, self.control?.isEnabled == true,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return self.stop() }
                // 菜单跟踪或主线程繁忙时跳过已过期的帧。
                indexInStrip = Int((CACurrentMediaTime() - start) * 60)
                if indexInStrip < frames.count { self.display(frames[indexInStrip], at: index) }
            }
            self?.display(frames[0], at: index)
        }
    }

    private func display(_ image: NSImage, at index: Int) {
        if let button = control as? NSButton { button.image = image }
        if let picker = control as? NSSegmentedControl, index < picker.segmentCount { picker.setImage(image, forSegment: index) }
    }

    func refreshSelection() {
        guard let picker = control as? NSSegmentedControl else { return }
        for i in icons.indices where i != hovered && i < picker.segmentCount {
            let image = picker.isSelected(forSegment: i) ? icons[i].frames[0] : icons[i].image
            if picker.image(forSegment: i) !== image { picker.setImage(image, forSegment: i) }
        }
    }

    func stop() {
        playback?.cancel()
        playback = nil
        guard let index = hovered else { return }
        hovered = nil
        if control is NSSegmentedControl { refreshSelection() }
        else { display(icons[index].image, at: index) }
    }
}
