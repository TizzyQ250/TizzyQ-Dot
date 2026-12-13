import Combine
import Foundation
import SwiftUI
import WatchConnectivity

// AssistantModel owns WCSession activation and its delegate. This panel uses
// reply handlers only. No authentication material crosses the watch link.
@MainActor
final class WatchCloudSession: ObservableObject {
    enum Action: String, Codable { case status, submit, refresh }

    struct Request: Encodable {
        let channel = "tizzyq.codex.v1"
        let action: Action
        let requestId: UUID
        var prompt: String?
        var project: String?
    }

    struct Reply: Decodable {
        let ok: Bool
        let message: String
        let project: String
        let ready: Bool
        let canSubmit: Bool
        let taskId: String?
        let state: String?

        var usable: Bool { ok && ready && (1...80).contains(project.count) }
        var stateLabel: String {
            switch state {
            case "queued": return "排队中"
            case "running": return "执行中"
            case "completed": return "已完成"
            case "failed": return "执行失败"
            default: return "状态待确认"
            }
        }
    }

    @Published private(set) var phone: Reply?
    @Published private(set) var busy: Action?
    @Published private(set) var note = ""
    @Published private(set) var draft = ""
    @Published private(set) var revision = UUID()
    @Published private(set) var review: Request?
    @Published private(set) var receipt: UUID?
    @Published private(set) var acknowledgedTask: String?
    private var unconfirmed: Request?
    private var operation: UUID?
    private var deadline: Task<Void, Never>?
    private let defaults: UserDefaults
    private let receiptKey = "dot.codex.unconfirmed.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Keep only a request UUID across launches. Never persist the prompt,
        // project, task output, credentials, or an instruction to resubmit.
        receipt = defaults.string(forKey: receiptKey).flatMap(UUID.init(uuidString:))
    }

    var clean: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool {
        let prompt = clean
        guard prompt != "-", (1...600).contains(prompt.unicodeScalars.count),
              !prompt.unicodeScalars.contains(where: {
                  ($0.value < 32 && ![9, 10, 13].contains($0.value)) || (127...159).contains($0.value)
              }) else { return false }
        // Catch common credential pastes before they reach the phone.
        let secret = #"(?i)\b(?:sk-|gh[oprsu]_|github_pat_)[a-z0-9_-]{12,}|\bbearer\s+\S{10,}|\b(?:access_token|refresh_token|session[-_]token|authorization|cookie)["']?\s*[:=]\s*\S{6,}|\beyJ[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}|-----BEGIN .*PRIVATE KEY-----"#
        return prompt.range(of: secret, options: .regularExpression) == nil
    }
    var canReview: Bool {
        guard busy == nil, let phone, phone.usable, phone.canSubmit else { return false }
        if receipt == nil { return valid }
        guard let unconfirmed, let alias = unconfirmed.project else { return false }
        return receipt == unconfirmed.requestId && alias.utf8.elementsEqual(phone.project.utf8)
    }

    func edit(_ text: String, revision: UUID) {
        guard revision == self.revision, review == nil, receipt == nil else { return }
        draft = text
    }

    func check() {
        guard busy == nil, review == nil else { return }
        phone = nil
        transmit(Request(action: .status, requestId: UUID()))
    }

    func refresh() {
        guard busy == nil, review == nil, let phone, phone.usable else { return }
        // Refresh always refers to the iPhone's latest task. It does not
        // prove that a watch submission with a missing receipt succeeded.
        transmit(Request(action: .refresh, requestId: receipt ?? UUID(), project: phone.project))
    }

    func prepare() {
        guard canReview, review == nil, let phone else { return }
        revision = UUID()
        review = unconfirmed ?? Request(action: .submit, requestId: UUID(), prompt: clean, project: phone.project)
    }

    func cancelReview() { review = nil }

    func confirm(_ request: Request) {
        guard let snapshot = review, snapshot.requestId == request.requestId,
              canReview, let phone, let alias = snapshot.project,
              alias.utf8.elementsEqual(phone.project.utf8) else { return }
        // Consume confirmation before starting any asynchronous operation.
        review = nil
        transmit(snapshot)
    }

    func clearReceipt() {
        guard busy == nil, let receipt, review == nil else { return }
        removeSaved(receipt)
        self.receipt = nil
        acknowledgedTask = nil
        unconfirmed = nil
        phone = nil
        note = ""
        revision = UUID()
        draft = ""
    }

    private func removeSaved(_ id: UUID) {
        if defaults.string(forKey: receiptKey) == id.uuidString {
            defaults.removeObject(forKey: receiptKey)
        }
    }

    private func transmit(_ request: Request) {
        guard busy == nil else { return }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable, let bytes = try? JSONEncoder().encode(request) else {
            phone = nil
            note = "未发送。请在 iPhone 选中这块表并打开 TizzyQ Dot。"
            return
        }
        let token = UUID()
        operation = token
        busy = request.action
        note = ""
        if request.action == .submit {
            defaults.set(request.requestId.uuidString, forKey: receiptKey)
            receipt = request.requestId
            unconfirmed = request
            draft = ""
            phone = nil
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 45_000_000_000) }
            catch { return }
            self?.finish(token, request, nil)
        }
        WCSession.default.sendMessageData(bytes, replyHandler: { [weak self] bytes in
            Task { @MainActor in self?.finish(token, request, bytes) }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.finish(token, request, nil) }
        })
    }

    private func finish(_ token: UUID, _ request: Request, _ bytes: Data?) {
        guard operation == token else { return }
        deadline?.cancel()
        deadline = nil
        operation = nil
        busy = nil
        guard let bytes, bytes.count <= 64_000, let reply = try? JSONDecoder().decode(Reply.self, from: bytes),
              reply.project.count <= 80, reply.message.count <= 1500,
              (reply.taskId?.count ?? 0) <= 256 else {
            phone = nil
            note = "未收到有效回执。请检查手机连接和两端版本。"
            return
        }
        guard reply.ok else {
            phone = nil
            note = reply.message.isEmpty ? "请在 iPhone 检查中继配置。" : reply.message
            return
        }
        guard request.project?.utf8.elementsEqual(reply.project.utf8) != false else {
            phone = nil
            note = "手机项目已变更，请重新检查。"
            return
        }
        note = reply.message
        if request.action == .submit {
            guard let id = reply.taskId, !id.isEmpty else { return }
            acknowledgedTask = id
            unconfirmed = nil
            removeSaved(request.requestId)
        }
        phone = reply
    }
}

@MainActor
struct WatchCloudView: View {
    @ObservedObject var session: WatchCloudSession
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var inputError: String?
    @State private var askClear = false

    private var active: Bool { phase == .active && !dimmed }
    private var editor: Binding<String> {
        let revision = session.revision
        return Binding(get: { session.draft }, set: { session.edit($0, revision: revision) })
    }

    var body: some View {
        VStack(spacing: 0) { page.id(session.review?.requestId) }
            .onDisappear { session.cancelReview() }
            .onChange(of: active) { _, value in if !value { session.cancelReview() } }
    }

    private var page: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Button {
                        if session.review == nil { close() } else { session.cancelReview() }
                    } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(PadButtonStyle()).frame(width: 40)
                        .accessibilityLabel("返回")
                    Text("Codex 云端").font(.headline).frame(maxWidth: .infinity)
                }
                if let request = session.review {
                    confirmation(request)
                } else {
                    connection
                    if let id = session.receipt {
                        receipt(id)
                    } else {
                        compose
                    }
                }
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder private var connection: some View {
        if let phone = session.phone, !phone.project.isEmpty {
            Text(verbatim: phone.project)
                .foregroundStyle(Style.mint).font(.footnote.bold())
                .fixedSize(horizontal: false, vertical: true)
            if phone.usable {
                Text(phone.canSubmit ? "可提交任务" : "只读模式").foregroundStyle(Style.secondary)
            }
            if let id = phone.taskId, !id.isEmpty {
                Text("手机最近任务 · \(phone.stateLabel)")
                Text(verbatim: id).font(.caption2).foregroundStyle(Style.secondary)
            }
        }
        if let busy = session.busy {
            ProgressView()
            Text(busy == .submit ? "等待任务回执…" : "正在检查…")
        } else {
            if !session.note.isEmpty {
                Text(verbatim: session.note).fixedSize(horizontal: false, vertical: true)
            }
            if session.phone?.usable != true {
                Text("请在 iPhone「云端与账号」配置项目并保持前台。")
                    .foregroundStyle(Style.secondary)
            }
            Button("检查 iPhone") { session.check() }
                .buttonStyle(PadButtonStyle())
            if session.phone?.usable == true, session.phone?.taskId?.isEmpty == false {
                Button("刷新手机任务") { session.refresh() }
                    .buttonStyle(PadButtonStyle())
                    .accessibilityHint("只查手机最近的任务，不提交新任务")
            }
        }
    }

    @ViewBuilder private var compose: some View {
        WatchPromptField(label: "写任务", draft: editor, error: $inputError)
        if !session.clean.isEmpty {
            Text(verbatim: session.clean)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(session.valid ? "\(session.clean.unicodeScalars.count) / 600" : "请移除凭据和特殊控制字符，最多 600 字。")
                .foregroundStyle(session.valid ? Style.secondary : Color.orange)
        }
        Button("核对任务") { session.prepare() }
            .buttonStyle(PadButtonStyle(primary: true))
            .disabled(!session.canReview || !active)
            .opacity(session.canReview ? 1 : 0.45)
        Text("先检查手机，再核对项目和任务。请勿填写密码或密钥。")
            .foregroundStyle(Style.secondary)
    }

    @ViewBuilder private func confirmation(_ request: WatchCloudSession.Request) -> some View {
        Text(session.receipt == nil ? "提交到这个项目？" : "重试同一请求？").font(.headline)
        Text(verbatim: request.project ?? "").foregroundStyle(Style.mint).font(.footnote.bold())
        Text(verbatim: request.prompt ?? "")
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if session.receipt != nil {
            Text("请先核对云端记录。若任务已受理或中继已更换，请勿重试。")
                .foregroundStyle(.orange)
        }
        Text("iPhone 将通过中继把任务交给 Codex Cloud，可能消耗额度或产生费用。")
            .foregroundStyle(.orange)
        Button("返回") { session.cancelReview() }
            .buttonStyle(PadButtonStyle())
        Button(session.receipt == nil ? "确认提交" : "确认同号重试") {
            guard active else { return }
            session.confirm(request)
        }
        .buttonStyle(PadButtonStyle(primary: true))
        .disabled(!active || !session.canReview)
    }

    @ViewBuilder private func receipt(_ id: UUID) -> some View {
        if let task = session.acknowledgedTask {
            Text("已收到任务编号").foregroundStyle(Style.mint)
            Text(verbatim: task).font(.caption2)
        } else if session.busy != .submit {
            Text("提交结果待确认").foregroundStyle(.orange)
            Text("请先到官方 ChatGPT → Codex 核对。手机最近任务可能来自另一块表。")
            Text(verbatim: id.uuidString).font(.caption2).foregroundStyle(Style.secondary)
            if session.canReview {
                Button("核对原请求") { session.prepare() }
                    .buttonStyle(PadButtonStyle())
            }
        }
        if session.busy == nil {
            Button("开始新任务") { askClear = true }
                .buttonStyle(PadButtonStyle())
                .confirmationDialog("已在 Codex 核对？清除本表回执不会取消云端任务。", isPresented: $askClear, titleVisibility: .visible) {
                    Button("已核对，清除回执") { session.clearReceipt() }
                    Button("取消", role: .cancel) {}
                }
        }
    }
}
