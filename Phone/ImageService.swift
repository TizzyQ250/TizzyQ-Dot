import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One explicit iPhone confirmation, one image request. No chat history,
/// inferred prompt, remote image URL, automatic model substitution or retry.
/// https://developers.openai.com/api/docs/guides/image-generation/
struct ImageService {
    static let models = ["gpt-image-2.6-flare", "gpt-image-2.6-sunburst",
                         "gpt-image-2.5-flare", "gpt-image-2.5-sunburst"]
    static let qualities = ["low", "medium"]
    static let sizes = ["1024x1024", "1536x1024", "1024x1536"]
    private static let endpoint = URL(string: "https://api.openai.com/v1/images/generations")!
    private static let imageLimit = 2 * 1024 * 1024
    private let key: String
    private let session: URLSession?

    init(key: String, session: URLSession? = nil) {
        self.key = key
        self.session = session
    }

    static func validate(_ prompt: String) throws -> String {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4500, text.count <= 600 else {
            throw AssistantIssue("请用 1 至 600 字描述想生成的画面。")
        }
        return text
    }

    func generate(_ prompt: String, model: String, quality: String, size: String) async throws -> Data {
        try Task.checkCancellation()
        let text = try Self.validate(prompt)
        guard Self.models.contains(model), Self.qualities.contains(quality), Self.sizes.contains(size) else {
            throw AssistantIssue("请重新选择绘图模型、画质和尺寸。")
        }
        guard (16...1024).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains(Int($0)) }) else {
            throw AssistantIssue("请先在 iPhone 设置有效的 OpenAI API 密钥。")
        }
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "prompt": text, "quality": quality, "size": size,
            "n": 1, "output_format": "jpeg", "output_compression": 85
        ] as [String: Any])

        let config = URLSessionConfiguration.ephemeral
        // Permit an offline URLProtocol fixture without inheriting cookies or credentials.
        if let session { config.protocolClasses = session.configuration.protocolClasses }
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 210
        let data = try await ImageTransfer().fetch(request, config: config)
        try Task.checkCancellation()
        let image = try Self.decode(data, size: size)
        try Task.checkCancellation()
        return image
    }

    private static func decode(_ data: Data, size: String) throws -> Data {
        struct Payload: Decodable {
            struct Image: Decodable { let b64_json: String }
            let data: [Image]
            let output_format: String?
            let size: String?
            // A non-null API error must not be treated as a successful generation.
            struct ServiceError: Decodable {}
            let error: ServiceError?
        }
        guard let page = try? JSONDecoder().decode(Payload.self, from: data), page.error == nil,
              page.output_format == nil || page.output_format == "jpeg",
              page.size == nil || page.size == size,
              page.data.count == 1, let raw = page.data.first?.b64_json,
              raw.utf8.count <= 4 * ((imageLimit + 2) / 3),
              let bytes = Data(base64Encoded: raw), bytes.count <= imageLimit,
              validFrame(bytes, size: size) else {
            throw AssistantIssue("没有收到可显示的 JPEG 图片。请先检查 API 用量，再决定是否重试。")
        }
        return bytes
    }

    // Bound the decoded pixel dimensions before handing the data to the UI decoder.
    // Accept baseline, extended sequential, and progressive 8-bit JPEG frames.
    private static func validFrame(_ data: Data, size: String) -> Bool {
        guard data.count > 20, data.starts(with: [0xff, 0xd8]), data.suffix(2) == Data([0xff, 0xd9]) else {
            return false
        }
        func uint16(_ offset: Int) -> Int { Int(data[offset]) * 256 + Int(data[offset + 1]) }
        var i = 2
        var found = false
        while i + 4 <= data.count {
            guard data[i] == 0xff else { return false }
            while i < data.count && data[i] == 0xff { i += 1 }
            guard i + 3 <= data.count else { return false }
            let marker = data[i]
            i += 1
            let length = uint16(i)
            guard length >= 2, i + length <= data.count - 2 else { return false }
            switch marker {
            case 0xc0...0xc2:
                guard !found, length >= 11, data[i + 2] == 8,
                      length == 8 + 3 * Int(data[i + 7]),
                      "\(uint16(i + 5))x\(uint16(i + 3))" == size else { return false }
                found = true
            case 0xda: return found && length >= 8 && i + length < data.count - 2
            case 0xc4, 0xdb, 0xdd, 0xe0...0xef, 0xfe: break
            default: return false
            }
            i += length
        }
        return false
    }
}

// Each transfer owns one task. URLSession serializes delegate callbacks.
// Cancellation can arrive from another queue during task creation.
private final class ImageTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit = 4 * 1024 * 1024
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var result: CheckedContinuation<Data, Error>?
    private var issue: AssistantIssue?
    private var body = Data()

    func fetch(_ request: URLRequest, config: URLSessionConfiguration) async throws -> Data {
        let client = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let job = client.dataTask(with: request)
                task = job
                result = continuation
                lock.unlock()
                job.resume()
            }
        }, onCancel: {
            self.lock.lock()
            self.cancelled = true
            let job = self.task
            self.lock.unlock()
            job?.cancel()
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        issue = AssistantIssue("绘图服务返回了重定向，已停止请求。")
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.url == dataTask.originalRequest?.url else {
            issue = AssistantIssue("无法确认绘图服务的响应。")
            completionHandler(.cancel)
            return
        }
        switch http.statusCode {
        case 200:
            if http.mimeType?.lowercased() != "application/json" {
                issue = AssistantIssue("绘图服务返回了未知格式。")
            } else if http.expectedContentLength > Int64(limit) {
                issue = AssistantIssue("绘图响应过大，请尝试低画质。")
            }
        case 300...399: issue = AssistantIssue("绘图服务返回了重定向，已停止请求。")
        case 401: issue = AssistantIssue("请检查 iPhone 上保存的 OpenAI API 密钥。")
        case 403, 404: issue = AssistantIssue("此 API 项目无法使用所选绘图模型，请检查项目权限。")
        case 429: issue = AssistantIssue("绘图额度不足或请求过于频繁，请检查 API 用量。")
        case 500...599: issue = AssistantIssue("绘图服务暂时繁忙，请稍后再试。")
        default: issue = AssistantIssue("绘图请求未通过，请检查描述、画质和模型。")
        }
        completionHandler(issue == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard issue == nil else { return }
        guard data.count <= limit - body.count else {
            issue = AssistantIssue("绘图响应过大，请尝试低画质。")
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let call = result
        let stopped = cancelled
        result = nil
        self.task = nil
        lock.unlock()
        if stopped { call?.resume(throwing: CancellationError()) }
        else if let issue { call?.resume(throwing: issue) }
        else if error != nil {
            call?.resume(throwing: AssistantIssue("绘图连接中断或超时，请先检查 API 用量，避免重复生成。"))
        } else { call?.resume(returning: body) }
    }
}
