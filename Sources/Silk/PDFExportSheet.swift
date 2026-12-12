import AppKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
enum PDFExport {
    enum Page: String { case long, a4 }

    /// 表单和调试导出共用。只有套用模板的整页 PDF 才绕过系统分页。
    static func render(html: String, template: ImageTemplate?, page: Page, for window: NSWindow,
                       onOverflow: () -> Void = {}) async throws -> Data {
        if let template, page == .long {
            do {
                return try await ImageExport.layoutPDF(html: html, template: template).data
            } catch ImageExport.Failure.pdfTooTall {
                try Task.checkCancellation()
                onOverflow()
            }
        }
        return try await PrintRenderer().a4PDF(html: html, template: template, for: window)
    }
}

@MainActor
final class PDFExportSheet: NSViewController {
    private let html: String
    private let name: String
    private let directory: URL?
    private var prefersLong: Bool
    private(set) var task: Task<Void, Never>?
    private(set) var data: Data?

    let picker: TemplatePicker
    let page = NSSegmentedControl(labels: ["整页", "A4 分页"], trackingMode: .selectOne, target: nil, action: nil)
    let preview = PDFView()
    let dimensions = NSTextField(labelWithString: "")
    let notice = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
    private lazy var saveButton = NSButton(title: "存储…", target: self, action: #selector(saveTapped))

    init(html: String, name: String, directory: URL?, store: ConfigStore = .shared) {
        self.html = html
        self.name = name
        self.directory = directory
        picker = TemplatePicker(store: store, kind: .pdf)
        prefersLong = store.config.pdfExport.page == "long"
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: "导出 PDF")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        notice.textColor = .secondaryLabelColor
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        dimensions.textColor = .secondaryLabelColor
        page.setAccessibilityLabel("页面")
        page.target = self
        page.action = #selector(changePage)
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.keyEquivalent = "\r"
        saveButton.isEnabled = false
        let header = NSStackView(views: [title, NSView(), notice])
        let settings = NSStackView(views: [picker.styles, picker.manage, page, NSView(), dimensions])
        let footer = NSStackView(views: [NSView(), cancelButton, saveButton])

        preview.displayMode = .singlePageContinuous
        preview.displayDirection = .vertical
        preview.backgroundColor = .underPageBackgroundColor
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 10
        preview.layer?.masksToBounds = true
        preview.setAccessibilityLabel("PDF 预览")
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        message.alignment = .center
        message.textColor = .secondaryLabelColor

        let size = NSSize(width: 640, height: 650)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        for subview in [header, preview, settings, footer, spinner, message] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        for row in [header, preview, settings, footer] {
            row.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20).isActive = true
            row.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20).isActive = true
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            preview.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            settings.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 14),
            footer.topAnchor.constraint(equalTo: settings.bottomAnchor, constant: 14),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            spinner.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            message.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            message.widthAnchor.constraint(equalTo: preview.widthAnchor, constant: -48),
        ])
        view = root
        preferredContentSize = size
        picker.load()
        picker.onChange = { [weak self] in self?.templateChanged() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if task == nil { templateChanged() }
    }

    override func viewWillDisappear() {
        task?.cancel()
        super.viewWillDisappear()
    }

    private func templateChanged() {
        notice.stringValue = ""
        let canUseLong = picker.selectedTemplate != nil
        page.setEnabled(canUseLong, forSegment: 0)
        page.selectedSegment = canUseLong && prefersLong ? 0 : 1
        render()
    }

    @objc private func changePage() {
        prefersLong = page.selectedSegment == 0
        render()
    }

    private func render() {
        guard let window = view.window else { return }
        task?.cancel()
        data = nil
        preview.document = nil
        saveButton.isEnabled = false
        message.isHidden = true
        dimensions.stringValue = "正在排版…"
        spinner.startAnimation(nil)
        let template = picker.selectedTemplate
        let mode: PDFExport.Page = page.selectedSegment == 0 ? .long : .a4
        task = Task { [weak self, html] in
            do {
                let result = try await PDFExport.render(html: html, template: template, page: mode, for: window) {
                    self?.notice.stringValue = ImageExport.Failure.pdfTooTall.localizedDescription
                    self?.page.setEnabled(false, forSegment: 0)
                    self?.page.selectedSegment = 1
                }
                guard let self, !Task.isCancelled else { return }
                guard let doc = PDFDocument(data: result), let first = doc.page(at: 0) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                data = result
                preview.document = doc
                let bounds = first.bounds(for: .mediaBox)
                // 按页宽预览，长文从顶端开始，避免整页缩成一条细线。
                preview.scaleFactor = max(1, preview.bounds.width - 24) / bounds.width
                preview.go(to: PDFDestination(page: first, at: NSPoint(x: bounds.minX, y: bounds.maxY)))
                let paper = page.selectedSegment == 0 ? "\(Int(bounds.width)) × \(Int(bounds.height).formatted()) pt" : "A4"
                dimensions.stringValue = "\(doc.pageCount) 页 · \(paper)"
                saveButton.isEnabled = true
            } catch {
                guard let self, !Task.isCancelled else { return }
                dimensions.stringValue = ""
                message.stringValue = error.localizedDescription
                message.isHidden = false
            }
            self?.spinner.stopAnimation(nil)
        }
    }

    @objc private func cancelTapped() {
        task?.cancel()
        dismiss(nil)
    }

    @objc private func saveTapped() {
        guard let window = view.window, data != nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        task = Task { [weak self] in
            guard await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled,
                  let self, let url = panel.url else { return }
            setSaving(true)
            do {
                try await write(to: url)
                dismiss(nil)
            } catch {
                guard !Task.isCancelled else { return }
                setSaving(false)
                await NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    private func setSaving(_ saving: Bool) {
        picker.isEnabled = !saving
        page.isEnabled = !saving
        cancelButton.isEnabled = !saving
        saveButton.isEnabled = !saving
        if saving { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    /// 保存的字节与预览一致，即使源文件或配置在此期间变化也不重新排版。
    func write(to url: URL) async throws {
        guard let data else { throw CocoaError(.fileWriteUnknown) }
        try await Task.detached(priority: .userInitiated) {
            try data.write(to: url, options: .atomic)
        }.value
        picker.remember()
    }
}
