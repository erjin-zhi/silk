import Foundation

struct AIRequest: Equatable, Sendable {
    var system: String
    var user: String
    /// 文档里发出去的各段原文。服务报错回显请求内容时，这些都要换成 ***。
    var sensitive: [String] = []
}

enum AIEvent: Equatable, Sendable {
    case text(String)
    case thinking
    case truncated
}

struct AIClient: Sendable {
    private let session: URLSession
    private let environment: EnvironmentValue

    init(session: URLSession = .shared, environment: EnvironmentValue = .shared) {
        self.session = session
        self.environment = environment
    }

    static func endpoint(_ raw: String, protocol kind: AIProvider.ProtocolKind) -> URL? {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: base, encodingInvalidCharacters: false),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = parts.host?.lowercased(), !host.isEmpty,
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              (1...65535).contains(parts.port ?? 443) else { return nil }
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        switch kind {
        case .openai:
            if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        case .anthropic:
            if !path.hasSuffix("/v1/messages") { path += path.hasSuffix("/v1") ? "/messages" : "/v1/messages" }
        }
        parts.percentEncodedPath = path
        return parts.url
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// 表单只展示用户指定的主机。不能把文档或凭证随 307/308 重定向交给别的服务。
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private typealias Stream = AsyncThrowingStream<AIEvent, any Error>

    func stream(_ request: AIRequest, provider: AIProvider) -> AsyncThrowingStream<AIEvent, any Error> {
        Stream { continuation in
            let task = Task {
                do {
                    try await send(request, provider: provider, to: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func send(_ prompt: AIRequest, provider: AIProvider, to stream: Stream.Continuation) async throws {
        guard let url = Self.endpoint(provider.baseURL, protocol: provider.kind) else {
            throw Failure("base-url 必须以 https:// 开头（本机地址除外）")
        }
        var key = provider.apiKey
        if key.hasPrefix("env:") {
            key = try await environment.value(String(key.dropFirst(4)))
        }
        try Task.checkCancellation()
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure("API Key 格式不正确") }

        let request = try Self.request(prompt, provider: provider, url: url, key: key)
        let privacy = Privacy(key: key, prompt: prompt)
        do {
            // URLRequest 的 timeout 只约束相邻数据之间的等待，另设总时限防止持续心跳无限续期。
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
                    let transfer = bytes.task
                    defer { transfer.cancel() }
                    try await withTaskCancellationHandler {
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if !(200...299).contains(status) {
                            var data = Data()
                            for try await byte in bytes {
                                guard data.count < 1 << 20 else { throw Failure(Self.statusMessage(status)) }
                                data.append(byte)
                            }
                            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                            let message = Self.message(json) ?? String(decoding: data, as: UTF8.self)
                            throw privacy.failure(Self.statusMessage(status), detail: message)
                        }
                        try await Self.receive(bytes, kind: provider.kind, privacy: privacy, to: stream)
                    } onCancel: {
                        transfer.cancel()
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(provider.timeout))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        } catch let error as Failure {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut {
                throw Failure("等待超时（\(provider.timeout) 秒），可以调大配置里的 timeout")
            }
            throw privacy.failure("连不上 \(url.host() ?? "")", detail: error.localizedDescription)
        }
    }

    static func request(_ prompt: AIRequest, provider: AIProvider, url: URL, key: String) throws -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: TimeInterval(provider.timeout))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let user = ["role": "user", "content": prompt.user]
        var body: [String: Any] = ["model": provider.model, "max_tokens": provider.maxTokens, "stream": true]
        switch provider.kind {
        case .openai:
            if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            body["messages"] = [["role": "system", "content": prompt.system], user]
            if let temperature = provider.temperature { body["temperature"] = temperature }
        case .anthropic:
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body["messages"] = [user]
            body["system"] = prompt.system
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func receive(
        _ bytes: URLSession.AsyncBytes, kind: AIProvider.ProtocolKind, privacy: Privacy, to stream: Stream.Continuation
    ) async throws {
        var hasText = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            var data = line.dropFirst(5)
            if data.first == " " { data = data.dropFirst() }
            if data == "[DONE]" { break }
            guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { continue }
            if json["error"] is [String: Any] || json["type"] as? String == "error" {
                throw privacy.failure("服务返回错误", detail: message(json) ?? "")
            }

            var text: String?
            var truncated = false
            switch kind {
            case .openai:
                guard let choice = (json["choices"] as? [[String: Any]])?.first else { continue }
                let delta = choice["delta"] as? [String: Any]
                if delta?["reasoning_content"] is String { stream.yield(.thinking) }
                text = delta?["content"] as? String
                truncated = choice["finish_reason"] as? String == "length"
            case .anthropic:
                let delta = json["delta"] as? [String: Any]
                switch json["type"] as? String {
                case "content_block_delta":
                    if delta?["type"] as? String == "text_delta" {
                        text = delta?["text"] as? String
                    } else {
                        stream.yield(.thinking)
                    }
                case "message_delta":
                    let reason = delta?["stop_reason"] as? String
                    if reason == "refusal" { throw Failure("模型拒绝处理这段内容") }
                    truncated = reason == "max_tokens"
                case "message_stop": return try requireText(hasText)
                default: continue
                }
            }
            if let text, !text.isEmpty {
                if text.contains(where: { !$0.isWhitespace }) { hasText = true }
                stream.yield(.text(text))
            }
            if truncated { stream.yield(.truncated) }
        }
        try requireText(hasText)
    }

    private static func requireText(_ hasText: Bool) throws {
        if !hasText { throw Failure("模型没有返回内容") }
    }

    private static func message(_ json: [String: Any]?) -> String? {
        (json?["error"] as? [String: Any])?["message"] as? String
    }

    private static func statusMessage(_ status: Int) -> String {
        switch status {
        case 401, 403: "API Key 无效或没有权限"
        case 404: "地址或模型名不对"
        case 429: "请求太频繁或额度不足，请稍后再试"
        default: "服务返回错误 \(status)"
        }
    }

    private struct Privacy: Sendable {
        let key: String
        let prompt: AIRequest

        func failure(_ title: String, detail: String) -> Failure {
            var safe = detail
            // 先脱敏再截断，避免截断点落在密钥中间时暴露前半段。
            let body = prompt.user.components(separatedBy: "【文档】\n").last ?? ""
            // 长的先换，免得短的先把长的拆散后再也对不上。
            let values = ([key, prompt.user, body] + prompt.sensitive).sorted { $0.count > $1.count }
            for value in values where !value.isEmpty {
                safe = safe.replacingOccurrences(of: value, with: "***")
            }
            safe = safe.trimmingCharacters(in: .whitespacesAndNewlines)
            return Failure(safe.isEmpty ? title : "\(title)（\(safe.prefix(300))）")
        }
    }
}
