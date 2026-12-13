import Foundation

struct AIRequest: Equatable, Sendable { var system: String; var user: String; var sensitive: [String] = [] }
enum AIEvent: Equatable, Sendable { case text(String), thinking, truncated }

struct AIClient: Sendable {
    private let session: URLSession, environment: EnvironmentValue
    init(session: URLSession = .shared, environment: EnvironmentValue = .shared) { self.session = session; self.environment = environment }

    static func endpoint(_ raw: String, protocol kind: AIProvider.ProtocolKind) -> URL? {
        guard var p = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false),
              p.user == nil, p.password == nil, p.fragment == nil, let host = p.host?.lowercased(), !host.isEmpty, let scheme = p.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              (1...65535).contains(p.port ?? 443) else { return nil }
        var path = p.percentEncodedPath; while path.last == "/" { path.removeLast() }
        if kind == .openai { if !path.hasSuffix("/chat/completions") { path += "/chat/completions" } }
        else if !path.hasSuffix("/v1/messages") { path += path.hasSuffix("/v1") ? "/messages" : "/v1/messages" }
        p.percentEncodedPath = path; return p.url
    }

    private struct Failure: LocalizedError { let errorDescription: String?; init(_ m: String) { errorDescription = m } }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest req: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private typealias Stream = AsyncThrowingStream<AIEvent, any Error>

    func stream(_ request: AIRequest, provider: AIProvider) -> AsyncThrowingStream<AIEvent, any Error> {
        Stream { cont in
            let task = Task { do { try await send(request, provider: provider, to: cont); cont.finish() } catch { cont.finish(throwing: error) } }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func send(_ prompt: AIRequest, provider: AIProvider, to stream: Stream.Continuation) async throws {
        guard let url = Self.endpoint(provider.baseURL, protocol: provider.kind) else { throw Failure("base-url 必须以 https:// 开头（本机地址除外）") }
        var key = provider.apiKey; if key.hasPrefix("env:") { key = try await environment.value(String(key.dropFirst(4))) }
        try Task.checkCancellation(); guard key.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure("API Key 格式不正确") }
        let req = try Self.request(prompt, provider: provider, url: url, key: key), privacy = Privacy(key: key, prompt: prompt)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let (bytes, response) = try await session.bytes(for: req, delegate: NoRedirect())
                    let transfer = bytes.task; defer { transfer.cancel() }
                    try await withTaskCancellationHandler {
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if !(200...299).contains(status) {
                            var data = Data()
                            for try await byte in bytes { guard data.count < 1 << 20 else { throw Failure(Self.statusMessage(status)) }; data.append(byte) }
                            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                            throw privacy.failure(Self.statusMessage(status), detail: Self.message(json) ?? String(decoding: data, as: UTF8.self))
                        }
                        try await Self.receive(bytes, kind: provider.kind, privacy: privacy, to: stream)
                    } onCancel: { transfer.cancel() }
                }
                group.addTask { try await Task.sleep(for: .seconds(provider.timeout)); throw URLError(.timedOut) }
                defer { group.cancelAll() }; try await group.next()
            }
        } catch let error as Failure { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw Failure("等待超时（\(provider.timeout) 秒），可以调大配置里的 timeout") }
            throw privacy.failure("连不上 \(url.host() ?? "")", detail: error.localizedDescription)
        }
    }

    static func request(_ prompt: AIRequest, provider: AIProvider, url: URL, key: String) throws -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: TimeInterval(provider.timeout))
        req.httpMethod = "POST"; req.httpShouldHandleCookies = false; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let user = ["role": "user", "content": prompt.user]
        var body: [String: Any] = ["model": provider.model, "max_tokens": provider.maxTokens, "stream": true]
        if provider.kind == .openai {
            if !key.isEmpty { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            body["messages"] = [["role": "system", "content": prompt.system], user]; if let t = provider.temperature { body["temperature"] = t }
        } else {
            if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-api-key") }
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version"); body["messages"] = [user]; body["system"] = prompt.system
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body); return req
    }

    private static func receive(_ bytes: URLSession.AsyncBytes, kind: AIProvider.ProtocolKind, privacy: Privacy, to stream: Stream.Continuation) async throws {
        var hasText = false
        for try await line in bytes.lines {
            try Task.checkCancellation(); guard line.hasPrefix("data:") else { continue }
            var data = line.dropFirst(5); if data.first == " " { data = data.dropFirst() }; if data == "[DONE]" { break }
            guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { continue }
            if json["error"] is [String: Any] || json["type"] as? String == "error" { throw privacy.failure("服务返回错误", detail: message(json) ?? "") }
            var text: String?, truncated = false
            if kind == .openai {
                guard let c = (json["choices"] as? [[String: Any]])?.first else { continue }
                let d = c["delta"] as? [String: Any]
                if d?["reasoning_content"] is String { stream.yield(.thinking) }
                text = d?["content"] as? String; truncated = c["finish_reason"] as? String == "length"
            } else {
                let d = json["delta"] as? [String: Any]
                switch json["type"] as? String {
                case "content_block_delta": if d?["type"] as? String == "text_delta" { text = d?["text"] as? String } else { stream.yield(.thinking) }
                case "message_delta": let r = d?["stop_reason"] as? String; if r == "refusal" { throw Failure("模型拒绝处理这段内容") }; truncated = r == "max_tokens"
                case "message_stop": if !hasText { throw Failure("模型没有返回内容") }; return
                default: continue
                }
            }
            if let text, !text.isEmpty { if text.contains(where: { !$0.isWhitespace }) { hasText = true }; stream.yield(.text(text)) }
            if truncated { stream.yield(.truncated) }
        }
        if !hasText { throw Failure("模型没有返回内容") }
    }

    private static func message(_ json: [String: Any]?) -> String? { (json?["error"] as? [String: Any])?["message"] as? String }
    private static func statusMessage(_ s: Int) -> String {
        switch s { case 401, 403: "API Key 无效或没有权限"; case 404: "地址或模型名不对"; case 429: "请求太频繁或额度不足，请稍后再试"; default: "服务返回错误 \(s)" }
    }

    private struct Privacy: Sendable {
        let key: String, prompt: AIRequest
        func failure(_ title: String, detail: String) -> Failure {
            var safe = detail; let body = prompt.user.components(separatedBy: "【文档】\n").last ?? ""
            for v in ([key, prompt.user, body] + prompt.sensitive).sorted(by: { $0.count > $1.count }) where !v.isEmpty { safe = safe.replacingOccurrences(of: v, with: "***") }
            safe = safe.trimmingCharacters(in: .whitespacesAndNewlines)
            return Failure(safe.isEmpty ? title : "\(title)（\(safe.prefix(300))）")
        }
    }
}
