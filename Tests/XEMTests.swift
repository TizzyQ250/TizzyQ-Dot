import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Compile with Shared/Dialogue.swift and Phone/XEMClient.swift. All requests,
// including unexpected ones, are handled in memory. No account or network.
private let key = "offline_fixture_not_a_credential"
private let marker = "private-error-marker"
private let model = "gpt-6.1-sol"
private typealias Object = [String: Any]

private final class XEMFixture: URLProtocol, @unchecked Sendable {
    struct Reply {
        let status: Int
        let bytes: Data
        let mime: String
        let origin: URL?
        let path: String
        let signed: Bool
        let inspect: (Object) -> Void
    }
    static let lock = NSLock()
    static var pending: Reply?

    static func plan(_ status: Int, _ body: Any, mime: String = "application/json; charset=utf-8",
                     origin: URL? = nil, signed: Bool = true, post: Bool = false, path: String? = nil,
                     inspect: @escaping (Object) -> Void = { _ in }) {
        let bytes = (body as? Data) ?? (try! JSONSerialization.data(withJSONObject: body))
        lock.lock()
        defer { lock.unlock() }
        precondition(pending == nil, "Previous fixture was not consumed")
        pending = Reply(status: status, bytes: bytes, mime: mime, origin: origin,
                        path: path ?? (post ? "chat/completions" : "models"), signed: signed, inspect: inspect)
    }
    static func take() -> Reply {
        lock.lock()
        defer { lock.unlock() }
        guard let reply = pending else { preconditionFailure("Unexpected request or retry") }
        pending = nil
        return reply
    }
    static func done() {
        lock.lock()
        defer { lock.unlock() }
        precondition(pending == nil)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let reply = Self.take()
        precondition(request.url?.absoluteString == "https://ai.xem8k5.top/v1/" + reply.path)
        let messages = reply.path == "messages"
        precondition(request.value(forHTTPHeaderField: "Authorization") == (reply.signed && !messages ? "Bearer " + key : nil))
        precondition(request.value(forHTTPHeaderField: "x-api-key") == (messages ? key : nil))
        precondition(request.value(forHTTPHeaderField: "anthropic-version") == (messages ? "2023-06-01" : nil))
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Accept") == "application/json")
        if reply.path == "models" {
            precondition(request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil)
        } else {
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            var bytes = request.httpBody ?? Data()
            if let stream = request.httpBodyStream, bytes.isEmpty {
                stream.open()
                defer { stream.close() }
                var chunk = [UInt8](repeating: 0, count: 1024)
                while true {
                    let count = stream.read(&chunk, maxLength: chunk.count)
                    precondition(count >= 0)
                    if count == 0 { break }
                    bytes.append(contentsOf: chunk.prefix(count))
                }
            }
            precondition(bytes.range(of: Data(key.utf8)) == nil && bytes.range(of: Data(marker.utf8)) == nil)
            reply.inspect(try! JSONSerialization.jsonObject(with: bytes) as! Object)
        }
        if reply.status == 0 {
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                                userInfo: [NSLocalizedDescriptionKey: marker + key])
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: reply.origin ?? request.url!, statusCode: reply.status,
                                       httpVersion: nil, headerFields: ["Content-Type": reply.mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum XEMTests {
    static func reject<T>(_ hint: String = "", _ action: () async throws -> T) async {
        do {
            _ = try await action()
            preconditionFailure("Invalid response or input succeeded")
        } catch {
            let message = error.localizedDescription
            precondition(error is LocalizedError && (hint.isEmpty || message.contains(hint)))
            precondition(!message.contains(key) && !message.contains(marker))
        }
    }
    static func main() async throws {
        let api = XEMClient(protocolClass: XEMFixture.self)
        precondition(XEMClient.validKey(key) && !XEMClient.validKey(key + "\n"))
        for prefix in ["sk-proj-", "sk-ant-", "github_pat_", "ghp_", "gho_", "ghs_", "ghr_", "ghu_", "xai-", "AIza"] {
            let foreign = prefix + key
            precondition(!XEMClient.validKey(foreign))
            await reject { try await api.models(key: foreign) }
        }
        for name in [model, "gpt-6-astra", "gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra",
                     "gpt-6-sol", "gpt-6.2-astra", "gpt-5.6-terra", "gpt-5.6-sol", "gpt-4o-mini",
                     "gpt-4.1-2025-04-14", "gpt-3.5-turbo", "gpt-5-chat-latest", "claude-haiku-5.5", "claude-opus-5-thinking",
                     "global:deepseek-v4.1-flash-sg", "moonshotai/kimi-k3.1-pro", "kimi-k3", "MiniMax-M2",
                     "glm-5.3", "z-ai/glm-5.3-flash", "stepfun-ai/step-5-preview", "gemini-4-neon"] {
            precondition(XEMClient.isChatModel(name))
        }
        let blocked = ["gpt-image-2", "gpt-4o-mini-tts", "gpt-4o-audio-preview", "gpt-4o-realtime-preview",
                       "gpt-5-search-api", "gpt-5-codex", "gpt-5-tools", "gpt-4.1-embed", "gpt-6-voice",
                       "deepseek-ocr", "deepseek-fetch", "deepseek-search", "gemini-nano-banana-3",
                       "gpt-image-2.5", "gemini-3.1-flash-image-c", "https://invalid.test", "bad name", "gpt-5\n", "gpt-5/../x", "gpt-5-transcribe", "gpt-6-image"]
        precondition(!blocked.contains(where: XEMClient.isChatModel))
        let challenge = ["error": ["type": "new_api_error", "message": marker, "code": ""]]
        let list = ["data": (blocked + [model, "gpt-4o", model]).map { ["id": $0] }]
        XEMFixture.plan(401, challenge, signed: false)
        let authProbe = try await api.probe()
        precondition(authProbe.contains("毫秒") && authProbe.contains("尚未验证") && !authProbe.contains(marker))
        XEMFixture.plan(403, Data("Forbidden".utf8), mime: "text/plain", signed: false)
        await reject("403") { try await api.probe() }
        XEMFixture.plan(200, list, signed: false)
        let openProbe = try await api.probe()
        precondition(openProbe.contains("毫秒"))
        XEMFixture.plan(401, ["error": ["type": "wrong", "message": marker]], signed: false)
        await reject { try await api.probe() }
        XEMFixture.plan(200, list)
        let ids = try await api.models(key: key)
        precondition(ids == ["gpt-4o", model])
        await reject { try await api.models(key: "bad\nkey") }
        for code in [0, 302, 401, 403, 429, 500] {
            XEMFixture.plan(code, challenge)
            await reject { try await api.models(key: key) }
        }
        XEMFixture.plan(200, list, mime: "text/html")
        await reject("格式") { try await api.models(key: key) }
        XEMFixture.plan(200, list, origin: URL(string: "https://invalid.test/"))
        await reject("来源") { try await api.models(key: key) }
        XEMFixture.plan(200, Data(repeating: 32, count: 1_048_577))
        await reject("过大") { try await api.models(key: key) }
        await reject { try await api.ask(key: key, model: blocked.first!, question: "问", history: []) }
        await reject { try await api.ask(key: key, model: model, question: key, history: []) }
        await reject { try await api.ask(key: key, model: model, question: String(repeating: "字", count: 601), history: []) }
        let source = ChatSource(title: marker, url: "https://invalid.test/")!
        let turns = (0..<8).map { i in
            ChatTurn(question: i < 2 ? marker : "问题\(i)", answer: String(repeating: "答", count: 1500), sources: [source])
        }
        func result(_ text: String) -> Object {
            ["choices": [["message": ["role": "assistant", "content": text], "finish_reason": "stop"]]]
        }
        XEMFixture.plan(200, result("  好。 "), post: true) { obj in
            precondition(Set(obj.keys) == ["model", "messages", "stream", "max_completion_tokens"])
            precondition(obj["model"] as? String == model && obj["stream"] as? Bool == false)
            let messages = obj["messages"] as! [[String: String]]
            precondition(messages.count == 13 && messages.first == ["role": "user", "content": "问题2"])
            precondition(messages[1]["role"] == "assistant" && messages[1]["content"]?.count == 1200)
            precondition(messages.last == ["role": "user", "content": "继续"])
        }
        let reply = try await api.ask(key: key, model: model, question: " 继续 ", history: turns)
        precondition(reply == "好。")
        for invalid in [result(key), result("  "), ["choices": []], ["error": ["message": marker]]] {
            XEMFixture.plan(200, invalid, post: true)
            await reject { try await api.ask(key: key, model: model, question: "问", history: []) }
        }
        XEMFixture.plan(200, Data(repeating: 32, count: 131_073), post: true)
        await reject("过大") { try await api.ask(key: key, model: model, question: "问", history: []) }
        XEMFixture.plan(200, result(String(repeating: "字", count: 1900)), post: true) { obj in
            precondition(obj["max_tokens"] as? Int == 1200)
        }
        let clipped = try await api.ask(key: key, model: "gpt-4o", question: "问", history: [])
        precondition(clipped.count == 1800 && clipped.last == "…")
        let cold = XEMClient(protocolClass: XEMFixture.self)
        XEMFixture.plan(200, ["data": []])
        await reject("列表") { try await cold.ask(key: key, model: "kimi-k3", question: "问", history: []) }
        let mixed: [Object] = [
            ["id": "claude-sonnet-5", "supported_endpoint_types": ["anthropic", "openai"]],
            ["id": "claude-fable-5", "supported_endpoint_types": ["anthropic"]],
            ["id": "gpt-6.2-sol", "supported_endpoint_types": ["openai-response"]],
            ["id": "deepseek-v4-pro", "supported_endpoint_types": ["openai"]],
            ["id": "moonshotai/kimi-k3.1-pro"],
            ["id": "special-model", "supported_endpoint_types": ["image-generation", "openai"]],
            ["id": "special-tool", "supported_endpoint_types": ["deepseek-tools-search"]]
        ]
        XEMFixture.plan(200, ["data": mixed])
        let available = try await api.models(key: key)
        precondition(available == ["claude-fable-5", "claude-sonnet-5", "deepseek-v4-pro", "gpt-6.2-sol", "moonshotai/kimi-k3.1-pro"])
        for name in ["claude-sonnet-5", "deepseek-v4-pro", "moonshotai/kimi-k3.1-pro"] {
            XEMFixture.plan(200, result("完成"), post: true) { obj in
                precondition(obj["model"] as? String == name && obj["max_tokens"] as? Int == 1200)
            }
            let answer = try await api.ask(key: key, model: name, question: "问", history: [])
            precondition(answer == "完成")
        }
        let native: Object = ["role": "assistant", "stop_reason": "end_turn",
                              "content": [["type": "thinking", "text": marker], ["type": "text", "text": "回答"]]]
        XEMFixture.plan(200, native, path: "messages") { obj in
            precondition(obj["messages"] != nil && obj["max_tokens"] as? Int == 1200)
        }
        let nativeAnswer = try await api.ask(key: key, model: "claude-fable-5", question: "问", history: [])
        precondition(nativeAnswer == "回答")
        let output: Object = ["type": "message", "role": "assistant",
                              "content": [["type": "output_text", "text": "完成"]]]
        let response: Object = ["status": "completed", "output": [output]]
        XEMFixture.plan(200, response, path: "responses") { obj in
            precondition(obj["input"] != nil && obj["messages"] == nil && obj["store"] as? Bool == false)
        }
        let unified = try await api.ask(key: key, model: "gpt-6.2-sol", question: "问", history: [])
        precondition(unified == "完成")
        XEMFixture.plan(429, challenge, post: true)
        await reject("受限") { try await api.ask(key: key, model: "claude-sonnet-5", question: "问", history: []) }
        XEMFixture.done()
        print("XEM offline checks passed")
    }
}
