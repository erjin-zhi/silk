import Foundation
import Testing
@testable import Silk

@Suite struct AIPromptTests {
    private let action = AIPreset(name: "润色", prompt: "修正语病。")
    private let style = AIPreset(name: "口语化", prompt: "多用短句。")

    @Test func combinesOnlySelectedInstructionsInOrder() {
        let part = AIPrompt(original: "  选中原文\n", selection: true)
        let request = part.request(action: action, style: style, extra: "保留第一句。")
        #expect(request.system.contains("不要用代码块围住全文"))
        #expect(request.system.contains("不得编造新信息"))
        #expect(request.system.contains("[[双链]]"))
        #expect(request.user == """
        【编辑要求：润色】
        修正语病。

        【目标风格：口语化】
        多用短句。
        按这个风格调整措辞和语气，但仍遵守上面的保留规则。

        【补充要求】
        保留第一句。

        【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。

        【文档】
          选中原文

        """)

        let full = AIPrompt(original: "全文", selection: false)
        let extra = full.request(action: nil, style: nil, extra: "增加一个标题")
        #expect(extra.system == request.system)
        #expect(extra.user == "【补充要求】\n增加一个标题\n\n【文档】\n全文")
        let noExtra = full.request(action: action, style: nil, extra: " \t\n")
        #expect(noExtra.user == "【编辑要求：润色】\n修正语病。\n\n【文档】\n全文")
        let styled = full.request(action: nil, style: style, extra: "一句话")
        #expect(styled.user.hasPrefix("【目标风格：口语化】"))
        #expect(styled.user.hasSuffix("【补充要求】\n一句话\n\n【文档】\n全文"))
    }

    @Test(arguments: [
        "---\ntitle: 私密\n---\n", "+++\ntitle = '私密'\n+++\n",
        "\u{FEFF}--- \r\n标题: 私密\r\n---\t\r\n", "---\n标题: 私密\n...\n",
    ])
    func fullDocumentKeepsHeaderLocalWhileSelectionSendsIt(header: String) {
        let original = header + "正文"
        let full = AIPrompt(original: original, selection: false)
        #expect(full.body == "正文")
        #expect(full.request(action: action, style: nil, extra: "").user == "【编辑要求：润色】\n修正语病。\n\n【文档】\n正文")
        #expect(full.cleaned("\n改写\n").utf8.elementsEqual((header + "改写").utf8))

        let part = AIPrompt(original: original, selection: true)
        #expect(part.body == original)
        #expect(part.request(action: action, style: nil, extra: "").user.hasSuffix(original))
        #expect(part.cleaned("改写") == "改写")
    }

    @Test(arguments: ["正文", "---\n未闭合", "+++\n标题\n---\n正文", "前言\n---\n分隔\n---", "---x\n标题\n---"])
    func incompleteOrMisplacedHeadersAreContent(original: String) {
        let full = AIPrompt(original: original, selection: false)
        #expect(full.body == original)
        #expect(full.cleaned("结果") == "结果")
    }

    @Test func headerAloneHasNoBody() {
        let full = AIPrompt(original: "---\n标题: 私密\n---", selection: false)
        #expect(full.body.isEmpty)
        #expect(!full.request(action: action, style: nil, extra: "").user.contains("私密"))
        #expect(full.cleanedBody("```md\n\n```").isEmpty)
    }

    @Test(arguments: ["```", "```md", "```markdown"])
    func stripsSingleOuterFenceAndOnlyBlankLines(fence: String) {
        let output = "\n  \n\(fence)\r\n\n    有缩进  \r\n\r\n末行  \r\n \n```\n\t"
        let body = "    有缩进  \r\n\r\n末行  "
        for suffix in ["", "\n", "\r\n", "\r"] {
            let input = AIPrompt(original: "原文" + suffix, selection: true)
            #expect(input.cleaned(output) == body + suffix)
        }
    }

    @Test(arguments: [
        "```swift\nlet a = 1\n```", "```md\n未闭合", "前言\n```md\n正文\n```",
        "```\n正文\n```\n尾注", "```md\n正文\n```js\ncode\n```\n```",
        "```\nA\n```\n```\nB\n```", "   文本  \n\n    代码\n末尾  ",
    ])
    func preservesCodeAndTextOutsideFences(text: String) {
        let input = AIPrompt(original: "原文\n\n", selection: false)
        #expect(input.cleaned("\n" + text + "\n\n") == text + "\n")
    }

    @Test(arguments: [
        "保留段落", "\n首行空白\n第二行\n", "'''", "尾部''", "反斜杠\\末尾\\",
        "三连\"\"\"和'''、换行\n以及\\n", "保留\r\n换行", "\t制表符\u{1B}",
        "'''\n[[ai.provider]]\nname = '不可注入'\n\"\"\"",
    ])
    func actionCanBeAppendedAndParsedVerbatim(prompt: String) throws {
        let name = "方向\"一\"\\二\n#"
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12)))
        let addition = AIPrompt.actionTOML(name: name, prompt: prompt, date: date)
        #expect(addition.hasPrefix("# 在 Silk 里「存为方向」添加于 2026-12-12\n[[ai.action]]"))
        if prompt.contains("'''") {
            #expect(addition.contains("prompt = \"\"\""))
        } else if prompt == "保留段落" {
            #expect(addition.contains("prompt = '''"))
        }
        let config = ConfigParser.parse("mode = 'read'\n[recent]\nfiles = 2\n\n" + addition + "\n")
        #expect(config.issues.isEmpty)
        #expect(config.tables.map(\.name) == ["", "recent", "ai.action"])
        let table = try #require(config.tables.last)
        #expect(table.array)
        #expect(table.fields["name"]?.value == .string(name))
        #expect(table.fields["prompt"]?.value == .string(prompt))
    }
}
