import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Only the XEM panel's own credential, explicitly entered text and its dedicated
/// history are accepted. The host and routes cannot be changed by a response.
struct XEMClient {
    private static let modelsURL = URL(string: "https://ai.xem8k5.top/v1/models")!
    private enum Endpoint: String {
        case chat = "chat/completions", messages, responses
        var url: URL { URL(string: "https://ai.xem8k5.top/v1/" + rawValue)! }

        static func select(_ types: [String]?) -> Endpoint? {
            guard let types, !types.isEmpty else { return .chat }
            let names = Set(types.map { $0.lowercased() })
            if names.contains("image-generation") { return nil }
            if !names.isDisjoint(with: ["openai", "chat/completions", "chat-completions"]) { return .chat }
            if !names.isDisjoint(with: ["anthropic", "messages"]) { return .messages }
            if !names.isDisjoint(with: ["openai-response", "openai-responses", "responses"]) { return .responses }
            return nil
        }
    }
    // Keep only routes from this panel's list. No key, chat text or credentials.
    private actor Directory {
        var routes: [String: Endpoint]?
        func replace(_ list: [String: Endpoint]) { routes = list }
        var loaded: Bool { routes != nil }
        func lookup(_ name: String) -> Endpoint? { routes?[name] }
    }
    private let directory = Directory()
    private let protocolClass: URLProtocol.Type?
    init(protocolClass: URLProtocol.Type? = nil) { self.protocolClass = protocolClass }

    private static let externalPrefixes = [
        "sk-proj-", "sk-svcacct-", "sk-admin-", "sk-ant-", "github_pat_",
        "ghp_", "gho_", "ghs_", "ghr_", "ghu_", "xai-", "aiza"
    ]

    static func validKey(_ key: String) -> Bool {
        guard (16...256).contains(key.utf8.count),
              !externalPrefixes.contains(where: key.lowercased().hasPrefix)
        else { return false }
        return key.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil
    }

    // Preserve the API's exact spelling and vendor namespace. This is a model
    // identifier in JSON, never a URL component, tool name or routing override.
    static func isChatModel(_ model: String) -> Bool {
        guard (1...256).contains(model.utf8.count),
              model.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.:/@+-]*\z"#, options: .regularExpression) != nil,
              !model.contains(".."), !model.contains("//"), !model.hasSuffix("/") else { return false }
        let lower = model.lowercased()
        guard !lower.hasPrefix("sk-"), !lower.contains("auto-review"), !lower.contains("dall-e") else { return false }
        let excluded: Set<String> = [
            "image", "images", "img", "imagen", "banana", "dalle", "flux", "video", "sora", "veo",
            "tts", "speech", "audio", "voice", "transcribe", "transcription", "whisper", "realtime", "music",
            "embed", "embedding", "embeddings", "rerank", "reranker", "ocr", "moderation", "classifier",
            "fetch", "search", "tools", "tool", "codex"
        ]
        return !lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { excluded.contains(String($0)) }
    }

    private struct Catalog: Decodable {
        struct Item: Decodable { let id: String; let supported_endpoint_types: [String]? }
        let data: [Item]
    }
    private struct Challenge: Decodable {
        struct Detail: Decodable { let type: String; let message: String }
        let error: Detail
    }
    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let role: String?; let content: String }
            let message: Message
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    private struct Content: Decodable { let type: String; let text: String? }
    private struct MessagesReply: Decodable {
        let role: String
        let content: [Content]
        let stop_reason: String?
    }
    private struct ResponsesReply: Decodable {
        struct Output: Decodable { let type: String; let role: String?; let content: [Content]? }
        let output: [Output]
        let status: String
    }

    func probe() async throws -> String {
        let started = DispatchTime.now().uptimeNanoseconds
        let (status, bytes) = try await fetch(url: Self.modelsURL, key: nil, timeout: 8)
        let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        if status == 401, let detail = try? JSONDecoder().decode(Challenge.self, from: bytes).error,
           detail.type == "new_api_error", !detail.message.isEmpty {
            return "XEM 已响应，约 \(elapsed) 毫秒。需要专用令牌，尚未验证账号。"
        }
        if status == 200, (try? JSONDecoder().decode(Catalog.self, from: bytes)) != nil {
            return "XEM 已返回模型列表，约 \(elapsed) 毫秒。尚未验证账号。"
        }
        throw XEMIssue("未能确认 XEM 模型接口，请检查网络或稍后再试。")
    }

    func models(key: String) async throws -> [String] {
        let (_, data) = try await fetch(url: Self.modelsURL, key: key, timeout: 12)
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else {
            throw XEMIssue("无法读取 XEM 的模型列表。")
        }
        var routes = [String: Endpoint]()
        for item in catalog.data where Self.isChatModel(item.id) && !item.id.contains(key) {
            if let route = Endpoint.select(item.supported_endpoint_types), routes[item.id] != .chat {
                routes[item.id] = route
            }
        }
        await directory.replace(routes)
        return routes.keys.sorted()
    }

    func ask(key: String, model: String, question: String, history: [ChatTurn], spoken: Bool = false) async throws -> String {
        guard Self.isChatModel(model) else { throw XEMIssue("请选择 XEM 列出的文字对话模型。") }
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= 600 else {
            throw XEMIssue("请填写 1 到 600 字的文字问题。")
        }
        var messages = [[String: String]]()
        for turn in history.suffix(6) {
            let q = String(turn.question.unicodeScalars.prefix(600))
            let a = String(turn.answer.unicodeScalars.prefix(1200))
            guard !q.isEmpty, !a.isEmpty else { continue }
            messages.append(["role": "user", "content": q])
            messages.append(["role": "assistant", "content": a])
        }
        messages.append(["role": "user", "content": text])
        guard Self.validKey(key) else { throw XEMIssue.invalidKey }
        guard !model.contains(key), !messages.contains(where: { $0["content"]?.contains(key) == true }) else {
            throw XEMIssue("内容中含有专用令牌，请移除令牌或清空 XEM 对话。")
        }
        // A cold start has no retained protocol metadata. Look it up before
        // transmitting any conversation. Never try a second paid endpoint.
        if !(await directory.loaded) { _ = try await models(key: key) }
        guard let endpoint = await directory.lookup(model) else {
            throw XEMIssue("此模型不在当前 XEM 账号的文字列表中，请重新检查模型。")
        }
        var body: [String: Any] = ["model": model, "stream": false]
        let guidance = "请用适合朗读的自然短句回答，先说结论，通常控制在 160 字内。不要使用表格、Markdown 标记或朗读长链接。"
        if spoken {
            switch endpoint {
            case .chat: messages.insert(["role": "system", "content": guidance], at: 0)
            case .messages: body["system"] = guidance
            case .responses: body["instructions"] = guidance
            }
        }
        switch endpoint {
        case .chat:
            body["messages"] = messages
            let base = model.lowercased().split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
            let modern = base.range(of: #"^(?:chat)?gpt-[5-9]|^o[1-9]"#, options: .regularExpression) != nil
            body[modern ? "max_completion_tokens" : "max_tokens"] = 1200
        case .messages:
            body["messages"] = messages
            body["max_tokens"] = 1200
        case .responses:
            body["input"] = messages
            body["max_output_tokens"] = 1200
            body["store"] = false
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            throw XEMIssue("暂时无法准备文字请求。")
        }
        try Task.checkCancellation()
        let (_, bytes) = try await fetch(url: endpoint.url, key: key, body: payload, timeout: 35)
        let content: String, incomplete: Bool
        let invalid = XEMIssue("XEM 未返回可用的文字回答，请检查模型是否支持文字对话。")
        let decoder = JSONDecoder()
        switch endpoint {
        case .chat:
            guard let first = try? decoder.decode(Completion.self, from: bytes).choices.first,
                  first.message.role == nil || first.message.role == "assistant",
                  ["stop", "length"].contains(first.finish_reason ?? "stop") else { throw invalid }
            content = first.message.content
            incomplete = first.finish_reason == "length"
        case .messages:
            guard let reply = try? decoder.decode(MessagesReply.self, from: bytes), reply.role == "assistant",
                  ["end_turn", "stop_sequence", "max_tokens"].contains(reply.stop_reason ?? "end_turn") else { throw invalid }
            content = reply.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            incomplete = reply.stop_reason == "max_tokens"
        case .responses:
            guard let reply = try? decoder.decode(ResponsesReply.self, from: bytes),
                  ["completed", "incomplete"].contains(reply.status) else { throw invalid }
            content = reply.output.filter { $0.type == "message" && $0.role == "assistant" }
                .flatMap { $0.content ?? [] }.filter { $0.type == "output_text" }.compactMap(\.text).joined(separator: "\n")
            incomplete = reply.status == "incomplete"
        }
        let answer = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, !answer.contains(key) else { throw XEMIssue("XEM 未返回可安全显示的文字。") }
        let clipped = incomplete || answer.unicodeScalars.count > 1800
        return clipped ? String(answer.unicodeScalars.prefix(1799)) + "…" : answer
    }

    private func fetch(url: URL, key: String?, body: Data? = nil, timeout: TimeInterval) async throws -> (Int, Data) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if let key {
            guard Self.validKey(key) else { throw XEMIssue.invalidKey }
            if url == Endpoint.messages.url {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            }
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = timeout
        if let protocolClass { config.protocolClasses = [protocolClass] }
        let transfer = XEMTransfer(url: url, probe: key == nil, cap: body == nil ? 1_048_576 : 131_072)
        return try await transfer.run(request, config: config)
    }
}

private struct XEMIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static let invalidKey = XEMIssue("请检查 XEM 专用令牌的格式。")
}

/// One session and a serial delegate queue per operation. Bound even chunked or
/// compressed responses as bytes arrive, before decoding or retaining the body.
private final class XEMTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL, probe: Bool, cap: Int
    private var status = 0
    private var bytes = Data()
    private var issue: XEMIssue?
    private var continuation: CheckedContinuation<(Int, Data), Error>?
    private let lock = NSLock()
    private var cancelled = false
    private var active: URLSessionDataTask?

    init(url: URL, probe: Bool, cap: Int) {
        self.url = url
        self.probe = probe
        self.cap = cap
    }

    func run(_ request: URLRequest, config: URLSessionConfiguration) async throws -> (Int, Data) {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { reply in
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                let task = session.dataTask(with: request)
                lock.lock()
                continuation = reply
                active = task
                let stop = cancelled
                lock.unlock()
                if stop { task.cancel() } else { task.resume() }
            }
        }, onCancel: {
            self.lock.lock()
            self.cancelled = true
            let current = self.active
            self.lock.unlock()
            current?.cancel()
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        issue = XEMIssue("XEM 请求了跳转，已停止连接。")
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        defer { completionHandler(issue == nil ? .allow : .cancel) }
        guard let http = response as? HTTPURLResponse, http.url == url else {
            issue = XEMIssue("无法核对 XEM 响应来源。")
            return
        }
        #if canImport(FoundationNetworking)
        // swift-corelibs may surface a proxy's empty CONNECT acknowledgement
        // before the origin response. It is never evidence of API success.
        if status == 0 && http.statusCode == 200 && http.mimeType == nil &&
            http.value(forHTTPHeaderField: "Content-Length") == nil { return }
        #endif
        status = http.statusCode
        if status != 200 && !(probe && status == 401) {
            switch status {
            case 300...399: issue = XEMIssue("XEM 请求了跳转，已停止连接。")
            case 403 where probe: issue = XEMIssue("当前网络或站点拒绝访问（403）。本次没有发送密钥，请换网络后重新检查。")
            case 401, 403: issue = XEMIssue("XEM 拒绝访问，请检查专用令牌和模型权限。")
            case 402: issue = XEMIssue("请在 XEM 检查账户余额和额度。")
            case 429: issue = XEMIssue("XEM 请求受限，请检查额度或稍后再试。")
            case 400, 404, 422: issue = XEMIssue("XEM 不接受此请求，请检查模型和接口兼容性。")
            default: issue = XEMIssue("XEM 服务暂时不可用。")
            }
        } else if http.mimeType != "application/json" {
            issue = XEMIssue("XEM 响应格式不正确。")
        } else if http.expectedContentLength > Int64(cap) {
            issue = XEMIssue("XEM 响应过大，已停止接收。")
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard issue == nil else { return }
        guard status != 0 else {
            issue = XEMIssue("未收到带有有效格式的 XEM 响应。")
            dataTask.cancel()
            return
        }
        guard data.count <= cap - bytes.count else {
            issue = XEMIssue("XEM 响应过大，已停止接收。")
            dataTask.cancel()
            return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        lock.lock()
        let reply = continuation
        continuation = nil
        active = nil
        let stop = cancelled
        lock.unlock()
        if stop { reply?.resume(throwing: CancellationError()) }
        else if let issue { reply?.resume(throwing: issue) }
        else if let error {
            let timeout = (error as? URLError)?.code == .timedOut
            reply?.resume(throwing: XEMIssue(timeout ? "连接 XEM 超时，未自动重试。" : "无法连接 XEM，请检查网络。"))
        } else if status == 0 { reply?.resume(throwing: XEMIssue("没有收到 XEM 响应。")) }
        else { reply?.resume(returning: (status, bytes)) }
    }
}
