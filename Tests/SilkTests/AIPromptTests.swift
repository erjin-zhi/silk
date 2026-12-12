import Foundation
import Testing
@testable import Silk

@Suite struct AIPromptTests {
    @Test func sendsOnlyTheInstructionAndScope() {
        let part = AIPrompt(original: "  选中原文\n", selection: true)
        let request = part.request(instruction: "  润色一下，保留第一句。\n")
        #expect(request.system.contains("不要用代码块围住全文"))
        #expect(request.system.contains("不得编造新信息"))
        #expect(request.system.contains("[[双链]]"))
        #expect(request.user == """
        【编辑要求】
        润色一下，保留第一句。

        【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。

        【文档】
          选中原文

        """)

        let full = AIPrompt(original: "全文", selection: false)
        let whole = full.request(instruction: "增加一个标题")
        #expect(whole.system == request.system)
        #expect(whole.user == "【编辑要求】\n增加一个标题\n\n【文档】\n全文")
    }

    @Test(arguments: [
        "---\ntitle: 私密\n---\n", "+++\ntitle = '私密'\n+++\n",
        "\u{FEFF}--- \r\n标题: 私密\r\n---\t\r\n", "---\n标题: 私密\n...\n",
    ])
    func fullDocumentKeepsHeaderLocalWhileSelectionSendsIt(header: String) {
        let original = header + "正文"
        let full = AIPrompt(original: original, selection: false)
        #expect(full.body == "正文")
        #expect(full.request(instruction: "润色").user == "【编辑要求】\n润色\n\n【文档】\n正文")
        #expect(full.cleaned("\n改写\n").utf8.elementsEqual((header + "改写").utf8))

        let part = AIPrompt(original: original, selection: true)
        #expect(part.body == original)
        #expect(part.request(instruction: "润色").user.hasSuffix(original))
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
        #expect(!full.request(instruction: "润色").user.contains("私密"))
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
}
