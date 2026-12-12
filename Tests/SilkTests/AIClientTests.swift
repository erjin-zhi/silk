import Foundation
import Synchronization
import Testing
@testable import Silk

@Suite(.serialized) struct AIClientTests {
    private struct Reply: Sendable {
        var chunks: [String] = []
        var status = 200
        var error: URLError.Code?
        var keepOpen = false
        var requests: [URLRequest] = []
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        static let reply = Mutex(Reply())

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let result = Self.reply.withLock { state in
                state.requests.append(request)
                return state
            }
            if let error = result.error {
                client?.urlProtocol(self, didFailWithError: URLError(error))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: result.status, httpVersion: nil,
                                           headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in result.chunks {
                client?.urlProtocol(self, didLoad: Data(chunk.utf8))
            }
            if !result.keepOpen { client?.urlProtocolDidFinishLoading(self) }
        }
        override func stopLoading() {}
    }

    private let prompt = AIRequest(system: "系统", user: "【文档】\n原文内容")
    private let sample = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\n"
    private let openai = AIProvider(name: "测试", kind: .openai, baseURL: "https://test.invalid/v1", apiKey: "test-secret", model: "model")
    private let anthropic = AIProvider(name: "测试", kind: .anthropic, baseURL: "https://test.invalid", apiKey: "test-secret",
                                       model: "claude", maxTokens: 500, temperature: 0.8)

    private func client(_ reply: Reply, environment: EnvironmentValue = .shared) -> AIClient {
        Stub.reply.withLock { $0 = reply }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return AIClient(session: URLSession(configuration: config), environment: environment)
    }

    private func collect(_ client: AIClient, _ provider: AIProvider) async throws -> [AIEvent] {
        var events: [AIEvent] = []
        for try await event in client.stream(prompt, provider: provider) { events.append(event) }
        return events
    }

    private func failure(_ client: AIClient, _ provider: AIProvider) async -> String {
        do {
            _ = try await collect(client, provider)
            Issue.record("预期请求失败")
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    @Test func 规范化请求地址并限制非加密地址() {
        let host = "https://test.invalid"
        let open = host + "/v1/chat/completions"
        for path in ["  \(host)/v1/ \n", open, open + "//"] {
            #expect(AIClient.endpoint(path, protocol: .openai)?.absoluteString == open)
        }
        for path in [host, host + "/v1/", host + "/v1/messages"] {
            #expect(AIClient.endpoint(path, protocol: .anthropic)?.absoluteString == host + "/v1/messages")
        }
        for path in ["http://localhost:11434", "http://127.0.0.1", "http://[::1]:1234"] {
            #expect(AIClient.endpoint(path, protocol: .openai)?.absoluteString == path + "/chat/completions")
        }
        for path in ["http://example.com", "http://localhost.example.com", "ftp://localhost", "file:///tmp/a",
                     "https://me:pass@test.invalid", "https://", "http://localhost@test.invalid"] {
            #expect(AIClient.endpoint(path, protocol: .openai) == nil)
        }
    }

    @Test func 两种协议的请求头和参数() throws {
        func make(_ provider: AIProvider) throws -> (URLRequest, [String: Any]) {
            let url = try #require(AIClient.endpoint(provider.baseURL, protocol: provider.kind))
            let request = try AIClient.request(prompt, provider: provider, url: url, key: provider.apiKey)
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(request.httpMethod == "POST")
            #expect(request.timeoutInterval == TimeInterval(provider.timeout))
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(json["stream"] as? Bool == true)
            #expect(json["max_tokens"] as? Int == provider.maxTokens)
            #expect(json["model"] as? String == provider.model)
            #expect(json["thinking"] == nil)
            return (request, json)
        }

        let (request, body) = try make(openai)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
        #expect(body["messages"] as? [[String: String]] == [
            ["role": "system", "content": prompt.system], ["role": "user", "content": prompt.user]
        ])
        #expect(body["temperature"] == nil)
        var local = openai
        local.apiKey = ""
        local.temperature = 0.3
        let (plain, temperature) = try make(local)
        #expect(plain.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(temperature["temperature"] as? Double == 0.3)

        let (claude, json) = try make(anthropic)
        #expect(claude.value(forHTTPHeaderField: "x-api-key") == "test-secret")
        #expect(claude.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(claude.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(json["temperature"] == nil)
        #expect(json["system"] as? String == prompt.system)
        #expect(json["messages"] as? [[String: String]] == [["role": "user", "content": prompt.user]])
    }

    @Test func 跨包读取并忽略注释坏行和思考内容() async throws {
        let reply = Reply(chunks: [
            ": comment\r\n\r\nevent: message\ndata: {bad}\n",
            "data: {\"choices\":[{\"delta\":{\"content\":null,\"reasoning_content\":\"不输出\"}}]}\n",
            "data:{\"choices\":[{\"delta\":{\"content\":\"你",
            "好\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n", sample
        ])
        let events = try await collect(client(reply), openai)
        #expect(events == [.thinking, .text("你好"), .truncated])
    }

    @Test func 解析消息事件与截断和拒绝() async throws {
        let text = """
        data: {"type":"ping"}
        data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"不输出"}}
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"片段"}}
        data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}
        data: {"type":"message_stop"}

        """
        let events = try await collect(client(Reply(chunks: [text])), anthropic)
        #expect(events == [.thinking, .text("片段"), .truncated])
        let rejected = text.replacingOccurrences(of: "max_tokens", with: "refusal")
        let message = await failure(client(Reply(chunks: [rejected])), anthropic)
        #expect(message == "模型拒绝处理这段内容")
    }

    @Test func 流内错误和空结果() async {
        let line = "data: {\"type\":\"error\",\"error\":{\"message\":\"失败 test-secret 原文内容\"}}\n\n"
        for provider in [openai, anthropic] {
            let message = await failure(client(Reply(chunks: [line])), provider)
            #expect(message == "服务返回错误（失败 *** ***）")
        }
        let empty = await failure(client(Reply(chunks: ["data: [DONE]\n"])), openai)
        #expect(empty == "模型没有返回内容")
    }

    @Test func 状态码和网络错误使用中文提示并脱敏() async {
        let error = #"{"error":{"message":"invalid test-secret"}}"#
        for (code, title) in [(401, "API Key 无效或没有权限"), (403, "API Key 无效或没有权限"),
                              (404, "地址或模型名不对"), (429, "请求太频繁或额度不足，请稍后再试"), (503, "服务返回错误 503")] {
            let message = await failure(client(Reply(chunks: [error], status: code)), openai)
            #expect(message == "\(title)（invalid ***）")
        }
        let raw = String(repeating: "a", count: 298) + "test-secret"
        let message = await failure(client(Reply(chunks: [raw], status: 400)), openai)
        #expect(message == "服务返回错误 400（" + String(repeating: "a", count: 298) + "**）")
        let offline = await failure(client(Reply(error: .notConnectedToInternet)), openai)
        #expect(offline.hasPrefix("连不上 test.invalid"))
        let timeout = await failure(client(Reply(error: .timedOut)), openai)
        #expect(timeout == "等待超时（180 秒），可以调大配置里的 timeout")
    }

    @Test func 环境变量取到后再发请求_取不到请求数为零() async throws {
        struct Empty: EnvironmentShell {
            func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String { "" }
        }
        var provider = openai
        provider.apiKey = "env:TEST_KEY"
        let env = EnvironmentValue(environment: ["TEST_KEY": "example-value"])
        let reply = Reply(chunks: [sample])
        _ = try await collect(client(reply, environment: env), provider)
        let header = Stub.reply.withLock { $0.requests.first?.value(forHTTPHeaderField: "Authorization") }
        #expect(header == "Bearer example-value")
        let bad = Reply(chunks: ["wrong example-value"], status: 403)
        let hidden = await failure(client(bad, environment: env), provider)
        #expect(hidden == "API Key 无效或没有权限（wrong ***）")
        let empty = EnvironmentValue(environment: [:], shell: Empty())
        let message = await failure(client(reply, environment: empty), provider)
        #expect(message.hasPrefix("没有找到环境变量 TEST_KEY"))
        let count = Stub.reply.withLock { $0.requests.count }
        #expect(count == 0)
    }

    @Test func 流一直不结束时也有总时限() async {
        var provider = openai
        provider.timeout = 1
        let message = await failure(client(Reply(chunks: [sample], keepOpen: true)), provider)
        #expect(message == "等待超时（1 秒），可以调大配置里的 timeout")
    }

    @Test func 等待流时取消任务立即结束() async throws {
        final class Capture: Sendable { let events = Mutex<[AIEvent]>([]) }
        let capture = Capture()
        let stream = client(Reply(chunks: [sample], keepOpen: true)).stream(prompt, provider: openai)
        let task = Task {
            for try await event in stream { capture.events.withLock { $0.append(event) } }
        }
        for _ in 0..<100 where capture.events.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        _ = await task.result
        let received = capture.events.withLock { $0 }
        #expect(received == [.text("你好")])
    }
}
