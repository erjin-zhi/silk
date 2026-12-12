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
@Suite(.serialized) struct AIRewritePopoverTests {
    private let dir = TempDir()
    private let suite = "silk-rewrite-popover-\(UUID().uuidString)"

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

    private func prepare(config: String, instruction: String = "润色一下", selected: Bool = false,
                         text: String = "前文\n原文\n后文") throws
        -> (ConfigStore, DocumentViewController, AIRewritePopover) {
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
        let sheet = AIRewritePopover(document: doc, target: target, store: store, instruction: instruction, client: client)
        _ = sheet.view
        sheet.viewDidAppear()
        return (store, doc, sheet)
    }

    private func close(_ sheet: AIRewritePopover, _ store: ConfigStore) {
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
        let example = AIRewritePopover.exampleConfig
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

    @Test func fullScopeUsesBodyOnlyAndHidesScopeSwitch() throws {
        let text = "---\ntitle: 不发送\n---\n正文🌱"
        let (store, _, sheet) = try prepare(config: "", text: text)
        defer { close(sheet, store) }
        #expect(!sheet.scope.isHidden && sheet.scope.selectedSegment == 1)
        #expect(!sheet.scope.isEnabled(forSegment: 0) && sheet.scope.isEnabled(forSegment: 1))
        #expect(sheet.quote.stringValue == "全文 · 3 字")
        #expect(sheet.view.fittingSize.width == AIRewritePopover.width)
    }

    @Test(arguments: [60_000, 60_001])
    func selectionIsQuotedAndLengthWarningExcludesTheHeader(count: Int) throws {
        let text = "---\ntitle: 标题\n---\n原文" + String(repeating: "字", count: count - 2)
        let (store, _, sheet) = try prepare(config: "", selected: true, text: text)
        defer { close(sheet, store) }
        #expect(!sheet.scope.isHidden && sheet.scope.selectedSegment == 0)
        #expect(sheet.quote.stringValue == "「原文」")
        #expect(sheet.status.stringValue.isEmpty)
        sheet.scope.selectedSegment = 1
        #expect(sheet.scope.sendAction(sheet.scope.action, to: sheet.scope.target))
        #expect(sheet.quote.stringValue.hasPrefix("全文 · \(count.formatted()) 字"))
        #expect(sheet.status.stringValue.contains("文档较长") == (count > 60_000))
        sheet.scope.selectedSegment = 0
        #expect(sheet.scope.sendAction(sheet.scope.action, to: sheet.scope.target))
        #expect(sheet.quote.stringValue == "「原文」")
        #expect(sheet.status.stringValue.isEmpty)
    }

    @Test func addingModelRefreshesOpenSheetWithoutSendingDocument() async throws {
        let (store, doc, sheet) = try prepare(config: "# 暂无模型")
        defer { close(sheet, store) }
        #expect(!sheet.primary.isEnabled)
        #expect(sheet.instruction.stringValue == "润色一下")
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

    @Test func emptyInstructionCannotStartAndRecentInstructionsAreRemembered() async throws {
        let (store, _, sheet) = try prepare(config: provider("rewrite"), instruction: " \n")
        defer { close(sheet, store) }
        #expect(sheet.instruction.placeholderString?.isEmpty == false)
        #expect(!sheet.primary.isEnabled)
        for text in ["精简到一半", "口语化一点", "精简到一半"] {
            sheet.instruction.stringValue = "  \(text) "
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            #expect(sheet.primary.isEnabled)
            click(sheet.primary)
            try await waitFor { sheet.primary.title == "替换" }
        }
        #expect(sheet.recentInstructions == ["精简到一半", "口语化一点"])
        #expect(sheet.instruction.objectValues as? [String] == ["精简到一半", "口语化一点"])
        #expect(RewriteStream.count == 3)
        let sent = try #require(sheet.recentInstructions.first)
        #expect(!sent.hasPrefix(" "))
    }

    @Test func changingInstructionAfterResultRegeneratesInsteadOfReplacing() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"))
        defer { close(sheet, store) }
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        sheet.instruction.stringValue = "换个说法"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(sheet.primary.title == "开始" && sheet.primary.isEnabled)
        #expect(sheet.copyButton.isEnabled)
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" && RewriteStream.count == 2 }
        #expect(doc.text == "前文\n原文\n后文")
        #expect(sheet.recentInstructions.first == "换个说法")
    }

    @Test func refusedReplacementCannotResendStaleContents() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"))
        defer { close(sheet, store) }
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        let url = dir.write("note.md", "后来写入")
        doc.filesDidChange([url.path])
        click(sheet.primary)
        #expect(doc.text == "后来写入")
        #expect(!sheet.regenerate.isEnabled && !sheet.primary.isEnabled)
        #expect(sheet.copyButton.isEnabled)
        #expect(sheet.status.stringValue.contains("没有写入"))
    }

    @Test func selectionStreamsThenShowsDiffAndReplacesOnlySelection() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"), selected: true)
        defer { close(sheet, store) }
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        #expect(sheet.display.selectedSegment == 0 && !sheet.display.isHidden)
        #expect(sheet.output.string.contains("原文"))
        #expect(sheet.output.string.contains("新的内容"))
        #expect(!sheet.output.string.contains("不展示"))
        #expect(!sheet.output.string.contains("前文"))
        #expect(sheet.copyButton.isEnabled && sheet.regenerate.isEnabled)
        #expect(doc.text == "前文\n原文\n后文")
        sheet.display.selectedSegment = 1
        _ = sheet.display.sendAction(sheet.display.action, to: sheet.display.target)
        #expect(sheet.output.string == "新的内容")
        click(sheet.regenerate)
        try await waitFor { sheet.primary.title == "替换" && RewriteStream.count == 2 }
        #expect(sheet.display.selectedSegment == 0)
        click(sheet.primary)
        #expect(doc.text == "前文\n新的内容\n后文")
        #expect(doc.selectedText == "新的内容")
        #expect(doc.isDirty)
    }

    @Test func newSelectionReplacesQuoteAndOldResult() async throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"), selected: true)
        defer { close(sheet, store) }
        var notified = 0
        doc.onRewriteSelectionChange = { _, _ in notified += 1 }
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        let editor = try #require(textView(in: doc.view))
        // 编辑器选区变了会通知窗口；选的还是原来那段、只选到空白都不换。
        editor.setSelectedRange((doc.text as NSString).range(of: "后文"))
        #expect(notified == 1)
        #expect(sheet.followSelection(previewContext: nil))
        #expect(sheet.quote.stringValue == "「后文」")
        #expect(sheet.primary.title == "开始" && sheet.output.string.isEmpty)
        #expect(sheet.instruction.stringValue == "润色一下")
        #expect(!sheet.followSelection(previewContext: nil))
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        #expect(!sheet.followSelection(previewContext: nil))
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "替换" }
        click(sheet.primary)
        #expect(doc.text == "前文\n原文\n新的内容")
    }

    @Test func newSelectionAfterWholeDocumentSwitchesBackToSelection() throws {
        let (store, doc, sheet) = try prepare(config: provider("rewrite"))
        defer { close(sheet, store) }
        #expect(!sheet.scope.isEnabled(forSegment: 0))
        let editor = try #require(textView(in: doc.view))
        editor.setSelectedRange((doc.text as NSString).range(of: "原文"))
        #expect(sheet.followSelection(previewContext: nil))
        #expect(sheet.scope.isEnabled(forSegment: 0) && sheet.scope.selectedSegment == 0)
        // 手动切回全文后，同一个选区再报一次不会又被拉回「选中」。
        sheet.scope.selectedSegment = 1
        _ = sheet.scope.sendAction(sheet.scope.action, to: sheet.scope.target)
        #expect(sheet.quote.stringValue.hasPrefix("全文"))
        #expect(!sheet.followSelection(previewContext: nil))
        #expect(sheet.scope.selectedSegment == 1)
    }

    @Test func runningGenerationKeepsItsSelection() async throws {
        let (store, doc, sheet) = try prepare(config: provider("wait-follow"), selected: true)
        defer { close(sheet, store) }
        click(sheet.primary)
        try await waitFor { sheet.primary.title == "停止" }
        let editor = try #require(textView(in: doc.view))
        editor.setSelectedRange((doc.text as NSString).range(of: "后文"))
        #expect(!sheet.followSelection(previewContext: nil))
        #expect(sheet.quote.stringValue == "「原文」")
        click(sheet.primary)
    }

    @Test func truncatedResultCanOnlyBeCopiedOrRegenerated() async throws {
        let (store, doc, sheet) = try prepare(config: provider("short"))
        defer { close(sheet, store) }
        click(sheet.primary)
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
        click(sheet.primary)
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
