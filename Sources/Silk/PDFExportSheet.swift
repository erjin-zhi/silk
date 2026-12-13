import AppKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
enum PDFExport {
    enum Page: String { case long, a4 }
    static func render(html: String, template: ImageTemplate?, page: Page, for window: NSWindow, onOverflow: () -> Void = {}) async throws -> Data {
        if let template, page == .long {
            do { return try await ImageExport.layoutPDF(html: html, template: template).data }
            catch ImageExport.Failure.pdfTooTall { try Task.checkCancellation(); onOverflow() }
        }
        let r = PrintRenderer.checkout(preferHTML: html); defer { PrintRenderer.recycle(r) }
        return try await r.a4PDF(html: html, template: template, for: window)
    }
}

@MainActor
final class PDFExportSheet: NSViewController {
    private let html: String, name: String, directory: URL?
    private var prefersLong: Bool
    private(set) var task: Task<Void, Never>?, data: Data?
    let picker: TemplatePicker, page = NSSegmentedControl(labels: ["整页", "A4 分页"], trackingMode: .selectOne, target: nil, action: nil)
    let preview = PDFView(), dimensions = makeLabel(color: .secondaryLabelColor), notice = makeLabel(color: .secondaryLabelColor)
    private let spinner = NSProgressIndicator(), message = makeLabel(wrapping: true)
    private lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
    private lazy var saveButton = NSButton(title: "存储…", target: self, action: #selector(saveTapped))

    init(html: String, name: String, directory: URL?, store: ConfigStore = .shared) {
        self.html = html; self.name = name; self.directory = directory; picker = TemplatePicker(store: store, kind: .pdf)
        prefersLong = store.config.pdfExport.page == "long"; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        page.setAccessibilityLabel("页面"); page.target = self; page.action = #selector(changePage)
        cancelButton.keyEquivalent = "\u{1b}"; saveButton.keyEquivalent = "\r"; saveButton.isEnabled = false
        preview.displayMode = .singlePageContinuous; preview.displayDirection = .vertical; preview.backgroundColor = .underPageBackgroundColor
        preview.wantsLayer = true; preview.layer?.cornerRadius = 10; preview.layer?.masksToBounds = true; preview.setAccessibilityLabel("PDF 预览")
        let size = NSSize(width: 640, height: 650)
        view = layoutExportSheet(size: size, rows: [
            makeStack([makeLabel("导出 PDF", size: 15, weight: .semibold), NSView(), notice]), preview,
            makeStack([picker.styles, picker.manage, page, NSView(), dimensions]), makeStack([NSView(), cancelButton, saveButton]),
        ], preview: preview, spinner: spinner, message: message)
        preferredContentSize = size; picker.load(); picker.onChange = { [weak self] in self?.templateChanged() }
    }

    override func viewDidAppear() { super.viewDidAppear(); if task == nil { templateChanged() } }
    override func viewWillDisappear() { task?.cancel(); super.viewWillDisappear() }

    private func templateChanged() {
        notice.stringValue = ""; let canLong = picker.selectedTemplate != nil
        page.setEnabled(canLong, forSegment: 0); page.selectedSegment = canLong && prefersLong ? 0 : 1; render()
    }
    @objc private func changePage() { prefersLong = page.selectedSegment == 0; render() }

    private func render() {
        guard let window = view.window else { return }
        task?.cancel(); data = nil; preview.document = nil; saveButton.isEnabled = false
        message.isHidden = true; dimensions.stringValue = "正在排版…"; spinner.startAnimation(nil)
        let tpl = picker.selectedTemplate, mode: PDFExport.Page = page.selectedSegment == 0 ? .long : .a4
        task = Task { [weak self, html] in
            do {
                let res = try await PDFExport.render(html: html, template: tpl, page: mode, for: window) {
                    self?.notice.stringValue = ImageExport.Failure.pdfTooTall.localizedDescription
                    self?.page.setEnabled(false, forSegment: 0); self?.page.selectedSegment = 1
                }
                guard let self, !Task.isCancelled else { return }
                guard let doc = PDFDocument(data: res), let first = doc.page(at: 0) else { throw CocoaError(.fileReadCorruptFile) }
                data = res; preview.document = doc; let b = first.bounds(for: .mediaBox)
                preview.scaleFactor = max(1, preview.bounds.width - 24) / b.width
                preview.go(to: PDFDestination(page: first, at: NSPoint(x: b.minX, y: b.maxY)))
                dimensions.stringValue = "\(doc.pageCount) 页 · " + (page.selectedSegment == 0 ? "\(Int(b.width)) × \(Int(b.height).formatted()) pt" : "A4")
                saveButton.isEnabled = true
            } catch { guard let self, !Task.isCancelled else { return }; dimensions.stringValue = ""; message.stringValue = error.localizedDescription; message.isHidden = false }
            self?.spinner.stopAnimation(nil)
        }
    }

    @objc private func cancelTapped() { task?.cancel(); dismiss(nil) }
    @objc private func saveTapped() {
        guard let window = view.window, data != nil else { return }
        let panel = makeSavePanel(name: name + ".pdf", types: [.pdf], directory: directory)
        task = Task { [weak self] in
            guard await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled, let self, let url = panel.url else { return }
            setSaving(true)
            do { try await write(to: url); dismiss(nil) }
            catch { guard !Task.isCancelled else { return }; setSaving(false); await NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
    private func setSaving(_ saving: Bool) {
        picker.isEnabled = !saving; page.isEnabled = !saving; cancelButton.isEnabled = !saving; saveButton.isEnabled = !saving
        if saving { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }
    func write(to url: URL) async throws {
        guard let data else { throw CocoaError(.fileWriteUnknown) }
        try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value; picker.remember()
    }
}
