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
        #expect(request.system.hasSuffix(AIPrompt.outputRules))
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

    @Test func customSystemPromptKeepsFixedOutputRules() {
        var settings = AIConfig()
        settings.systemPrompt = "你是公文编辑。"
        let request = AIPrompt(original: "全文", selection: false).request(instruction: "改", settings: settings)
        #expect(request.system == "你是公文编辑。\n\n" + AIPrompt.outputRules)
    }

    @Test func selectionCarriesMarkedDocumentWithoutHeader() {
        let document = "---\ntitle: 私密\n---\n第一段\n\n第二段\n\n第三段\n"
        let range = (document as NSString).range(of: "第二段")
        let prompt = AIPrompt(original: "第二段", selection: true, document: document, range: range)
        let request = prompt.request(instruction: "润色")
        #expect(request.user == """
        【编辑要求】
        润色

        【说明】下面是整篇文档，要修改的一段用 〔选区开始〕 和 〔选区结束〕 标出。只修改这一段，输出也只包含这一段；标记外的文字只作参考。

        【文档】
        第一段

        〔选区开始〕第二段〔选区结束〕

        第三段

        """)
        #expect(!request.user.contains("私密"))
        #expect(request.sensitive.contains("第二段"))

        var off = AIConfig()
        off.contextLimit = 0
        #expect(prompt.request(instruction: "润色", settings: off).user == """
        【编辑要求】
        润色

        【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。

        【文档】
        第二段
        """)
    }

    @Test func longDocumentKeepsWholeLinesAroundSelection() {
        let lines = (1...40).map { "第\($0)行内容" }
        let document = lines.joined(separator: "\n")
        let range = (document as NSString).range(of: "第20行内容")
        let prompt = AIPrompt(original: "第20行内容", selection: true, document: document, range: range)
        var settings = AIConfig()
        settings.contextLimit = 60
        let user = prompt.request(instruction: "改", settings: settings).user
        let context = String(user.components(separatedBy: "【文档】\n").last!)
        #expect(user.contains("省略处用 …… 表示"))
        #expect(context.hasPrefix("……\n第"))
        #expect(context.hasSuffix("行内容\n……"))
        #expect(context.contains("第19行内容\n〔选区开始〕第20行内容〔选区结束〕\n第21行内容"))
        #expect(!context.contains("第1行内容\n") && !context.contains("第40行"))
        // 只剩一行在开头时，额度都让给后文。
        let top = AIPrompt(original: "第1行内容", selection: true, document: document,
                           range: (document as NSString).range(of: "第1行内容"))
        let head = top.request(instruction: "改", settings: settings).user
        #expect(head.contains("【文档】\n〔选区开始〕第1行内容〔选区结束〕\n第2行内容"))
    }

    @Test func markersEchoedByModelAreRemoved() {
        let prompt = AIPrompt(original: "原文", selection: true, document: "前\n原文\n后",
                              range: NSRange(location: 2, length: 2))
        #expect(prompt.cleaned("前\n〔选区开始〕新文〔选区结束〕\n后") == "新文")
        #expect(prompt.cleaned("〔选区开始〕新文") == "新文")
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
