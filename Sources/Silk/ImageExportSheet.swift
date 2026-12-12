import AppKit
import UniformTypeIdentifiers

/// 预览、拷贝和存储都用同一张整篇图片，切换格式无需重新排版。
@MainActor
final class ImageExportSheet: NSViewController {
    private let html: String
    private let name: String
    private let directory: URL?
    private var image: CGImage?
    private var task: Task<Void, Never>?

    private let dimensions = NSTextField(labelWithString: "")
    private let library: ImageTemplateLibrary
    private var templates: [ImageTemplate] = []
    private var issues: [String] = []
    private let styles = NSPopUpButton()
    private let manage = NSPopUpButton(frame: .zero, pullsDown: true)
    private let format = NSPopUpButton()
    private let scroll = NSScrollView()
    private let preview = Preview()
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private lazy var cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
    private lazy var copyButton = NSButton(title: "拷贝图片", target: self, action: #selector(copyTapped))
    private lazy var saveButton = NSButton(title: "存储…", target: self, action: #selector(saveTapped))

    init(html: String, name: String, directory: URL?, library: ImageTemplateLibrary = .standard) {
        self.html = html
        self.name = name
        self.directory = directory
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: "导出图片")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        dimensions.textColor = .secondaryLabelColor
        styles.target = self
        styles.action = #selector(render)
        styles.setAccessibilityLabel("图片模板")
        styles.widthAnchor.constraint(equalToConstant: 148).isActive = true
        manage.addItem(withTitle: "模板库")
        for (title, action) in [("复制当前模板", #selector(duplicateTemplate)),
                                ("打开模板文件夹", #selector(openFolder)),
                                ("重新载入模板", #selector(reloadTemplates))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            manage.menu?.addItem(item)
        }
        let header = NSStackView(views: [title, dimensions, NSView(), styles, manage])

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setAccessibilityLabel("图片预览")
        scroll.documentView = preview
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = .underPageBackgroundColor
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        message.alignment = .center
        message.textColor = .secondaryLabelColor

        format.addItems(withTitles: ImageExport.Format.allCases.map(\.title))
        format.selectItem(withTitle: ImageExport.Format.png.title)
        format.setAccessibilityLabel("文件格式")
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.keyEquivalent = "\r"
        let footer = NSStackView(views: [format, NSView(), cancelButton, copyButton, saveButton])

        let size = NSSize(width: 580, height: 610)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        for subview in [header, scroll, footer, spinner, message] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        for row in [header, scroll, footer] {
            row.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20).isActive = true
            row.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20).isActive = true
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 14),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            spinner.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -48),
        ])
        view = root
        preferredContentSize = size
        loadTemplates(selecting: nil)
    }

    override func viewWillDisappear() {
        task?.cancel()
        super.viewWillDisappear()
    }

    // 翻转文档坐标系，让长图默认从顶部开始。短图由 NSImageView 在可见区域居中。
    private final class Preview: NSImageView {
        override var isFlipped: Bool { true }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutPreview()
    }

    private func layoutPreview() {
        guard let image else { return }
        let size = scroll.contentSize
        let height = ceil(size.width * CGFloat(image.height) / CGFloat(image.width))
        let frame = NSSize(width: size.width, height: max(height, size.height))
        guard preview.frame.size != frame else { return }
        let clip = scroll.contentView
        let fraction = clip.bounds.minY / max(1, preview.frame.height - size.height)
        preview.setFrameSize(frame)
        clip.scroll(to: NSPoint(x: 0, y: fraction * (frame.height - size.height)))
        scroll.reflectScrolledClipView(clip)
    }

    private var selectedTemplate: ImageTemplate? {
        let index = styles.indexOfSelectedItem
        return templates.indices.contains(index) ? templates[index] : nil
    }

    private func loadTemplates(selecting id: String?) {
        (templates, issues) = library.load()
        styles.removeAllItems()
        for template in templates {
            // NSPopUpButton.addItem(withTitle:) 会合并同名项。
            let item = NSMenuItem(title: template.name, action: nil, keyEquivalent: "")
            item.toolTip = template.id
            styles.menu?.addItem(item)
        }
        if !templates.isEmpty { styles.selectItem(at: templates.firstIndex { $0.id == id } ?? 0) }
        manage.toolTip = issues.isEmpty ? nil : issues.joined(separator: "\n")
        manage.item(at: 0)?.title = issues.isEmpty ? "模板库" : "模板库 ⚠"
        render()
    }

    @objc private func reloadTemplates() {
        loadTemplates(selecting: selectedTemplate?.id)
        if !issues.isEmpty, let window = view.window {
            let alert = NSAlert()
            alert.messageText = "部分模板无法载入"
            alert.informativeText = issues.joined(separator: "\n")
            alert.beginSheetModal(for: window)
        }
    }

    @objc private func duplicateTemplate() {
        guard let selectedTemplate, let window = view.window else { return }
        do {
            let url = try library.makeCopy(of: selectedTemplate)
            loadTemplates(selecting: url.deletingPathExtension().lastPathComponent)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    @objc private func openFolder() {
        do {
            try FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(library.directory)
        } catch {
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    @objc private func render() {
        task?.cancel()
        image = nil
        preview.image = nil
        guard let template = selectedTemplate else {
            dimensions.stringValue = ""
            message.stringValue = "未找到可用的图片模板。请检查模板文件夹后重新载入。"
            message.isHidden = false
            setBusy(false)
            return
        }
        message.isHidden = true
        dimensions.stringValue = "正在排版…"
        setBusy(true)
        task = Task { [weak self, html] in
            do {
                let result = try await ImageExport.render(html: html, template: template)
                guard !Task.isCancelled, let self else { return }
                image = result
                preview.image = NSImage(cgImage: result, size: .zero)
                dimensions.stringValue = "\(result.width) × \(result.height) px"
                layoutPreview()
            } catch {
                guard !Task.isCancelled, let self else { return }
                dimensions.stringValue = ""
                message.stringValue = error.localizedDescription
                message.isHidden = false
            }
            self?.setBusy(false)
        }
    }

    private func setBusy(_ busy: Bool) {
        // 排版时可以换样式或取消，确认写入后才锁定操作。
        styles.isEnabled = !busy || image == nil
        manage.isEnabled = styles.isEnabled
        cancelButton.isEnabled = styles.isEnabled
        format.isEnabled = styles.isEnabled
        copyButton.isEnabled = !busy && image != nil
        saveButton.isEnabled = copyButton.isEnabled
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func cancelTapped() { dismiss(nil) }

    @objc private func copyTapped() { finish(format: .png, destination: nil) }

    @objc private func saveTapped() {
        guard let window = view.window else { return }
        let selected = ImageExport.Format.allCases[format.indexOfSelectedItem]
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + "." + selected.fileExtension
        panel.allowedContentTypes = [selected.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        task = Task { [weak self] in
            guard await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled, let url = panel.url else { return }
            self?.finish(format: selected, destination: url)
        }
    }

    private func finish(format: ImageExport.Format, destination: URL?) {
        guard let image else { return }
        setBusy(true)
        task = Task { [weak self] in
            do {
                let data = try await ImageExport.encode(image, format: format)
                guard !Task.isCancelled else { return }
                if let destination {
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: destination, options: .atomic)
                    }.value
                } else {
                    let board = NSPasteboard.general
                    board.clearContents()
                    guard board.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
                }
                self?.dismiss(nil)
            } catch {
                guard !Task.isCancelled, let self, let window = view.window else { return }
                setBusy(false)
                await NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }
}
