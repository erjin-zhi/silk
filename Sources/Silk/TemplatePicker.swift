import AppKit

@MainActor
final class TemplatePicker: NSObject {
    enum Kind: String { case image = "imageTemplate", pdf = "pdfTemplate" }
    let styles = NSPopUpButton(), manage = NSPopUpButton(frame: .zero, pullsDown: true)
    var onChange: (() -> Void)?
    private let store: ConfigStore, kind: Kind, copyItem = NSMenuItem(title: "拷贝当前模板配置", action: #selector(copyTemplate), keyEquivalent: "")

    init(store: ConfigStore, kind: Kind) {
        self.store = store; self.kind = kind; super.init()
        styles.target = self; styles.action = #selector(selectionChanged); styles.autoenablesItems = false
        styles.setAccessibilityLabel(kind == .image ? "图片模板" : "PDF 模板"); styles.widthAnchor.constraint(equalToConstant: 148).isActive = true
        manage.autoenablesItems = false; manage.addItem(withTitle: "模板库")
        for item in [copyItem, NSMenuItem(title: "打开配置文件", action: #selector(openConfig), keyEquivalent: ""), NSMenuItem(title: "重新载入配置", action: #selector(reloadTemplates), keyEquivalent: "")] {
            item.target = self; manage.menu?.addItem(item)
        }
    }

    var selectedTemplate: ImageTemplate? { styles.selectedItem?.representedObject as? ImageTemplate }
    var isEnabled: Bool { get { styles.isEnabled } set { styles.isEnabled = newValue; manage.isEnabled = newValue } }
    func load() { let cfg = kind == .image ? store.config.imageExport.template : store.config.pdfExport.template; populate(selecting: cfg.isEmpty ? store.defaults.string(forKey: kind.rawValue) : cfg) }
    func remember() { store.defaults.set(styles.titleOfSelectedItem, forKey: kind.rawValue) }

    private func populate(selecting name: String?) {
        styles.removeAllItems(); if kind == .pdf { styles.addItem(withTitle: PDFExportConfig.standardTemplate) }
        for t in store.config.templates { let item = NSMenuItem(title: t.name, action: nil, keyEquivalent: ""); item.representedObject = t; styles.menu?.addItem(item) }
        if styles.numberOfItems > 0 { styles.selectItem(at: styles.itemTitles.firstIndex { $0 == name } ?? 0) }
        let issues = store.issues.map { $0.text(relativeTo: store.url) }
        manage.toolTip = issues.isEmpty ? nil : issues.joined(separator: "\n"); manage.item(at: 0)?.title = issues.isEmpty ? "模板库" : "模板库 ⚠"
        selectionChanged()
    }

    @objc private func selectionChanged() { copyItem.isEnabled = selectedTemplate != nil; onChange?() }
    @objc private func reloadTemplates() { let n = styles.titleOfSelectedItem; store.reload(manual: true); populate(selecting: n) }
    @objc private func copyTemplate() { if let t = selectedTemplate { copyToPasteboard(t.toml) } }
    @objc private func openConfig() { store.openConfig() }
}
