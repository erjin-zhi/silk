import AppKit
import Synchronization
import Testing
@testable import Silk

/// 只在注入表单的临时会话里拦截。等待中的流由「停止」或「取消」结束。
private final class RewriteStream: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[String]>([])
    static let cancellations = Mutex<Set<String>>([])
    static var count: Int { requests.withLock { $0.count } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.requests.withLock { $0.append(url.path) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        func send(_ data: String) {
            client?.urlProtocol(self, didLoad: Data("data: \(data)\n\n".utf8))
        }
        send(#"{"choices":[{"delta":{"reasoning_content":"不展示"}}]}"#)
        send(#"{"choices":[{"delta":{"content":"新的"}}]}"#)
        if url.path.hasPrefix("/wait") { return }
        let reason = url.path.hasPrefix("/short") ? "length" : "stop"
        send(#"{"choices":[{"delta":{"content":"内容"},"finish_reason":"\#(reason)"}]}"#)
        send("[DONE]")
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if let path = request.url?.path, path.hasPrefix("/wait") {
            _ = Self.cancellations.withLock { $0.insert(path) }
        }
    }
}

@MainActor
@Suite(.serialized) struct AIRewriteSheetTests {
    private let dir = TempDir()
    private let suite = "silk-rewrite-sheet-\(UUID().uuidString)"

    private func provider(_ path: String) -> String {
        """
        [[ai.provider]]
        name = "测试模型"
        protocol = "openai"
        model = "mock"
        base-url = "https://silk.invalid/\(path)"
        api-key = "example-test-key"
        """
    }

    private func textView(in view: NSView) -> MarkdownTextView? {
        if let editor = view as? EditorView { return editor.textView }
        for child in view.subviews {
            if let match = textView(in: child) { return match }
        }
        return nil
    }

    private func prepare(config: String, automatic: Bool = true, selected: Bool = false,
                         text: String = "前文\n原文\n后文") throws
        -> (ConfigStore, DocumentViewController, AIRewriteSheet) {
        _ = NSApplication.shared
        RewriteStream.requests.withLock { $0.removeAll() }
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [RewriteStream.self]
        let client = AIClient(session: URLSession(configuration: session))
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = ConfigStore(root: dir.url, defaults: defaults)
        dir.write("config.toml", config)
        store.reload()
        let doc = DocumentViewController(store: store)
        _ = doc.view
        doc.open(dir.write("note.md", text))
        doc.setMode(.source, remember: false)
        if selected {
            let editor = try #require(textView(in: doc.view))
            editor.setSelectedRange((doc.text as NSString).range(of: "原文"))
        }
        let target = try #require(doc.beginRewrite())
        let sheet = AIRewriteSheet(document: doc, target: target, store: store, direction: "润色",
                                   style: "公众号", automatic: automatic, client: client)
        _ = sheet.view
        sheet.viewDidAppear()
        return (store, doc, sheet)
    }

    private func close(_ sheet: AIRewriteSheet, _ store: ConfigStore) {
        sheet.viewWillDisappear()
        store.defaults.removePersistentDomain(forName: suite)
    }

    // 直接派发按钮动作，避免点击动画在并行窗口测试中嵌套主运行循环。
    private func click(_ button: NSButton) {
        guard button.isEnabled else { return }
        #expect(button.sendAction(button.action, to: button.target))
    }

    private func waitFor(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    @Test func exampleNeedsOnlyKeyInFreshConfig() throws {
        let skeleton = try String(contentsOf: ConfigStore.resource("config-template.toml"), encoding: .utf8)
        let (store, _, sheet) = try prepare(config: skeleton)
        defer { close(sheet, store) }
        #expect(!sheet.copyExampleButton.isHiddenOrHasHiddenAncestor)
        #expect(sheet.copyExampleButton.title == "拷贝示例配置")
        let example = AIRewriteSheet.exampleConfig
        #expect(example.contains(#"api-key = "sk-...""#))
        dir.write("config.toml", skeleton + "\n" + example.replacingOccurrences(of: "sk-...", with: "sk-test"))
        store.reload()
        #expect(store.issues.isEmpty)
        #expect(store.config.ai.providers.count == 1)
        #expect(store.config.ai.providers.first?.apiKey == "sk-test")
        #expect(sheet.provider.title == "DeepSeek")
        #expect(sheet.copyExampleButton.isHiddenOrHasHiddenAncestor)
        #expect(sheet.primary.isEnabled && RewriteStream.count == 0)
    }

    @Test func fullScopeUsesBodyOnlyAndHasNoSegmentedControl() throws {
        let text = "---\ntitle: 不发送\n---\n正文🌱"
        let (store, _, sheet) = try prepare(config: "", text: text)
        defer { close(sheet, store) }
        #expect(sheet.scope.superview == nil)
        #expect(sheet.fullScope.superview != nil && sheet.fullScope.stringValue == "全文 · 3 字")
        #expect(sheet.scopeHint.stringValue == "在编辑器里选中一段，可以只改那一段")
        #expect(sheet.scopeHint.textColor == .secondaryLabelColor)
    }

    @Test(arguments: [60_000, 60_001])
    func selectedScopeAndLengthWarningExcludeTheHeaderFromFullBody(count: Int) throws {
        let text = "---\ntitle: 标题\n---\n原文" + String(repeating: "字", count: count - 2)
        let (store, _, sheet) = try prepare(config: "", selected: true, text: text)
        defer { close(sheet, store) }
        #expect(sheet.fullScope.superview == nil)
        #expect(sheet.scope.segmentCount == 2 && sheet.scope.selectedSegment == 0)
        #expect(sheet.scope.label(forSegment: 1) == "全文 \(count.formatted()) 字")
        #expect(sheet.status.stringValue.isEmpty)
        sheet.scope.selectedSegment = 1
        #expect(sheet.scope.sendAction(sheet.scope.action, to: sheet.scope.target))
        #expect(sheet.status.stringValue.contains("文档较长") == (count > 60_000))
        sheet.scope.selectedSegment = 0
        #expect(sheet.scope.sendAction(sheet.scope.action, to: sheet.scope.target))
        #expect(sheet.status.stringValue.isEmpty)
    }

    @Test func addingModelRefreshesOpenSheetWithoutSendingDocument() async throws {
        let (store, doc, sheet) = try prepare(config: "# 暂无模型")
        defer { close(sheet, store) }
        #expect(!sheet.primary.isEnabled)
        #expect(sheet.actions.selected?.name == "润色")
        #expect(sheet.styles.selected?.name == "公众号")
        dir.write("config.toml", provider("manual"))
        store.reload()
        try await waitFor { sheet.primary.isEnabled }
        #expect(sheet.provider.title == "测试模型")
        #expect(sheet.host.stringValue.contains("silk.invalid"))
        #expect(sheet.primary.title == "开始")
        #expect(RewriteStream.count == 0)
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        #expect(RewriteStream.count == 1)
        #expect(!doc.isDirty)
        let saved = store.defaults.persistentDomain(forName: suite) ?? [:]
        #expect(!String(describing: saved).contains("example-test-key"))
    }

    @Test func saveActionAppendsOnceAndSelectsNewDirection() throws {
        let original = "# 保留注释\r\n" + provider("save")
        let (store, doc, sheet) = try prepare(config: original, automatic: false)
        defer { close(sheet, store) }
        let prompt = "保留所有数字和路径 C:\\demo，写成一段。"
        sheet.extra.stringValue = prompt
        try sheet.saveAction(named: "我的方向")
        #expect(store.config.ai.actions.last?.prompt == prompt)
        #expect(sheet.actions.selected?.name == "我的方向")
        let saved = try Data(contentsOf: store.url)
        #expect(saved.starts(with: Data((original + "\n\n# 在 Silk 里「存为方向」添加于 ").utf8)))
        sheet.extra.stringValue = "不要覆盖"
        #expect(throws: (any Error).self) { try sheet.saveAction(named: "我的方向") }
        #expect(throws: (any Error).self) { try sheet.saveAction(named: "润色") }
        #expect(try Data(contentsOf: store.url) == saved)
        #expect(!doc.isDirty)
        #expect(RewriteStream.count == 0)
    }

    @Test func unfinishedConfigNeverAbsorbsNewAction() throws {
        let (store, _, sheet) = try prepare(config: provider("manual"), automatic: false)
        defer { close(sheet, store) }
        let broken = "mode = \"\"\"unfinished"
        dir.write("config.toml", broken)
        sheet.extra.stringValue = "不要覆盖"
        #expect(throws: (any Error).self) { try sheet.saveAction(named: "待保存") }
        #expect(dir.read("config.toml") == broken)
    }

    @Test func refusedReplacementCannotResendStaleContents() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"))
        defer { close(sheet, store) }
        try await waitFor { sheet.primary.title == "替换" }
        let url = dir.write("note.md", "后来写入")
        doc.filesDidChange([url.path])
        click(sheet.primary)
        #expect(doc.text == "后来写入")
        #expect(!sheet.regenerate.isEnabled && !sheet.primary.isEnabled)
        #expect(sheet.copyButton.isEnabled)
        #expect(sheet.status.stringValue.contains("没有写入"))
    }

    @Test func quickActionStreamsThenShowsDiffAndReplacesOnlySelection() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"), selected: true)
        defer { close(sheet, store) }
        try await waitFor { sheet.primary.title == "替换" }
        #expect(sheet.display.selectedSegment == 0)
        #expect(!sheet.comparison.isHidden)
        #expect(sheet.comparison.content?.before == "前文\n原文\n后文")
        #expect(sheet.comparison.content?.after == "前文\n新的内容\n后文")
        #expect(sheet.copyButton.isEnabled && sheet.regenerate.isEnabled)
        #expect(doc.text == "前文\n原文\n后文")
        sheet.display.selectedSegment = 1
        _ = sheet.display.sendAction(sheet.display.action, to: sheet.display.target)
        #expect(sheet.comparison.resultOnly && !sheet.comparison.isHidden)
        sheet.display.selectedSegment = 2
        _ = sheet.display.sendAction(sheet.display.action, to: sheet.display.target)
        #expect(sheet.comparison.isHidden)
        #expect(sheet.output.string.contains("原文"))
        #expect(sheet.output.string.contains("新的内容"))
        #expect(!sheet.output.string.contains("不展示"))
        #expect(!sheet.output.string.contains("前文"))
        click(sheet.regenerate)
        try await waitFor { sheet.primary.title == "替换" && RewriteStream.count == 2 }
        #expect(!sheet.comparison.isHidden && !sheet.comparison.resultOnly)
        click(sheet.primary)
        #expect(doc.text == "前文\n新的内容\n后文")
        #expect(doc.selectedText == "新的内容")
        #expect(doc.isDirty)
    }

    @Test func truncatedResultCanOnlyBeCopiedOrRegenerated() async throws {
        let (store, doc, sheet) = try prepare(config: provider("short"))
        defer { close(sheet, store) }
        try await waitFor { sheet.status.stringValue.contains("截断") }
        #expect(!sheet.primary.isEnabled)
        #expect(sheet.copyButton.isEnabled && sheet.regenerate.isEnabled)
        click(sheet.primary)
        #expect(doc.text == "前文\n原文\n后文")
        #expect(!doc.isDirty)
    }

    @Test(arguments: ["wait-stop", "wait-cancel"])
    func stoppingOrCancellingInterruptsStreamWithoutWritingBack(path: String) async throws {
        let (store, doc, sheet) = try prepare(config: provider(path))
        defer { close(sheet, store) }
        try await waitFor { sheet.primary.title == "停止" && sheet.output.string.contains("新的") }
        if path == "wait-stop" {
            click(sheet.primary)
            #expect(sheet.primary.title == "开始")
        } else {
            click(sheet.cancelButton)
        }
        try await waitFor { RewriteStream.cancellations.withLock { $0.contains("/\(path)/chat/completions") } }
        #expect(!doc.isDirty)
        #expect(doc.text == "前文\n原文\n后文")
    }
}
