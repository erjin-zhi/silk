import Foundation
import Testing
@testable import Silk

@MainActor
@Suite struct AIConfigTests {
    private let provider = """
    [[ai.provider]]
    name = "本地"
    protocol = "openai"
    model = "demo"
    base-url = "http://localhost:11434/v1"
    """

    @Test func 内置顺序与覆盖() throws {
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        store.reload()
        let ai = store.config.ai
        #expect(store.issues.isEmpty)
        #expect(ai.providers.isEmpty && ai.defaultProvider.isEmpty)
        #expect(ai.builtinActions && ai.builtinStyles)
        #expect(ai.actions.map(\.name) == ["整理排版", "润色", "精简", "扩写", "提炼要点"])
        #expect(ai.styles.map(\.name) == ["公众号", "小红书", "正式汇报", "口语化"])
        #expect((ai.actions + ai.styles).allSatisfy { !$0.hint.isEmpty && !$0.prompt.isEmpty })
        #expect(ai.bindings["润色"] == Keybind.parse("ctrl+opt+2"))
        dir.write("config.toml", """
        [[ai.action]]
        name = '润色'
        prompt = '改写测试'
        [[ai.style]]
        name = '小红书'
        enabled = false
        [[ai.style]]
        name = '周报'
        prompt = '分点'
        """)
        store.reload()
        let current = store.config.ai
        #expect(store.issues.isEmpty)
        #expect(current.actions[1].prompt == "改写测试")
        #expect(current.actions[1].hint == ai.actions[1].hint)
        #expect(current.bindings == ai.bindings)
        #expect(current.styles.map(\.name) == ["公众号", "正式汇报", "口语化", "周报"])
        dir.write("config.toml", """
        [ai]
        builtin-actions = false
        builtin-styles = false
        [[ai.style]]
        name = "缺少提示"
        [[ai.action]]
        name = "空"
        prompt = " "
        [[ai.action]]
        name = "超长"
        prompt = "\(String(repeating: "字", count: 22000))"
        [[ai.style]]
        name = '周报'
        prompt = '分点'
        """)
        store.reload()
        #expect(store.config.ai.styles.map(\.name) == ["周报"])
        #expect(store.config.ai.actions.isEmpty)
        #expect(store.issues.count == 3)
    }

    @Test func 模型校验与边界() {
        let invalid = ["name", "protocol", "model", "base-url"].map { field in
            provider.split(separator: "\n").filter { !$0.hasPrefix(field) }.joined(separator: "\n")
        } + [provider.replacingOccurrences(of: "openai", with: "bad"),
             provider.replacingOccurrences(of: "localhost", with: "example.com"),
             provider.replacingOccurrences(of: "demo", with: "  ")]
        let options = ["max-tokens = 255", "max-tokens = 200001", "temperature = -0.1", "temperature = 2.1",
                       "timeout = 9", "timeout = 1801", "api-key = 'env:'", "api-key = 'env:$KEY'", "api-key = 'env:K EY'"]
        for input in invalid + options.map({ provider + "\n" + $0 }) {
            let user = ConfigParser.parse(input)
            var issues = user.issues
            let config = SilkConfig.load(builtins: ParsedConfig(), user: user, issues: &issues)
            #expect(!issues.isEmpty)
            #expect(config.ai.providers.isEmpty)
        }
        let dir = TempDir()
        let store = ConfigStore(root: dir.url)
        for (tokens, temp, timeout) in [(256, 0, 10), (200000, 2, 1800)] {
            dir.write("config.toml", provider + "\nmax-tokens = \(tokens)\ntemperature = \(temp)\ntimeout = \(timeout)")
            store.reload()
            #expect(store.issues.isEmpty)
            #expect(store.config.ai.providers.first?.temperature == Double(temp))
            #expect(store.config.ai.providers.first?.maxTokens == tokens)
            #expect(store.config.ai.providers.first?.timeout == timeout)
        }
    }

    @Test func 模型按首次定义去重且不保存凭证() throws {
        let env = DraftAndLaunchTests.Env()
        let store = ConfigStore(root: env.dir.url, defaults: env.defaults)
        env.dir.write("config.toml", "config-file = 'secrets.toml'\n[ai]\ndefault-provider = '缺失'\n" + provider)
        env.dir.write("secrets.toml", provider.replacingOccurrences(of: "demo", with: "second") + """

        [[ai.provider]]
        name = 'Claude'
        protocol = 'anthropic'
        base-url = 'https://example.com'
        model = 'claude'
        api-key = 'test-do-not-persist'
        temperature = 0.2
        """)
        store.reload()
        #expect(store.config.ai.providers.map(\.name) == ["本地", "Claude"])
        #expect(store.config.ai.defaultProvider == "本地")
        let first = try #require(store.config.ai.providers.first)
        #expect(first.model == "demo" && first.timeout == 180 && first.maxTokens == 16000)
        #expect(store.config.ai.providers.last?.temperature == nil)
        #expect(store.issues.count == 3)
        #expect(store.issues.contains { $0.text(relativeTo: store.url).contains("secrets.toml 第 2 行") })
        #expect(store.issues.contains { $0.message == "anthropic 协议不支持 temperature，已忽略" })
        #expect(!store.issues.contains { $0.message.contains("test-do-not-persist") })
        #expect(!env.defaults.dictionaryRepresentation().description.contains("test-do-not-persist"))
    }
}
