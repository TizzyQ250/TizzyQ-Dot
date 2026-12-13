import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Standalone transport and validation tests. Every URL is intercepted.
private let token = "fixture-credential-offline-only"
private let marker = "do-not-show-the-error-body"

private final class StubImage: URLProtocol, @unchecked Sendable {
    struct Response {
        let status: Int
        let headers: [String: String]
        let data: Data
        let inspect: ([String: Any]) -> Void
    }
    private static let lock = NSLock()
    private static var response: Response?

    static func next(_ data: Data, status: Int = 200,
                     headers: [String: String] = ["Content-Type":"application/json; charset=utf-8"],
                     inspect: @escaping ([String: Any]) -> Void = { _ in }) {
        lock.lock()
        defer { lock.unlock() }
        precondition(response == nil, "Unused fixture")
        response = Response(status: status, headers: headers, data: data, inspect: inspect)
    }

    static func verifyEmpty() {
        lock.lock()
        defer { lock.unlock() }
        precondition(response == nil, "No request observed")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func body() -> Data {
        if let data = request.httpBody ?? task?.originalRequest?.httpBody { return data }
        guard let stream = request.httpBodyStream ?? task?.originalRequest?.httpBodyStream else {
            preconditionFailure("Missing body")
        }
        stream.open()
        defer { stream.close() }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            precondition(count >= 0)
            if count == 0 { return bytes }
            bytes.append(contentsOf: buffer.prefix(count))
        }
    }

    override func startLoading() {
        Self.lock.lock()
        guard let reply = Self.response else { preconditionFailure("Unexpected network request or retry") }
        Self.response = nil
        Self.lock.unlock()
        precondition(request.httpMethod == "POST" && request.url?.absoluteString == "https://api.openai.com/v1/images/generations")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let data = body()
        precondition(data.range(of: Data(token.utf8)) == nil)
        reply.inspect(try! JSONSerialization.jsonObject(with: data) as! [String: Any])
        // A zero status keeps the connection pending to exercise cancellation.
        guard reply.status != 0 else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data.prefix(32))
        client?.urlProtocol(self, didLoad: reply.data.dropFirst(32))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum ImageTests {
    private static func packet(_ bytes: Data, size: String = "1024x1024", format: String = "jpeg") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "output_format": format, "size": size, "data": [["b64_json": bytes.base64EncodedString()]]
        ] as [String: Any])
    }

    // Synthetic JPEG frame markers only. Actual device decoding requires a separate test.
    private static func frame(_ size: String) -> Data {
        let dimensions = size.split(separator: "x").map { Int($0)! }
        let width = dimensions[0], height = dimensions[1]
        return Data([0xff,0xd8, 0xff,0xe0,0,4,0,0, 0xff,0xc0,0,11,8,
                     UInt8(height / 256), UInt8(height % 256), UInt8(width / 256), UInt8(width % 256),
                     1,1,0x11,0, 0xff,0xda,0,8,1,1,0,0,63,0, 0x11,0xff,0xd9])
    }

    private static func rejected(_ hint: String, _ block: () async throws -> Data) async throws {
        do {
            _ = try await block()
            preconditionFailure("Invalid request or response succeeded")
        } catch let issue as AssistantIssue {
            precondition(issue.message.contains(hint), "Unexpected error: " + issue.message)
            precondition(!issue.message.contains(token) && !issue.message.contains(marker))
        }
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubImage.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = ImageService(key: token, session: session)
        let model = ImageService.models[0]
        let size = ImageService.sizes[0]
        func draw(_ prompt: String = "山谷", using client: ImageService? = nil) async throws -> Data {
            try await (client ?? service).generate(prompt, model: model, quality: "low", size: size)
        }

        precondition(model == "gpt-image-2.6-flare" && size == "1024x1024")
        let boundary = try ImageService.validate(" " + String(repeating: "画", count: 600) + " ")
        precondition(boundary.count == 600)
        for prompt in ["   \n", String(repeating: "画", count: 601), "x" + String(repeating: "\u{300}", count: 3000)] {
            try await rejected("600") { try await draw(prompt) }
        }
        for key in ["", token + "\n", token + " extra", String(repeating: "a", count: 1025)] {
            try await rejected("密钥") { try await draw(using: ImageService(key: key, session: session)) }
        }
        for (bad, quality, shape) in [("dall-e-3", "low", size), (model,"max",size), (model,"low","auto")] {
            try await rejected("选择") { try await service.generate("山谷", model: bad, quality: quality, size: shape) }
        }

        for id in ImageService.models {
            for quality in ImageService.qualities {
                for shape in ImageService.sizes {
                    let jpeg = frame(shape)
                    StubImage.next(packet(jpeg, size: shape)) { body in
                        precondition(body.count == 7 && body["n"] as? Int == 1)
                        precondition(body["model"] as? String == id && body["quality"] as? String == quality)
                        precondition(body["prompt"] as? String == "星空" && body["size"] as? String == shape)
                        precondition(body["output_format"] as? String == "jpeg" && body["output_compression"] as? Int == 85)
                    }
                    let result = try await service.generate(" 星空\n", model: id, quality: quality, size: shape)
                    precondition(result == jpeg)
                }
            }
        }

        let privateError = Data((token + marker).utf8)
        for (status, hint) in [(307,"重定向"),(400,"描述"),(401,"密钥"),(403,"权限"),(404,"权限"),(429,"额度"),(503,"繁忙")] {
            StubImage.next(privateError, status: status)
            try await rejected(hint) { try await draw() }
        }
        StubImage.next(privateError, headers: ["Content-Type":"image/jpeg"])
        try await rejected("格式") { try await draw() }
        StubImage.next(privateError, headers: ["Content-Type":"application/json", "Content-Length":"9000000"])
        try await rejected("过大") { try await draw() }
        StubImage.next(Data(repeating: 0x40, count: 4 * 1024 * 1024 + 1))
        try await rejected("过大") { try await draw() }

        let jpeg = frame(size)
        let invalid = [
            Data(), privateError, Data(#"{"data":[{"url":"https://example.invalid/not-allowed"}]}"#.utf8),
            Data(#"{"data":[{"b64_json":"^^^^"}]}"#.utf8), packet(jpeg, format: "png"),
            packet(jpeg, size: "1536x1024"), packet(frame("8192x8192")), packet(Data(jpeg.dropLast(2))),
            packet(Data([0xff,0xd8,0xff,0xd9])), packet(Data(repeating: 0x01, count: 2 * 1024 * 1024 + 1))
        ]
        for body in invalid {
            StubImage.next(body)
            try await rejected("JPEG") { try await draw() }
        }
        let (started, signal) = AsyncStream<Void>.makeStream()
        StubImage.next(Data(), status: 0) { _ in signal.yield(()); signal.finish() }
        let pending = Task { try await draw() }
        for await _ in started { pending.cancel() }
        do {
            _ = try await pending.value
            preconditionFailure("Cancellation must stop the in-flight request")
        } catch is CancellationError {}
        StubImage.verifyEmpty()
        print("通过 · 24 组绘图参数、单次请求与取消、提示与凭据校验、重定向防护、JPEG 尺寸、大小限制和错误脱敏（离线模拟）")
    }
}
