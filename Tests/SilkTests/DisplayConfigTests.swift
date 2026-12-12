import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct DisplayConfigTests {
    @Test func 快捷键调整仅在配置值不变时保留() {
        let size = DisplayAdjustment.editorFontSize
        #expect(size.retained(19, baseline: 18, configured: 18) == 19)
        #expect(size.retained(19, baseline: 18, configured: 16) == nil)
        #expect(size.retained(19, baseline: nil, configured: 15) == 19)
        #expect(size.retained(19, baseline: nil, configured: 16) == nil)
        #expect(size.retained(40, baseline: 15, configured: 15) == nil)
        let zoom = DisplayAdjustment.zoom
        #expect(zoom.retained(1.2, baseline: 1.1, configured: 1.1) == 1.2)
        #expect(zoom.retained(1.2, baseline: 1.1, configured: 1) == nil)
        #expect(zoom.retained(1.2, baseline: nil, configured: 1) == 1.2)
    }

    @Test func 记住调整值并在配置变化时同步所有窗口() {
        let dir = TempDir()
        let suite = "silk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConfigStore(root: dir.url, defaults: defaults)
        dir.write("config.toml", "editor-font-size = 18\nzoom = 1.1")
        store.reload()
        let doc = DocumentViewController(store: store)
        #expect(doc.editorFontSize == 18)
        #expect(doc.zoom == 1.1)
        doc.changeEditorFontSize(by: 1)
        doc.changeZoom(by: 1)
        let other = DocumentViewController(store: store)
        #expect(other.editorFontSize == 19)
        #expect(other.zoom == 1.2)
        dir.write("config.toml", "editor-font-size = 16\nzoom = 1.1")
        store.reload()
        #expect(doc.editorFontSize == 16)
        #expect(other.editorFontSize == 16)
        #expect(doc.zoom == 1.2)
        #expect(defaults.object(forKey: "editorFontSize") == nil)

        dir.write("config.toml", "editor-font-size = 18\nzoom = 1.5")
        store.reload()
        #expect(doc.editorFontSize == 18)
        #expect(doc.zoom == 1.5)
        #expect(other.zoom == 1.5)
        #expect(defaults.object(forKey: "zoom") == nil)
        doc.changeEditorFontSize(by: 1)
        doc.changeEditorFontSize(by: 0)
        doc.changeZoom(by: 0)
        #expect(doc.editorFontSize == 18)
        #expect(doc.zoom == 1)
    }

    @Test func 指定模式只影响之后打开的文件且不覆盖上次选择() {
        let dir = TempDir()
        let suite = "silk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConfigStore(root: dir.url, defaults: defaults)
        let doc = DocumentViewController(store: store)
        _ = doc.view
        let a = dir.write("a.md", "甲")
        let b = dir.write("b.md", "乙")
        doc.open(a)
        doc.setMode(.source)
        dir.write("config.toml", "mode = 'read'")
        store.reload()
        #expect(doc.mode == .source)
        doc.open(b)
        #expect(doc.mode == .read)
        doc.setMode(.split)
        #expect(defaults.string(forKey: "viewMode") == "source")
        doc.open(a)
        #expect(doc.mode == .read)
        dir.write("config.toml", "mode = 'last'")
        store.reload()
        doc.open(b)
        #expect(doc.mode == .source)
    }

    @Test func 自定义字体用于已有内容和新输入() throws {
        let editor = EditorView(fontSize: 15)
        editor.setText("text\n# title\n*word*")
        editor.setFont(size: 18, name: "Menlo-Regular")
        let base = try #require(NSFont(name: "Menlo-Regular", size: 18))
        let storage = try #require(editor.textView.textStorage)
        #expect(editor.textView.typingAttributes[.font] as? NSFont == base)
        #expect(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == base)
        let manager = NSFontManager.shared
        #expect(storage.attribute(.font, at: 5, effectiveRange: nil) as? NSFont == manager.convert(base, toHaveTrait: .boldFontMask))
        #expect(storage.attribute(.font, at: 14, effectiveRange: nil) as? NSFont == manager.convert(base, toHaveTrait: .italicFontMask))
    }
}
