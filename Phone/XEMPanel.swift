import Foundation
import Combine
import SwiftUI
import Security

// The selected model, independent token and an opaque rotation ID form one
// keychain item. Nothing in this item is synchronized or sent to the Watch
// except the display model name and the rotation ID.
private struct XEMAccount: Codable {
    let token: String
    let model: String
    let revision: UUID
}

private enum XEMVault {
    private static let issue = AssistantIssue("无法访问 xem 的钥匙串，请先解锁 iPhone。")
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: "XEM.v1",
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "TizzyQDot") + ".xem",
         kSecAttrSynchronizable as String: false]
    }

    static func read() throws -> XEMAccount? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let account = try? JSONDecoder().decode(XEMAccount.self, from: bytes) else { throw issue }
        return account
    }

    static func save(_ account: XEMAccount) throws {
        let changes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw issue }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw issue }
    }
}

@MainActor
final class XEMService: ObservableObject {
    struct Catalog {
        fileprivate let key: String
        fileprivate let client: XEMClient
        let models: [String]
    }
    @Published private(set) var model = ""
    @Published private(set) var turns = [ChatTurn]()
    @Published private var requesting = false
    @Published private var voiceOwner: UUID?
    var busy: Bool { requesting || voiceOwner != nil }

    // A spoken conversation is separate from the XEM text window. The
    // revision is opaque and bound to this exact key and model.
    func voiceRevision(for model: String) throws -> UUID {
        let current = try account()
        guard current.model == model else { throw AssistantIssue("已切换模型，请重新打开语音助手。") }
        return current.revision
    }

    func reserveVoice(_ id: UUID, model: String, revision: UUID, watchEpoch: UUID?) throws {
        guard !busy else { throw busyIssue }
        guard try voiceRevision(for: model) == revision else {
            throw AssistantIssue("xem 设置已改变，请重新检查模型。")
        }
        if let watchEpoch {
            guard approval?.epoch == watchEpoch, approval?.revision == revision else {
                throw AssistantIssue("请先在手表的「xem API」点「检查 iPhone」。")
            }
        }
        voiceOwner = id
    }

    func releaseVoice(_ id: UUID) {
        if voiceOwner == id { voiceOwner = nil }
    }

    func voiceAnswer(_ text: String, history: [ChatTurn], owner: UUID, revision: UUID) async throws -> ChatTurn {
        try Task.checkCancellation()
        let current = try account()
        guard voiceOwner == owner, current.revision == revision else { throw unavailable }
        let turn = try await answer(text, history: history, account: current, watch: false, spoken: true)
        guard voiceOwner == owner, try account().revision == revision else { throw unavailable }
        return turn
    }
    private var approval: (epoch: UUID, revision: UUID)?
    private var watchJob: Task<String, Error>?
    private var consumed = [UUID]()
    private var client = XEMClient()
    private let unavailable = AssistantIssue("请先在 iPhone 的「xem API」配置专用密钥并选择对话模型。")
    private let busyIssue = AssistantIssue("已有一条 xem 请求正在处理，请稍后再试。")

    init() { restoreIfNeeded() }

    static func containsKey(_ value: String) throws -> Bool {
        guard let stored = try XEMVault.read() else { return false }
        return value.contains(stored.token)
    }

    func restoreIfNeeded() {
        if model.isEmpty, let stored = try? account() { model = stored.model }
    }

    private func validate(_ key: String) throws {
        guard XEMClient.validKey(key), try !PhoneBridge.containsOpenAIKey(key) else {
            throw AssistantIssue("请使用不同于 OpenAI 密钥的 xem 专用密钥。")
        }
    }

    private func account() throws -> XEMAccount {
        guard let stored = try XEMVault.read(), XEMClient.isChatModel(stored.model),
              !stored.model.contains(stored.token) else { throw unavailable }
        try validate(stored.token)
        return stored
    }

    func probe() async throws -> String { try await client.probe() }

    func catalog(_ input: String) async throws -> Catalog {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = value.isEmpty ? try account().token : value
        try validate(key)
        // A draft key's server-side routing directory must not replace the
        // current account's selected routes until the person taps Save.
        let candidate = XEMClient()
        let choices = try await candidate.models(key: key)
        try Task.checkCancellation()
        guard !choices.isEmpty else { throw AssistantIssue("该账号没有返回可选的文字对话模型。") }
        guard try !PhoneBridge.containsOpenAIKey(choices.joined(separator: "\n")) else {
            throw AssistantIssue("模型目录存在敏感信息，已停止显示。")
        }
        return Catalog(key: key, client: candidate, models: choices)
    }

    func save(_ choice: String, from catalog: Catalog) throws {
        guard !busy else { throw busyIssue }
        guard catalog.models.contains(choice), XEMClient.isChatModel(choice) else { throw unavailable }
        try validate(catalog.key)
        let previous = try XEMVault.read()
        if previous?.model == choice && previous?.token == catalog.key {
            client = catalog.client
            return
        }
        try XEMVault.save(XEMAccount(token: catalog.key, model: choice, revision: UUID()))
        client = catalog.client
        model = choice
        approval = nil
        clearChat()
    }

    func remove() throws {
        guard !busy else { throw busyIssue }
        try XEMVault.clear()
        client = XEMClient()
        model = ""
        approval = nil
        clearChat()
    }

    func clearChat() { turns = [] }

    // Only compose from the current provider's isolated, in-memory transcript.
    private func safe(_ text: String, limit: Int, account: XEMAccount) throws -> String {
        guard let value = try? ProjectContext.validate(text), !value.isEmpty,
              value.unicodeScalars.count <= limit, !value.contains(account.token),
              value.range(of: #"(?i)\b(?:gh[oprsu]_|github_pat_)[a-z0-9_]{12,}|\bapi[-_]?key["']?\s*[:=]\s*\S{6,}|-----BEGIN .*PRIVATE KEY-----"#,
                          options: .regularExpression) == nil else {
            throw AssistantIssue("请检查文字长度，移除密钥和登录凭据。必要时请清空本窗口对话。")
        }
        guard value.range(of: #"(?i)(sk-[a-z0-9_-]{12,}|gh[oprsu]_[a-z0-9_]{12,}|github_pat_[a-z0-9_]{12,})"#, options: .regularExpression) == nil else {
            throw AssistantIssue("内容疑似含有密钥，已停止发送。")
        }
        return value
    }

    private func answer(_ raw: String, history: [ChatTurn], account: XEMAccount, watch: Bool, spoken: Bool = false) async throws -> ChatTurn {
        guard !requesting, spoken == (voiceOwner != nil) else { throw busyIssue }
        let question = try safe(raw, limit: 600, account: account)
        let context = try history.suffix(6).map { turn in
            try ChatTurn(question: safe(turn.question, limit: 600, account: account),
                         answer: safe(String(turn.answer.unicodeScalars.prefix(1200)), limit: 1200, account: account))
        }
        let outbound = ([question] + context.flatMap { [$0.question, $0.answer] }).joined(separator: "\n")
        guard try !PhoneBridge.containsOpenAIKey(outbound) else { throw AssistantIssue("请移除文字或历史中的密钥。") }
        requesting = true
        defer { requesting = false }
        let value: String
        if watch {
            let task = Task { [client] in
                try Task.checkCancellation()
                return try await client.ask(key: account.token, model: account.model, question: question, history: context)
            }
            watchJob = task
            defer { watchJob = nil }
            value = try await task.value
        } else {
            value = try await client.ask(key: account.token, model: account.model, question: question, history: context, spoken: spoken)
        }
        try Task.checkCancellation()
        guard try !PhoneBridge.containsOpenAIKey(value) else { throw AssistantIssue("回复包含受保护的信息，已拦截。") }
        return ChatTurn(question: question, answer: try safe(value, limit: 1800, account: account))
    }

    func ask(_ text: String) async throws {
        let turn = try await answer(text, history: turns, account: account(), watch: false)
        turns = Array((turns + [turn]).suffix(6))
    }

    // The transport carries only typed XEM fields. Never reuse the OpenAI
    // bridge's cached replies, jobs, health summaries or project selection.
    private struct Header: Decodable { let channel: String }
    private struct Request: Decodable {
        struct Turn: Decodable { let question: String; let answer: String }
        let requestId: UUID
        let action: String
        let model: String?
        let revision: UUID?
        let question: String?
        let history: [Turn]?
    }
    private struct Reply: Encodable {
        let requestId: UUID
        let ok: Bool
        let message: String
        var model = ""
        var revision = ""
        var answer = ""
        var bytes: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    }

    static func accepts(_ bytes: Data) -> Bool {
        bytes.count <= 40_000 && (try? JSONDecoder().decode(Header.self, from: bytes))?.channel == "tizzyq.xem.v1"
    }

    func retireWatch() {
        approval = nil
        watchJob?.cancel()
    }

    func watch(_ bytes: Data, epoch: UUID, active: () -> Bool) async -> Data {
        guard active(), Self.accepts(bytes),
              let request = try? JSONDecoder().decode(Request.self, from: bytes) else { return Data() }
        let id = request.requestId
        do {
            let account = try account()
            let revision = account.revision.uuidString
            if request.action == "status", request.question == nil, request.history?.isEmpty != false {
                approval = (epoch, account.revision)
                return Reply(requestId: id, ok: true, message: "手机已配置。发送将使用第三方 xem 额度。",
                             model: account.model, revision: revision).bytes
            }
            guard request.action == "ask", approval?.epoch == epoch,
                  approval?.revision == account.revision, request.revision == account.revision,
                  request.model == account.model, let question = request.question else {
                throw AssistantIssue("请重新检查 iPhone 上的 xem 配置。")
            }
            let prior = request.history ?? []
            guard prior.count <= 6, prior.allSatisfy({ $0.question.unicodeScalars.count <= 600 && $0.answer.unicodeScalars.count <= 1200 }) else {
                throw AssistantIssue("请清空手表的 xem 对话后重试。")
            }
            guard !consumed.contains(id) else { throw AssistantIssue("这条请求已经接收，未重复发送。") }
            consumed = Array((consumed + [id]).suffix(64))
            let history = prior.map { ChatTurn(question: $0.question, answer: $0.answer) }
            let turn = try await answer(question, history: history, account: account, watch: true)
            guard active(), approval?.epoch == epoch else { return Data() }
            return Reply(requestId: id, ok: true, message: "xem 已回复。", model: account.model,
                         revision: revision, answer: turn.answer).bytes
        } catch {
            guard active() else { return Data() }
            return Reply(requestId: id, ok: false, message: error.localizedDescription).bytes
        }
    }
}

/// Group the catalog for browsing only. Always send the original identifier
/// exactly as listed and never infer a provider endpoint from the label.
private enum XEMFamily: String, CaseIterable {
    case gpt = "GPT", claude = "Claude", deepseek = "DeepSeek"
    case kimi = "Kimi", gemini = "Gemini", other = "其他"

    static func family(_ name: String) -> Self {
        let value = name.lowercased()
        if value.contains("claude") || value.contains("anthropic") { return .claude }
        if value.contains("deepseek") || value.contains("deep-seek") { return .deepseek }
        if value.contains("kimi") || value.contains("moonshot") { return .kimi }
        if value.contains("gemini") { return .gemini }
        if value.contains("gpt") || value.contains("openai") ||
            value.range(of: #"(?:^|[/@:])o[1-9](?:$|[-.])"#, options: .regularExpression) != nil { return .gpt }
        return .other
    }
}

@MainActor
private struct XEMModels: View {
    let models: [String]
    @Binding var selection: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var groups: [XEMFamily: [String]] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = models.filter {
            filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) ||
                XEMFamily.family($0).rawValue.localizedCaseInsensitiveContains(filter)
        }
        return Dictionary(grouping: matches, by: XEMFamily.family)
    }

    var body: some View {
        let grouped = groups
        NavigationStack {
            List {
                ForEach(XEMFamily.allCases, id: \.rawValue) { family in
                    if let items = grouped[family] {
                        Section("\(family.rawValue) · \(items.count)") {
                            ForEach(items, id: \.self) { model in
                                Button {
                                    selection = model
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(model).multilineTextAlignment(.leading)
                                        Spacer()
                                        if selection == model { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay { if grouped.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, prompt: "搜索模型名或分组")
            .navigationTitle("xem 对话模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

@MainActor
struct XEMPanel: View {
    @ObservedObject var bridge: PhoneBridge
    @ObservedObject private var service: XEMService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var configuring: Bool
    @State private var key = ""
    @State private var catalog: XEMService.Catalog?
    @State private var choosing = false
    @State private var selection = ""
    @State private var draft = ""
    @State private var note = ""
    @State private var request: Task<Void, Never>?
    @State private var dictating = false
    @State private var voiceTarget: XEMVoiceTarget?
    @State private var prepareWatch = false
    @State private var deleting = false
    @State private var clearing = false
    @FocusState private var editing: Bool

    init(bridge: PhoneBridge) {
        self.bridge = bridge
        self.service = bridge.xem
        _configuring = State(initialValue: bridge.xem.model.isEmpty)
    }

    private var busy: Bool { request != nil || service.busy }
    private var otherCall: Bool { bridge.watchCalling || bridge.xemWatchCalling }
    private var count: Int { draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        connection
                        ForEach(service.turns) { turn in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(turn.question).font(.headline)
                                Text(turn.answer).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16).modifier(DotGlass(radius: 22)).id(turn.id)
                        }
                        if busy && !bridge.xemWatchCalling { ProgressView("正在处理…") }
                        if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary).id("note") }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: service.turns.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: note) { _, value in
                    if !value.isEmpty { proxy.scrollTo("note", anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !service.model.isEmpty && !configuring { composer }
            }
            .background(DotSky())
            .privacySensitive()
            .opacity(phase == .active ? 1 : 0)
            .navigationTitle("xem API")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空本窗口", systemImage: "trash") { clearing = true }
                        .disabled(busy || (draft.isEmpty && service.turns.isEmpty))
                }
            }
            .confirmationDialog("清空 iPhone 的 xem 临时对话与草稿？", isPresented: $clearing, titleVisibility: .visible) {
                Button("清空对话", role: .destructive) { service.clearChat(); draft = ""; note = "" }
            }
            .sheet(item: $voiceTarget) { target in
                XEMVoiceView(bridge: bridge, target: target)
            }
            .confirmationDialog("准备手表语音", isPresented: $prepareWatch, titleVisibility: .visible) {
                Button("检查并申请语音识别", action: prepareWrist)
                Button("取消", role: .cancel) {}
            } message: {
                Text("检查 iPhone 的普通话离线识别能力。首次使用会申请语音识别权限。本次检查不会开麦或联系第三方。")
            }
            .sheet(isPresented: $dictating) { DotDictation(text: $draft) }
            .sheet(isPresented: $choosing) {
                if let catalog { XEMModels(models: catalog.models, selection: $selection) }
            }
            .onChange(of: otherCall) { _, value in
                if value {
                    dictating = false
                    prepareWatch = false
                    voiceTarget = nil
                }
            }
            .onChange(of: phase) { _, value in if value == .background { stop() } }
            .onDisappear { if !choosing { stop() } }
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Companion(mood: busy ? .focus : .wave, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("ai.xem8k5.top").font(.headline)
                    Text(service.model.isEmpty ? "第三方多模型对话" : service.model).font(.subheadline)
                }
                Spacer()
            }
            if !service.model.isEmpty && !configuring { voiceActions }
            Text("这是第三方服务。请先核对隐私政策和价格。点发送会将问题和此窗口最近最多 6 轮对话交给该站，可能消耗账户额度。不会附加健康数据、项目或 OpenAI 对话。")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                run { note = try await service.probe() }
            } label: {
                Label("检查此 iPhone 的连接 · 无需密钥", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline).frame(minHeight: 40)
            }
            .disabled(busy)
            DisclosureGroup(isExpanded: $configuring) {
                settings.padding(.top, 10)
            } label: {
                Label(service.model.isEmpty ? "设置专用密钥" : "密钥和模型", systemImage: "key")
                    .font(.subheadline.bold())
            }
            .disabled(busy)
            .onChange(of: configuring) { _, show in if !show { forgetDraftKey() } }
        }
        .padding(16).modifier(DotGlass(radius: 24))
    }

    private func prepareWrist() {
        guard phase == .active, !otherCall else { return }
        run {
            try await XEMRecognition.authorize()
            try Task.checkCancellation()
            do { try XEMRecognition.check(allowNetwork: false) }
            catch {
                note = "手表需要在 iPhone 离线识别。\(AssistantIssue.userMessage(error)) 联网识别仅限从 iPhone 发起的语音助手。"
                return
            }
            note = "手机支持普通话离线识别。请保持两端应用在前台，在手表「xem API」点「检查 iPhone」，再点「语音助手」。"
        }
    }

    private var voiceActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                guard phase == .active, !busy, !otherCall else { return }
                editing = false
                voiceTarget = XEMVoiceTarget(model: service.model)
            } label: {
                HStack {
                    Image(systemName: "waveform").font(.title3)
                    Text("语音助手").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .accessibilityHint("先查看传输方式并确认，再用当前模型进行独立的连续语音对话")
            Text("普通话提问，停顿后自动发送。回答由系统朗读，无需另配 OpenAI 密钥。")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                editing = false
                prepareWatch = true
            } label: {
                Label("准备手表语音", systemImage: "applewatch")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 40)
            }
            .accessibilityHint("检查手机上的离线语音识别能力，不录音")
        }
        .disabled(busy || otherCall || phase != .active)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecureField(service.model.isEmpty ? "xem 专用密钥" : "留空可使用已保存的 xem 密钥", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                .onChange(of: key) { _, _ in catalog = nil; selection = "" }
            Text("只使用该站签发的独立密钥。点下方按钮会向该站发送密钥以获取可选模型。保存后密钥仅存于本机钥匙串。手表需通过已解锁的 iPhone 使用。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("验证并读取对话模型") {
                let value = key
                run {
                    let choices = try await service.catalog(value)
                    guard !Task.isCancelled, key == value else { return }
                    catalog = choices
                    selection = choices.models.contains(service.model) ? service.model : ""
                    choosing = true
                }
            }
            .buttonStyle(.bordered).disabled(key.isEmpty && service.model.isEmpty)
            if let catalog {
                Button { choosing = true } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("搜索 \(catalog.models.count) 个对话模型", systemImage: "magnifyingglass")
                        Text(selection.isEmpty ? "尚未选择" : selection).font(.footnote)
                    }
                }
                Text("切换模型或密钥会清空本窗口的临时对话。").font(.caption).foregroundStyle(.secondary)
                Button("保存并开始对话") {
                    do {
                        try service.save(selection, from: catalog)
                        draft = ""
                        note = ""
                        configuring = false
                    } catch { note = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).disabled(selection.isEmpty)
            }
            if !service.model.isEmpty {
                Button("移除 xem 密钥和本机临时对话", role: .destructive) { deleting = true }
                    .confirmationDialog("移除本机的 xem 配置？", isPresented: $deleting, titleVisibility: .visible) {
                        Button("移除", role: .destructive) {
                            do {
                                try service.remove()
                                forgetDraftKey()
                                draft = ""
                                note = "已移除本机配置。"
                            } catch { note = error.localizedDescription }
                        }
                    }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            TextField("输入问题，确认后发送到 xem", text: $draft, axis: .vertical)
                .focused($editing).lineLimit(1...5).disabled(busy)
            HStack {
                Button("听写", systemImage: "mic") { editing = false; dictating = true }
                    .disabled(busy || otherCall)
                Spacer()
                Text("\(count) / 600").font(.caption).monospacedDigit()
                Button("发送到 xem") {
                    editing = false
                    let question = draft
                    run {
                        try await service.ask(question)
                        if !Task.isCancelled { draft = "" }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !(1...600).contains(count))
            }
            Text("仅保留本次运行中的最近 6 轮。离开时会停止等待，已发出的请求仍可能计费。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).modifier(DotGlass(radius: 24)).padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, phase == .active else { return }
        note = ""
        request = Task { @MainActor in
            defer { if !Task.isCancelled { request = nil } }
            do { try await operation() }
            catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
    }

    private func forgetDraftKey() { key = ""; catalog = nil; selection = "" }
    private func stop() {
        request?.cancel()
        request = nil
        choosing = false
        forgetDraftKey()
    }
}
