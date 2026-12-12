import AppKit

/// 两个导出表单共用模板和模板库，各自记住上次成功导出的选择。
@MainActor
final class TemplatePicker: NSObject {
    enum Kind: String {
        case image = "imageTemplate"
        case pdf = "pdfTemplate"
    }

    let styles = NSPopUpButton()
    let manage = NSPopUpButton(frame: .zero, pullsDown: true)
    var onChange: (() -> Void)?
    private let store: ConfigStore
    private let kind: Kind
    private let copyItem = NSMenuItem(title: "拷贝当前模板配置", action: #selector(copyTemplate), keyEquivalent: "")

    init(store: ConfigStore, kind: Kind) {
        self.store = store
        self.kind = kind
        super.init()
        styles.target = self
        styles.action = #selector(selectionChanged)
        styles.autoenablesItems = false
        styles.setAccessibilityLabel(kind == .image ? "图片模板" : "PDF 模板")
        styles.widthAnchor.constraint(equalToConstant: 148).isActive = true
        manage.autoenablesItems = false
        manage.addItem(withTitle: "模板库")
        for item in [copyItem,
                     NSMenuItem(title: "打开配置文件", action: #selector(openConfig), keyEquivalent: ""),
                     NSMenuItem(title: "重新载入配置", action: #selector(reloadTemplates), keyEquivalent: "")] {
            item.target = self
            manage.menu?.addItem(item)
        }
    }

    var selectedTemplate: ImageTemplate? {
        styles.selectedItem?.representedObject as? ImageTemplate
    }

    var isEnabled: Bool {
        get { styles.isEnabled }
        set {
            styles.isEnabled = newValue
            manage.isEnabled = newValue
        }
    }

    func load() {
        let configured = kind == .image ? store.config.imageExport.template : store.config.pdfExport.template
        populate(selecting: configured.isEmpty ? store.defaults.string(forKey: kind.rawValue) : configured)
    }

    func remember() {
        store.defaults.set(styles.titleOfSelectedItem, forKey: kind.rawValue)
    }

    private func populate(selecting name: String?) {
        styles.removeAllItems()
        if kind == .pdf { styles.addItem(withTitle: PDFExportConfig.standardTemplate) }
        for template in store.config.templates {
            let item = NSMenuItem(title: template.name, action: nil, keyEquivalent: "")
            item.representedObject = template
            styles.menu?.addItem(item)
        }
        if styles.numberOfItems > 0 {
            styles.selectItem(at: styles.itemTitles.firstIndex { $0 == name } ?? 0)
        }
        let issues = store.issues.map { $0.text(relativeTo: store.url) }
        manage.toolTip = issues.isEmpty ? nil : issues.joined(separator: "\n")
        manage.item(at: 0)?.title = issues.isEmpty ? "模板库" : "模板库 ⚠"
        selectionChanged()
    }

    @objc private func selectionChanged() {
        copyItem.isEnabled = selectedTemplate != nil
        onChange?()
    }

    @objc private func reloadTemplates() {
        let name = styles.titleOfSelectedItem
        store.reload(manual: true)
        populate(selecting: name)
    }

    @objc private func copyTemplate() {
        guard let selectedTemplate else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(selectedTemplate.toml, forType: .string)
    }

    @objc private func openConfig() { store.openConfig() }
}
