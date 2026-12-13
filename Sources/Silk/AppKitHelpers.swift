import AppKit
import UniformTypeIdentifiers

@MainActor
extension NSView {
    func pin(to p: NSView, top: CGFloat = 0, bottom: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: p.topAnchor, constant: top), bottomAnchor.constraint(equalTo: p.bottomAnchor, constant: -bottom),
            leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: leading), trailingAnchor.constraint(equalTo: p.trailingAnchor, constant: -trailing),
        ])
    }
    func center(in p: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([centerXAnchor.constraint(equalTo: p.centerXAnchor), centerYAnchor.constraint(equalTo: p.centerYAnchor)])
    }
}

@MainActor func sfSymbol(_ name: String, _ desc: String? = nil) -> NSImage? { NSImage(systemSymbolName: name, accessibilityDescription: desc) }
@MainActor func copyToPasteboard(_ text: String, board: NSPasteboard = .general) { board.clearContents(); board.setString(text, forType: .string) }
@MainActor func makeAlert(_ title: String, info: String = "", style: NSAlert.Style = .warning, buttons: [String] = []) -> NSAlert {
    let a = NSAlert(); a.alertStyle = style; a.messageText = title; a.informativeText = info; buttons.forEach { a.addButton(withTitle: $0) }; return a
}
@MainActor func makeStack(_ views: [NSView], _ orientation: NSUserInterfaceLayoutOrientation = .horizontal, alignment: NSLayoutConstraint.Attribute? = nil, spacing: CGFloat = 8, insets: NSEdgeInsets? = nil) -> NSStackView {
    let s = NSStackView(views: views); s.orientation = orientation; if let alignment { s.alignment = alignment }; s.spacing = spacing; if let insets { s.edgeInsets = insets }; return s
}
@MainActor func makeLabel(_ text: String = "", size: CGFloat? = nil, weight: NSFont.Weight = .regular, color: NSColor? = nil, wrapping: Bool = false) -> NSTextField {
    let f = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    if let size { f.font = .systemFont(ofSize: size, weight: weight) }; if let color { f.textColor = color }; return f
}
@MainActor func makeSavePanel(name: String, types: [UTType], directory: URL?) -> NSSavePanel {
    let p = NSSavePanel(); p.nameFieldStringValue = name; p.allowedContentTypes = types; p.canCreateDirectories = true; p.directoryURL = directory; return p
}

final class KeyablePanel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor
final class FloatingSearchPanel {
    let panel: KeyablePanel, field = NSTextField(), table = NSTableView(), status: NSTextField?

    init(width: CGFloat, height: CGFloat, icon: String, placeholder: String, accessibility: String, rowHeight: CGFloat, columnId: String, hasStatus: Bool,
         delegate: NSTableViewDataSource & NSTableViewDelegate & NSTextFieldDelegate & NSWindowDelegate, pickAction: Selector) {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = true; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true; panel.delegate = delegate
        let glass = NSGlassEffectView(); glass.cornerRadius = 18; let content = NSView()
        let img = NSImageView(image: sfSymbol(icon)!); img.symbolConfiguration = .init(pointSize: 16, weight: .regular); img.contentTintColor = .secondaryLabelColor; img.translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = placeholder; field.font = .systemFont(ofSize: 17); field.focusRingType = .none; field.isBordered = false; field.isBezeled = false
        field.drawsBackground = false; field.usesSingleLineMode = true; field.cell?.isScrollable = true; field.cell?.wraps = false
        field.delegate = delegate; field.translatesAutoresizingMaskIntoConstraints = false; field.setAccessibilityLabel(accessibility)
        table.addTableColumn(NSTableColumn(identifier: .init(columnId))); table.headerView = nil; table.rowHeight = rowHeight; table.style = .plain
        table.backgroundColor = .clear; table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = delegate; table.delegate = delegate; table.target = delegate; table.action = pickAction; table.doubleAction = pickAction
        let scroll = NSScrollView(); scroll.documentView = table; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.translatesAutoresizingMaskIntoConstraints = false
        let sep = NSBox(); sep.boxType = .separator; sep.translatesAutoresizingMaskIntoConstraints = false
        for v in [img, field, sep, scroll] { content.addSubview(v) }
        var c = [
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 14), img.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            img.centerYAnchor.constraint(equalTo: field.centerYAnchor), img.widthAnchor.constraint(equalToConstant: 20),
            field.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 10), field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            sep.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12), sep.leadingAnchor.constraint(equalTo: content.leadingAnchor), sep.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 6), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
        ]
        if hasStatus {
            let st = makeLabel(size: 11, color: .secondaryLabelColor); st.lineBreakMode = .byTruncatingTail; st.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(st)
            c += [st.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6), st.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18), st.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18), st.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)]
            status = st
        } else { c.append(scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8)); status = nil }
        NSLayoutConstraint.activate(c); glass.contentView = content; panel.contentView = glass
    }

    func present(over window: NSWindow, width: CGFloat, height: CGFloat, topOffset: CGFloat) {
        let f = window.frame; panel.setFrame(NSRect(x: f.midX - width / 2, y: f.maxY - topOffset - height, width: width, height: height), display: false)
        window.addChildWindow(panel, ordered: .above); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(field)
    }
    func dismiss() { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
    func handleCommand(_ sel: Selector, count: Int, onPick: () -> Void, onClose: () -> Void) -> Bool {
        func move(_ step: Int) { guard count > 0 else { return }; let r = max(0, min(count - 1, table.selectedRow + step)); table.selectRowIndexes([r], byExtendingSelection: false); table.scrollRowToVisible(r) }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): onPick(); case #selector(NSResponder.cancelOperation(_:)): onClose()
        default: return false
        }
        return true
    }
}

@MainActor
final class TwoLineCell: NSTableCellView {
    let title = makeLabel(), subtitle = makeLabel(size: 11, color: .secondaryLabelColor)
    init(_ id: NSUserInterfaceItemIdentifier, titleFont: NSFont? = nil, titleBreak: NSLineBreakMode = .byTruncatingMiddle, spacing: CGFloat = 1) {
        super.init(frame: .zero); identifier = id
        let icon = NSImageView(image: sfSymbol("doc.text")!); icon.contentTintColor = .secondaryLabelColor
        if let titleFont { title.font = titleFont }; title.lineBreakMode = titleBreak; title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.lineBreakMode = .byTruncatingHead; subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = makeStack([icon, makeStack([title, subtitle], .vertical, alignment: .leading, spacing: spacing)], spacing: 10, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10))
        row.translatesAutoresizingMaskIntoConstraints = false; addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor), row.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

@MainActor
func layoutExportSheet(size: NSSize, rows: [NSView], preview: NSView, spinner: NSProgressIndicator, message: NSTextField) -> NSView {
    spinner.style = .spinning; spinner.isDisplayedWhenStopped = false; message.alignment = .center; message.textColor = .secondaryLabelColor
    let root = NSView(frame: NSRect(origin: .zero, size: size))
    for v in rows + [spinner, message] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
    var c = [rows.first!.topAnchor.constraint(equalTo: root.topAnchor, constant: 18), rows.last!.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18), message.widthAnchor.constraint(equalTo: preview.widthAnchor, constant: -48)]
    for (i, row) in rows.enumerated() {
        c += [row.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), row.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20)]
        if i > 0 { c.append(row.topAnchor.constraint(equalTo: rows[i - 1].bottomAnchor, constant: 14)) }
    }
    spinner.center(in: preview); message.center(in: preview); NSLayoutConstraint.activate(c); return root
}
