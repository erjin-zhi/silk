import AppKit
import UniformTypeIdentifiers

@MainActor
final class ImageExportSheet: NSViewController {
    private let html: String, name: String, directory: URL?, store: ConfigStore
    private var image: CGImage?, task: Task<Void, Never>?
    private let dimensions = makeLabel(color: .secondaryLabelColor), picker: TemplatePicker, format = NSPopUpButton()
    private let scroll = NSScrollView(), preview = Preview(), spinner = NSProgressIndicator(), message = makeLabel(wrapping: true)
    private lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
    private lazy var copyButton = NSButton(title: "拷贝图片", target: self, action: #selector(copyTapped))
    private lazy var saveButton = NSButton(title: "存储…", target: self, action: #selector(saveTapped))

    init(html: String, name: String, directory: URL?, store: ConfigStore = .shared) {
        self.html = html; self.name = name; self.directory = directory; self.store = store
        picker = TemplatePicker(store: store, kind: .image); super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        preview.imageScaling = .scaleProportionallyUpOrDown; preview.setAccessibilityLabel("图片预览")
        scroll.documentView = preview; scroll.hasVerticalScroller = true; scroll.backgroundColor = .underPageBackgroundColor
        scroll.wantsLayer = true; scroll.layer?.cornerRadius = 10; scroll.layer?.masksToBounds = true
        format.addItems(withTitles: ImageExport.Format.allCases.map(\.title))
        format.selectItem(withTitle: store.config.imageExport.format.uppercased()); format.setAccessibilityLabel("文件格式")
        cancelButton.keyEquivalent = "\u{1b}"; saveButton.keyEquivalent = "\r"
        let size = NSSize(width: 580, height: 610)
        view = layoutExportSheet(size: size, rows: [
            makeStack([makeLabel("导出图片", size: 15, weight: .semibold), dimensions, NSView(), picker.styles, picker.manage]), scroll,
            makeStack([format, NSView(), cancelButton, copyButton, saveButton]),
        ], preview: scroll, spinner: spinner, message: message)
        preferredContentSize = size; picker.onChange = { [weak self] in self?.render() }; picker.load()
    }

    override func viewWillDisappear() { task?.cancel(); super.viewWillDisappear() }
    private final class Preview: NSImageView { override var isFlipped: Bool { true } }
    override func viewDidLayout() { super.viewDidLayout(); layoutPreview() }

    private func layoutPreview() {
        guard let image else { return }
        let size = scroll.contentSize, frame = NSSize(width: size.width, height: max(ceil(size.width * CGFloat(image.height) / CGFloat(image.width)), size.height))
        guard preview.frame.size != frame else { return }
        let clip = scroll.contentView, frac = clip.bounds.minY / max(1, preview.frame.height - size.height)
        preview.setFrameSize(frame); clip.scroll(to: NSPoint(x: 0, y: frac * (frame.height - size.height))); scroll.reflectScrolledClipView(clip)
    }

    private func render() {
        task?.cancel(); image = nil; preview.image = nil
        guard let template = picker.selectedTemplate else {
            dimensions.stringValue = ""; message.stringValue = "未找到可用的图片模板。请检查配置文件后重新载入。"; message.isHidden = false; setBusy(false); return
        }
        message.isHidden = true; dimensions.stringValue = "正在排版…"; setBusy(true)
        task = Task { [weak self, html] in
            do {
                let res = try await ImageExport.render(html: html, template: template); guard !Task.isCancelled, let self else { return }
                image = res; preview.image = NSImage(cgImage: res, size: .zero); dimensions.stringValue = "\(res.width) × \(res.height) px"; layoutPreview()
            } catch { guard !Task.isCancelled, let self else { return }; dimensions.stringValue = ""; message.stringValue = error.localizedDescription; message.isHidden = false }
            self?.setBusy(false)
        }
    }

    private func setBusy(_ busy: Bool) {
        picker.isEnabled = !busy || image == nil; cancelButton.isEnabled = picker.isEnabled; format.isEnabled = picker.isEnabled
        copyButton.isEnabled = !busy && image != nil; saveButton.isEnabled = copyButton.isEnabled
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func cancelTapped() { dismiss(nil) }
    @objc private func copyTapped() { finish(format: .png, destination: nil) }
    @objc private func saveTapped() {
        guard let window = view.window else { return }
        let sel = ImageExport.Format.allCases[format.indexOfSelectedItem]
        let panel = makeSavePanel(name: "\(name).\(sel.fileExtension)", types: [sel.contentType], directory: directory)
        task = Task { [weak self] in guard await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled, let url = panel.url else { return }; self?.finish(format: sel, destination: url) }
    }

    private func finish(format: ImageExport.Format, destination: URL?) {
        guard let image else { return }
        setBusy(true)
        task = Task { [weak self] in
            do {
                let data = try await ImageExport.encode(image, format: format); guard !Task.isCancelled else { return }
                if let destination { try await Task.detached(priority: .userInitiated) { try data.write(to: destination, options: .atomic) }.value }
                else { let b = NSPasteboard.general; b.clearContents(); guard b.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) } }
                self?.picker.remember(); self?.store.defaults.set(format.rawValue, forKey: "imageFormat"); self?.dismiss(nil)
            } catch { guard !Task.isCancelled, let self, let window = view.window else { return }; setBusy(false); await NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}
