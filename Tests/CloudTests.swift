import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Standalone offline test executable. No API credentials, keychain, or live service.
private typealias Object = [String: Any]
private let fixtureKey = "offline-placeholder-only"
private let privateMarker = "do-not-show-this-response"

private func json(_ object: Object) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

// Every URL is intercepted, including unexpected destinations. A missing fixture
// fails the test before any response is synthesized. Requests are made serially.
private final class OfflineProtocol: URLProtocol, @unchecked Sendable {
    private struct Reply {
        let path: String
        let data: Data
        let status: Int
        let mime: String
        let inspect: (Object) -> Void
    }

    private static let lock = NSLock()
    private static var pending: Reply?
    static func expect(_ path: String, _ data: Data, status: Int = 200,
                       mime: String = "application/json", inspect: @escaping (Object) -> Void = { _ in }) {
        lock.lock()
        defer { lock.unlock() }
        precondition(pending == nil, "Previous fixture was never consumed")
        pending = Reply(path: path, data: data, status: status, mime: mime, inspect: inspect)
    }

    private static func take() -> Reply {
        lock.lock()
        defer { lock.unlock() }
        guard let reply = pending else { preconditionFailure("Unexpected network request") }
        pending = nil
        return reply
    }

    static func finish() {
        lock.lock()
        defer { lock.unlock() }
        precondition(pending == nil, "Unused response fixture")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    // Darwin can turn a request body into an input stream. Linux usually keeps Data.
    private func body() -> Data {
        if let bytes = request.httpBody ?? task?.originalRequest?.httpBody { return bytes }
        guard let input = request.httpBodyStream ?? task?.originalRequest?.httpBodyStream else {
            preconditionFailure("Missing request body")
        }
        input.open()
        defer { input.close() }
        var bytes = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = input.read(&chunk, maxLength: 4096)
            precondition(n >= 0)
            if n == 0 { return bytes }
            bytes.append(contentsOf: chunk.prefix(n))
        }
    }

    override func startLoading() {
        let reply = Self.take()
        let fetch = reply.path == "models"
        precondition(request.httpMethod == (fetch ? "GET" : "POST"))
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/" + reply.path)
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + fixtureKey)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        if fetch {
            precondition(request.httpBody == nil && request.httpBodyStream == nil)
        } else {
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let bytes = body()
            precondition(bytes.range(of: Data(fixtureKey.utf8)) == nil, "Credential outside authorization header")
            reply.inspect(try! JSONSerialization.jsonObject(with: bytes) as! Object)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type": reply.mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
enum CloudTests {
    private static func message(_ text: String, notes: [Object] = []) -> Object {
        ["type": "message", "role": "assistant",
         "content": [["type": "output_text", "text": text, "annotations": notes]]]
    }

    private static func expectIssue(_ hint: String = "", _ action: () async throws -> Void) async throws {
        do {
            try await action()
            preconditionFailure("An invalid request or response succeeded")
        } catch let issue as AssistantIssue {
            let shown = AssistantIssue.userMessage(issue)
            precondition(!shown.isEmpty && (hint.isEmpty || shown.contains(hint)))
            precondition(!shown.contains(fixtureKey) && !shown.contains(privateMarker))
        }
    }

    private static func conversation(_ cloud: PhoneCloud) async throws {
        let old = ChatSource(title: "Old", url: "https://example.invalid/old")!
        var turns = (0..<5).map { ChatTurn(question: "Q\($0)", answer: "A\($0)", sources: [old]) }
        turns.append(ChatTurn(question: String(repeating: "问", count: 400), answer: String(repeating: "答", count: 650)))
        let ignored: Object = ["type": "message", "role": "user", "content": [["type": "output_text", "text": privateMarker]]]
        let reply = json(["output": [ignored, message("  你好"), message("明天见！ ")]])
        OfflineProtocol.expect("responses", reply) { body in
            precondition(body["model"] as? String == "gpt-4.1-mini")
            precondition(body["store"] as? Bool == false && body["tools"] == nil && body["tool_choice"] == nil)
            let input = body["input"] as! [[String: String]]
            precondition(input.count == 13 && input[0] == ["role": "user", "content": "Q0"])
            precondition(input[1] == ["role": "assistant", "content": "A0"])
            precondition(input[10]["content"]?.count == 350 && input[11]["content"]?.count == 550)
            precondition(input[12] == ["role": "user", "content": "解释一下联网查"])
            precondition(!input.description.contains("example.invalid"))
        }
        let turn = try await cloud.ask("  解释一下联网查\n", history: turns)
        precondition(turn.answer == "你好\n明天见！" && turn.sources.isEmpty)
        OfflineProtocol.expect("responses", reply) { body in
            let input = body["input"] as! [[String: String]]
            precondition(input.count == 2 && input.first?["role"] == "user")
            precondition(input.first?["content"]?.hasSuffix(privateMarker) == true)
            precondition(input.last?["content"] == "继续")
            precondition(!(body["instructions"] as! String).contains(privateMarker))
        }
        _ = try await cloud.ask("继续", history: [], project: privateMarker)
        let refusal: Object = ["type": "message", "role": "assistant",
                               "content": [["type": "refusal", "refusal": "无可用回答。"]]]
        let parsed = try PhoneCloud.parse(json(["output": [refusal]]), question: "Q", web: false)
        precondition(parsed.answer == "无可用回答。")
        let partial = json(["status": "incomplete", "output": [message(String(repeating: "长", count: 1900))]])
        let long = try PhoneCloud.parse(partial, question: "Q", web: false)
        precondition(long.answer.count <= 1800 && long.answer.contains("请继续"))
    }

    private static func catalog(_ session: URLSession) async throws {
        let cloud = PhoneCloud(key: fixtureKey, model: "gpt-6-luna", session: session)
        let presets = ModelCatalog.presets
        precondition(Set(presets).count == presets.count)
        precondition(ModelCatalog.groups(presets).flatMap(\.models) == presets)
        precondition(presets.contains("chat-latest") && presets.contains(PromptRules.standardModel))
        precondition(!presets.contains("gpt-4") && !presets.contains("gpt-5"))
        let extra = ["gpt-4", "gpt-6.3-astra-2026-11-01", "gpt-7-preview", "ft:gpt-4o:team:label:abc"]
        let blocked = ["o3", "vendor-test", "ft:other:project", "gpt-audio", "gpt-image-2", "gpt-4o-audio-preview", "gpt-4o-mini-tts",
                       "gpt-4o-mini-transcribe", "gpt-5-search-api", "o3-deep-research",
                       "text-embedding-3-small", "whisper-1", "gpt-6/path", "gpt-4o-realtime-preview",
                       "gpt-5.4-cyber", "sk-test", "gpt-6-luna ", "gpt-3.5-turbo-instruct"]
        let items = presets + extra + blocked + [presets[0]]
        OfflineProtocol.expect("models", json(["data": items.map { ["id": $0] }]))
        let found = try await cloud.listModels()
        precondition(found == presets + extra.sorted(by: >))
        OfflineProtocol.expect("models", json(["data": [["id": "gpt-image-2"]]]))
        let none = try await cloud.listModels()
        precondition(none.isEmpty)
        OfflineProtocol.expect("models", json(["data": [["broken": 2]]]))
        try await expectIssue("模型列表") { _ = try await cloud.listModels() }
        OfflineProtocol.expect("models", json(["error": privateMarker]), status: 401)
        try await expectIssue("密钥") { _ = try await cloud.listModels() }

        var history = (0..<35).map { ChatTurn(question: "Q\($0)", answer: "A\($0)") }
        history.append(ChatTurn(question: "联网查：今天", answer: privateMarker))
        OfflineProtocol.expect("responses", json(["status":"completed", "output":[message("成功")]])) { body in
            precondition(body["model"] as? String == "gpt-6-luna")
            precondition(body["reasoning"] as? [String:String] == ["effort":"low"])
            precondition((body["max_output_tokens"] as? Int ?? 0) >= 3000)
            let input = body["input"] as! [[String:String]]
            precondition(input.count == 65 && input[0]["content"] == "Q3" && input[63]["content"] == "A34")
            precondition(!input.description.contains(privateMarker))
        }
        _ = try await cloud.ask("Q35", history: history)
        precondition(!ModelCatalog.lowEffort("gpt-5.5-pro") && !ModelCatalog.lowEffort("gpt-4.1"))
        precondition(ModelCatalog.lowEffort("gpt-6.3-astra-2026-11-01"))

        let partial: Object = ["status":"incomplete", "incomplete_details":["reason":"max_output_tokens"], "output":[]]
        try await expectIssue("推理") { _ = try PhoneCloud.parse(json(partial), question: "Q", web: false) }
        for status in ["failed","cancelled","in_progress","queued"] {
            let failed = json(["status":status, "output":[message(privateMarker)]])
            try await expectIssue { _ = try PhoneCloud.parse(failed, question: "Q", web: false) }
        }
        for (code, hint) in [("model_not_found","下线"),("context_length_exceeded","输入上限")] {
            OfflineProtocol.expect("responses", json(["error":["code":code,"message":privateMarker]]), status: 400)
            try await expectIssue(hint) { _ = try await cloud.ask("Q", history: []) }
        }
    }

    private static func classic(_ session: URLSession) async throws {
        for id in ["gpt-3.5-turbo", "gpt-4-turbo", "gpt-4-0613"] {
            let cloud = PhoneCloud(key: fixtureKey, model: id, session: session)
            precondition(ModelCatalog.usesChatCompletions(id) && !ModelCatalog.supportsWeb(id))
            try await expectIssue("联网查") { _ = try await cloud.ask("联网查：新闻", history: []) }
            let response = json(["choices":[["message":["role":"assistant", "content":"你好"], "finish_reason":"stop"]]])
            OfflineProtocol.expect("chat/completions", response) { body in
                precondition(body["model"] as? String == id && body["store"] as? Bool == false)
                precondition(body["tools"] == nil && body["instructions"] == nil && body["input"] == nil)
                let input = body["messages"] as! [[String:String]]
                precondition(input.count == 4 && input.first?["role"] == "system")
                precondition(input[1]["content"] == "Q1" && input[2]["content"] == "A1" && input[3]["content"] == "Q2")
            }
            let turn = try await cloud.ask("Q2", history: [ChatTurn(question:"Q1", answer:"A1")])
            precondition(turn.answer == "你好")
            OfflineProtocol.expect("chat/completions", json(["choices":[]]))
            try await expectIssue { _ = try await cloud.ask("Q3", history: []) }
        }
        precondition(!ModelCatalog.usesChatCompletions("gpt-4.1") && !ModelCatalog.usesChatCompletions("gpt-4o"))
    }

    private static func search(_ cloud: PhoneCloud) async throws {
        let url = "https://example.org/articles/1"
        let valid: Object = ["type": "url_citation", "title": "  天文  ", "url": url]
        let unsafe: [Object] = ["http://example.org", "https://name:pass@example.org", "file:///x"].map {
            ["type": "url_citation", "url": $0]
        }
        let answer = message("今晚可以看星星。[天文](\(url)) https://example.invalid/no-annotation",
                             notes: [valid, valid] + unsafe)
        let found: Object = ["type": "web_search_call", "status": "completed"]
        for prefix in ["联网查：", "联网查:"] {
            OfflineProtocol.expect("responses", json(["output": [found, answer]])) { body in
                precondition(body["store"] as? Bool == false)
                precondition(body["tools"] as? [[String: String]] == [["type": "web_search"]])
                precondition(body["tool_choice"] as? String == "required")
                let input = body["input"] as! [[String:String]]
                precondition(input.count == 3 && !input.description.contains(privateMarker))
                precondition((body["instructions"] as? String)?.contains("本次需要检索网络") == true)
            }
            let turn = try await cloud.ask(prefix + "今晚的天空", history: [
                ChatTurn(question: "个人问题", answer: privateMarker),
                ChatTurn(question: "联网查：上次搜索", answer: "上次来源")
            ], project: privateMarker)
            precondition(turn.sources.count == 1 && turn.sources.first?.title == "天文")
            let links = turn.displayAnswer.runs.compactMap { $0.link?.absoluteString }
            precondition(links == [url])
            precondition(!turn.spokenAnswer.contains("https") && turn.spokenAnswer.contains("看星星"))
        }
        // Both a completed search and an accepted citation are required.
        let incomplete: Object = ["type": "web_search_call", "status": "in_progress"]
        for items in [[answer], [incomplete, answer], [found, message("文字", notes: unsafe)]] {
            try await expectIssue("来源") {
                _ = try PhoneCloud.parse(json(["output": items]), question: "Q", web: true)
            }
        }
        for bad in ["o1-mini", "other-model", "gpt-image-2.6-flare", "gpt-4o-mini-tts", "gpt-realtime-2.1-mini"] {
            try await expectIssue("GPT") { _ = try await PhoneCloud(key: fixtureKey, model: bad).ask("测试", history: []) }
        }
    }

    private static func speech(_ cloud: PhoneCloud) async throws {
        let data = Data([0x49, 0x44, 0x33, 0x04]) // Transport fixture, not a playable recording.
        let available = ["tts-1", "gpt-transcribe", "gpt-realtime-1.5"]
        let ids = available + ["gpt-realtime-1.5", "gpt-4.1", privateMarker, "tts-1-bogus"]
        OfflineProtocol.expect("models", json(["data": ids.map { ["id": $0] }]))
        let found = try await cloud.voiceModels()
        precondition(found == Set(available))
        OfflineProtocol.expect("models", json(["error": privateMarker]), status: 401)
        try await expectIssue("密钥") { _ = try await cloud.voiceModels() }
        precondition(VoiceModels.ttsOptions == ["gpt-4o-mini-tts", "tts-1", "tts-1-hd"])
        for model in ["tts-1", "tts-1-hd"] {
            let options = VoiceModels(tts: model)
            for voice in ["alloy", "ash", "coral", "echo", "fable", "onyx", "nova", "sage", "shimmer"] {
                OfflineProtocol.expect("audio/speech", data, mime: "audio/mpeg") { body in
                    precondition(body["model"] as? String == model)
                    precondition(body["voice"] as? String == voice && body["speed"] as? Double == 1.25)
                    precondition(body["instructions"] == nil && body["response_format"] as? String == "mp3")
                }
                _ = try await cloud.speech("测试", voice: voice, speed: 1.25, options: options)
            }
            for voice in ["marin", "cedar", "ballad", "verse", "voice_authorized"] {
                try await expectIssue("不支持") { _ = try await cloud.speech("测试", voice: voice, options: options) }
            }
        }
        try await expectIssue {
            _ = try await cloud.speech("测试", voice: "coral", options: VoiceModels(tts: "unlisted"))
        }
        for voice in PromptRules.voices.dropFirst() {
            OfflineProtocol.expect("audio/speech", data, mime: "audio/mpeg") { body in
                precondition(body["model"] as? String == "gpt-4o-mini-tts")
                precondition(body["voice"] as? String == voice && body["response_format"] as? String == "mp3")
                precondition((body["input"] as? String)?.count == 260)
            }
            let bytes = try await cloud.speech(String(repeating: "音", count: 300), voice: voice)
            precondition(bytes == data)
        }
        OfflineProtocol.expect("audio/speech", data, mime: "audio/mpeg") { body in
            precondition(body["voice"] as? [String:String] == ["id":"voice_1234"])
        }
        _ = try await cloud.speech("测试", voice: "voice_1234")
        precondition(Set(PromptRules.styles.map(ModelCatalog.voicePrompt)).count == PromptRules.styles.count)
        for (speed, expected) in [(0.5, 0.75), (1.25, 1.25), (2.5, 1.5), (.nan, 1.0)] {
            OfflineProtocol.expect("audio/speech", data, mime: "audio/mpeg") { body in
                precondition(body["speed"] as? Double == expected)
                precondition(body["instructions"] as? String == ModelCatalog.voicePrompt("讲故事"))
            }
            _ = try await cloud.speech("测试", voice: "marin", style: "讲故事", speed: speed)
        }
        for voice in ["system", "invalid", "voice_", "voice_1234/abc"] {
            try await expectIssue { _ = try await cloud.speech("测试", voice: voice) }
        }
        OfflineProtocol.expect("audio/speech", json(["error": privateMarker]))
        try await expectIssue("格式") { _ = try await cloud.speech("测试", voice: "nova") }
        OfflineProtocol.expect("audio/speech", Data(repeating: 1, count: PairedWire.audioLimit + 1), mime: "audio/mpeg")
        try await expectIssue("过长") { _ = try await cloud.speech("测试", voice: "nova") }
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineProtocol.self]
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cloud = PhoneCloud(key: fixtureKey, model: "gpt-4.1-mini", session: session)
        try await catalog(session)
        try await classic(session)
        try await conversation(cloud)
        try await search(cloud)
        try await speech(cloud)

        // Invalid prompts and credentials must fail before URLSession is called.
        let empty = PhoneCloud(key: "", model: PromptRules.standardModel, session: session)
        try await expectIssue("密钥") { _ = try await empty.ask("Q", history: []) }
        try await expectIssue { _ = try await cloud.ask("联网查：  ", history: []) }
        try await expectIssue { _ = try await cloud.ask(String(repeating: "字", count: 601), history: []) }
        let privateError = json(["error": ["message": privateMarker + fixtureKey]])
        for (status, hint) in [(401, "密钥"), (403, "无权"), (429, "额度"), (422, "模型"), (503, "繁忙"), (418, "418")] {
            OfflineProtocol.expect("responses", privateError, status: status)
            try await expectIssue(hint) { _ = try await cloud.ask("Q", history: []) }
        }
        for badData in [privateError, Data(), Data(privateMarker.utf8), json(["output": []])] {
            try await expectIssue { _ = try PhoneCloud.parse(badData, question: "Q", web: false) }
        }
        OfflineProtocol.finish()
        print("通过 · 模型同步、两类对话接口、32 轮上下文、独立搜索与来源、3 种朗读模型、13 种音色、6 种风格、语速和异常处理（离线模拟）")
    }
}
