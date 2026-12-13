import Foundation
import Combine
import Security

/// This is the user's private relay credential, never an OpenAI API key,
/// ChatGPT session, Codex CLI login or personal GitHub access token.
private struct RelaySettings: Codable {
    let endpoint: String
    let token: String
    var taskId = ""
    var taskProject = ""
}

private struct RelayIssue: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

private enum RelayVault {
    static let issue = RelayIssue("无法访问 Codex 中继配置，请先解锁 iPhone。")
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: "Codex.Relay.v1",
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "TizzyQDot") + ".codex",
         kSecAttrSynchronizable as String: false]
    }

    static func load() throws -> RelaySettings? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let settings = try? JSONDecoder().decode(RelaySettings.self, from: data) else { throw issue }
        return settings
    }

    static func save(_ settings: RelaySettings) throws {
        guard let data = try? JSONEncoder().encode(settings) else { throw issue }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(update) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw issue }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw issue }
    }
}

private final class RelayDirectOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class CodexRelay: ObservableObject {
    @Published private(set) var endpoint = ""
    @Published private(set) var configured = false
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var canSubmit = false
    @Published private(set) var project = ""
    @Published private(set) var message = "请在 iPhone 上配置自己的 Codex 中继。"
    @Published private(set) var taskId = ""
    @Published private(set) var state = ""

    private struct Submission: Encodable {
        let requestId: String
        let prompt: String
        let project: String
    }
    private struct Result: Codable {
        let ok: Bool
        let message: String
        var project = ""
        var ready = false
        var canSubmit = false
        var taskId: String?
        var state: String?
    }
    private enum Action: String { case status, submit, refresh }
    private var approval: (epoch: UUID, project: String, time: TimeInterval)?
    private var watchSession: URLSession?
    private var requests = [TimeInterval]()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private let busyText = "已有一个 Codex 请求，请稍后再试。"

    init() { restoreIfNeeded() }

    func restoreIfNeeded() {
        guard !configured else { return }
        do {
            if let settings = try RelayVault.load() {
                guard Self.address(settings.endpoint) == settings.endpoint,
                      Self.validToken(settings.token) else { throw RelayIssue("请重新配置 Codex 中继。") }
                load(settings)
            }
        } catch { message = error.localizedDescription }
    }

    private func load(_ settings: RelaySettings?) {
        approval = nil
        configured = settings != nil
        endpoint = settings?.endpoint ?? ""
        taskId = settings?.taskId ?? ""
        state = ""
        project = ""
        ready = false
        canSubmit = false
        message = configured ? "配置已保存，请检查中继连接。" : "请在 iPhone 上配置自己的 Codex 中继。"
    }

    // A bare HTTPS origin only. Never put credentials in the URL or reuse an
    // old credential when the user edits the host or port.
    private static func address(_ raw: String) -> String? {
        var origin = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if origin.last == "/" { origin.removeLast() }
        guard origin.utf8.count <= 280,
              origin.range(of: #"^https://[a-z0-9.-]+(?::[0-9]{1,5})?\z"#, options: .regularExpression) != nil,
              let parts = URLComponents(string: origin), let host = parts.host, host.count <= 253,
              (1...65535).contains(parts.port ?? 443),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-")
              }) else { return nil }
        return origin
    }

    private static func validToken(_ token: String) -> Bool {
        guard token.range(of: #"^[A-Za-z0-9_-]{43,256}\z"#, options: .regularExpression) != nil,
              !["sk-", "ghp_", "gho_", "ghs_", "ghr_", "ghu_", "github_pat_"].contains(where: token.lowercased().hasPrefix)
        else { return false }
        return !token.allSatisfy(\.isHexDigit) || token.count == 64
    }

    func save(endpoint raw: String, token input: String) throws {
        guard !busy else { throw RelayIssue(busyText) }
        guard let url = Self.address(raw) else { throw RelayIssue("请填写中继的 HTTPS 地址，可带端口，请移除路径、账号和参数。") }
        let token = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty, let old = try RelayVault.load(), old.endpoint == url, Self.validToken(old.token) {
            load(old)
            return
        }
        guard Self.validToken(token) else {
            throw RelayIssue("请填写中继专用令牌，使用 64 位十六进制或 43 至 256 位 Base64URL。更换地址后需重新填写。")
        }
        let settings = RelaySettings(endpoint: url, token: token)
        try RelayVault.save(settings)
        load(settings)
    }

    func clear() throws {
        guard !busy else { throw RelayIssue(busyText) }
        try RelayVault.clear()
        load(nil)
    }

    func check() async { _ = await perform(.status) }
    func refreshTask() async { _ = await perform(.refresh) }

    func retireWatch() {
        approval = nil
        watchSession?.invalidateAndCancel()
    }

    // JSON is separate from the existing binary property-list dialogue protocol.
    // Only a foreground Watch confirmation issues "submit". This method accepts
    // no endpoint, token, task path, history, attachment, health or draft data.
    func watch(_ data: Data, epoch: UUID, active: () -> Bool) async -> Data {
        func encoded(_ value: Result) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
        let bad = Result(ok: false, message: "请更新两端并重新检查 Codex。")
        guard active(), data.count <= 8192,
              let fields = try? JSONDecoder().decode([String: String].self, from: data),
              fields["channel"] == "tizzyq.codex.v1", let name = fields["action"], let action = Action(rawValue: name),
              let id = fields["requestId"], UUID(uuidString: id) != nil,
              Set(fields.keys).isSubset(of: ["channel", "action", "requestId", "prompt", "project"]) else { return encoded(bad) }
        var submission: Submission?
        if action != .status {
            guard let approval, approval.epoch == epoch, approval.project.utf8.elementsEqual(project.utf8),
                  fields["project"].map({ $0.utf8.elementsEqual(project.utf8) }) ?? (action == .refresh) else {
                return encoded(Result(ok: false, message: "手表或项目已更改，请先检查 Codex 连接。"))
            }
            if action == .submit {
                guard ready, canSubmit, now - approval.time < 900 else {
                    return encoded(Result(ok: false, message: "请重新检查 Codex 连接后再确认任务。"))
                }
                guard let prompt = DotMail.task(fields["prompt"] ?? ""), prompt != "-", prompt.unicodeScalars.count <= 600,
                      (try? ProjectContext.validate(prompt)) != nil,
                      prompt.range(of: #"(?i)\b(?:gh[oprsu]_|github_pat_)[a-z0-9_]{12,}|-----BEGIN .*PRIVATE KEY-----"#,
                                   options: .regularExpression) == nil else {
                    return encoded(Result(ok: false, message: "请保留 1 至 600 字任务，并移除密钥和登录凭据。"))
                }
                submission = Submission(requestId: id, prompt: prompt, project: project)
            }
        }
        guard action == .submit || fields["prompt"] == nil else { return encoded(bad) }
        return encoded(await perform(action, submission: submission, epoch: epoch, active: active))
    }

    private func perform(_ action: Action, submission: Submission? = nil, epoch: UUID? = nil,
                         active: () -> Bool = { true }) async -> Result {
        guard !busy else { return Result(ok: false, message: busyText) }
        busy = true
        defer { busy = false }
        do {
            if action == .status && epoch != nil { approval = nil }
            guard var settings = try RelayVault.load(), Self.validToken(settings.token),
                  Self.address(settings.endpoint) == settings.endpoint else {
                throw RelayIssue("请在 iPhone 上配置自己的 Codex 中继。")
            }
            if !configured { load(settings) }
            guard settings.endpoint == endpoint else { throw RelayIssue("配置已变更，请重新打开 iPhone 端。") }
            let path: String
            switch action {
            case .status: path = "/v1/status"
            case .submit:
                guard let submission, !submission.prompt.contains(settings.token) else {
                    throw RelayIssue("请移除任务中的令牌。")
                }
                path = "/v1/tasks"
            case .refresh:
                guard !taskId.isEmpty, settings.taskId == taskId, Self.safeID(taskId) else {
                    throw RelayIssue("还没有可刷新的 Codex 任务。")
                }
                path = "/v1/tasks/" + taskId
            }
            requests.removeAll { now - $0 >= 60 }
            guard requests.count < 24 else { throw RelayIssue("检查过于频繁，请稍后再试。") }
            requests.append(now)
            let result = try await fetch(settings, path: path, submission: submission, watch: epoch != nil)
            guard active() else { throw CancellationError() }
            guard result.ok else { throw RelayIssue("中继未确认请求，请检查项目授权和 Codex 登录状态。") }
            let alias = result.project
            guard (1...80).contains(alias.count), alias.utf8.count <= 320,
                  (try? ProjectContext.validate(alias)) == alias,
                  !alias.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  [alias, result.taskId ?? "", result.state ?? ""].allSatisfy({ !$0.contains(settings.token) }) else {
                throw RelayIssue("中继项目名称无效。")
            }
            if action == .status {
                if !settings.taskProject.utf8.elementsEqual(alias.utf8) && !settings.taskId.isEmpty {
                    settings.taskProject = ""
                    settings.taskId = ""
                    try RelayVault.save(settings)
                    taskId = ""
                    state = ""
                }
                if let epoch, result.ready { approval = (epoch, alias, now) }
                else if !alias.utf8.elementsEqual(project.utf8) { approval = nil }
                message = !result.ready ? "中继暂未就绪，请检查云端 Codex 登录状态。" :
                    result.canSubmit ? "已连接，可以在手表上确认任务。" : "已连接，当前仅可查看任务。"
            } else {
                guard alias.utf8.elementsEqual((submission?.project ?? settings.taskProject).utf8),
                      let id = result.taskId, Self.safeID(id), action == .submit || id == taskId,
                      (result.state ?? "").range(of: #"^[A-Za-z0-9_-]{0,40}\z"#, options: .regularExpression) != nil else {
                    throw RelayIssue("任务或项目与预期不符，请到 Codex 核对。")
                }
                if action == .submit {
                    settings.taskProject = alias
                    settings.taskId = id
                    try RelayVault.save(settings)
                    taskId = id
                }
                state = result.state ?? ""
                message = action == .submit ? "Codex 已接收任务，可手动刷新进度。" : "已更新最近一次任务的状态。"
            }
            project = alias
            ready = result.ready
            canSubmit = ready && result.canSubmit
            return Result(ok: true, message: message, project: project, ready: ready, canSubmit: canSubmit,
                          taskId: taskId.isEmpty ? nil : taskId, state: state.isEmpty ? nil : state)
        } catch {
            guard active() else { return Result(ok: false, message: "手表已切换，请重新检查。") }
            ready = false
            canSubmit = false
            approval = nil
            message = (error as? RelayIssue)?.text ?? "无法连接中继，请检查网络、HTTPS 证书和服务状态。"
            if action == .submit { message += " 请先在 Codex 核对是否已创建，避免重复提交。" }
            return Result(ok: false, message: message)
        }
    }

    private static func safeID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil
    }

    private func fetch(_ settings: RelaySettings, path: String, submission: Submission?, watch: Bool) async throws -> Result {
        guard let url = URL(string: settings.endpoint + path) else { throw RelayIssue("请检查 HTTPS 中继地址。") }
        let timeout: TimeInterval = submission == nil ? 21 : 42
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Bearer " + settings.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let submission {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(submission)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: RelayDirectOnly(), delegateQueue: nil)
        if watch { watchSession = session }
        defer {
            if watch { watchSession = nil }
            session.invalidateAndCancel()
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw RelayIssue("中继响应来源不符。") }
        switch http.statusCode {
        case 200...299: break
        case 300...399: throw RelayIssue("中继要求跳转，请直接填写最终 HTTPS 地址。")
        case 401, 403: throw RelayIssue("中继拒绝访问，请在 iPhone 核对专用令牌和项目授权。")
        case 409: throw RelayIssue("项目或任务编号冲突，请先在 Codex 中核对。")
        case 429: throw RelayIssue("中继请求过多，请稍后再试。")
        default: throw RelayIssue("中继暂时无法处理请求，请检查云端配置和 Codex 登录状态。")
        }
        var data = Data()
        guard http.mimeType == "application/json", http.expectedContentLength <= 8192 else { throw RelayIssue("中继响应格式无效。") }
        for try await byte in bytes {
            guard data.count < 8192 else { throw RelayIssue("中继响应过大。") }
            data.append(byte)
        }
        guard let result = try? JSONDecoder().decode(Result.self, from: data) else { throw RelayIssue("请检查中继版本和配置。") }
        return result
    }
}
