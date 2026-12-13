import Combine
import Foundation
import SwiftUI
import WatchConnectivity

// An entirely separate in-memory conversation. The iPhone holds the provider
// key and controls endpoint, model, and the configuration revision.
@MainActor
final class WatchXEMSession: ObservableObject {
    struct Turn: Codable {
        let question: String
        let answer: String
    }
    struct Request: Encodable {
        let channel = "tizzyq.xem.v1"
        let requestId = UUID()
        let action: String
        var model: String?
        var revision: String?
        var question: String?
        var history: [Turn]?
    }
    private struct Reply: Decodable {
        let requestId: UUID
        let ok: Bool
        let model, revision, message, answer: String
    }

    @Published private(set) var model = ""
    @Published private(set) var draft = ""
    @Published private(set) var editID = UUID()
    @Published private(set) var history = [Turn]()
    @Published private(set) var review: Request?
    @Published private(set) var busy: String?
    @Published private(set) var note = ""
    private(set) var revision = ""
    private var operation: UUID?
    private var deadline: Task<Void, Never>?

    var clean: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool { (1...600).contains(clean.unicodeScalars.count) && Self.safe(clean) }
    var canReview: Bool { !model.isEmpty && busy == nil && valid }

    private static func safe(_ text: String) -> Bool {
        let credential = #"(?i)\b(?:sk-|gh[oprsu]_|github_pat_)[a-z0-9_-]{12,}|\bbearer\s+\S{10,}|\b(?:api[-_]?key|access_token|refresh_token|session[-_]token|authorization|cookie)["']?\s*[:=]\s*\S{6,}|-----BEGIN .*PRIVATE KEY-----"#
        return text.range(of: credential, options: .regularExpression) == nil
    }

    func edit(_ text: String, id: UUID) {
        guard editID == id, review == nil, busy == nil else { return }
        draft = text
    }

    func check() {
        guard busy == nil, review == nil else { return }
        transmit(Request(action: "status"))
    }

    func prepare() {
        guard canReview, review == nil else { return }
        var request = Request(action: "ask", model: model, revision: revision, question: clean,
                              history: history.suffix(6).map {
            Turn(question: $0.question, answer: String($0.answer.unicodeScalars.prefix(1200)))
        })
        // Review exactly the number of turns the bounded packet can carry.
        while let turns = request.history, !turns.isEmpty,
              ((try? JSONEncoder().encode(request).count) ?? Int.max) > 40_000 {
            request.history = Array(turns.dropFirst())
        }
        editID = UUID()
        review = request
    }

    func cancelReview() { review = nil }

    func confirm(_ id: UUID) {
        guard canReview, let request = review, request.requestId == id,
              request.model == model, request.revision == revision else { return }
        review = nil
        transmit(request)
    }

    func clear() {
        guard busy == nil else { return }
        review = nil
        editID = UUID()
        draft = ""
        note = ""
        history.removeAll()
    }

    private func transmit(_ request: Request) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable, let data = try? JSONEncoder().encode(request),
              data.count <= 40_000 else {
            model = ""
            note = "未发送。请选中这块手表并打开 iPhone 上的 TizzyQ Dot。"
            return
        }
        operation = request.requestId
        busy = request.action
        note = ""
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 55_000_000_000) } catch { return }
            self?.finish(request, nil)
        }
        WCSession.default.sendMessageData(data, replyHandler: { [weak self] bytes in
            Task { @MainActor in self?.finish(request, bytes) }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.finish(request, nil) }
        })
    }

    private func finish(_ request: Request, _ bytes: Data?) {
        guard operation == request.requestId else { return }
        operation = nil
        deadline?.cancel()
        deadline = nil
        busy = nil
        guard let bytes, bytes.count <= 64_000,
              let reply = try? JSONDecoder().decode(Reply.self, from: bytes),
              reply.requestId == request.requestId else {
            model = ""
            note = request.action == "status" ? "请打开手机端并检查两端版本。" : "未收到有效回复，可能已计费。没有自动重发。"
            return
        }
        guard reply.ok, !reply.model.isEmpty, reply.model.utf8.count <= 256,
              Self.safe(reply.model), UUID(uuidString: reply.revision) != nil else {
            model = ""
            note = !reply.ok && !reply.message.isEmpty && reply.message.count <= 600 && Self.safe(reply.message)
                ? reply.message : "请在手机端检查 xem API 配置。"
            return
        }
        if request.action == "status" {
            if revision != reply.revision || (!model.isEmpty && model != reply.model) {
                if !history.isEmpty { note = "手机配置已变更，旧记录已清除。" }
                history.removeAll()
            }
            model = reply.model
            revision = reply.revision
            return
        }
        guard let question = request.question, request.revision == reply.revision,
              request.model?.utf8.elementsEqual(reply.model.utf8) == true,
              !reply.answer.isEmpty, reply.answer.unicodeScalars.count <= 1800, Self.safe(reply.answer) else {
            model = ""
            note = "回复内容或配置异常，已停止显示。请检查手机端，避免重复计费。"
            return
        }
        history.append(Turn(question: question, answer: reply.answer))
        if history.count > 6 { history.removeFirst() }
        draft = ""
        editID = UUID()
    }
}

@MainActor
struct WatchXEMView: View {
    @ObservedObject var session: WatchXEMSession
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var inputError: String?
    @State private var askClear = false
    @State private var older = false
    @State private var followUp = false
    @State private var voiceTarget: XEMVoiceTarget?

    private var input: Binding<String> {
        let id = session.editID
        return Binding(get: { session.draft }, set: { session.edit($0, id: id) })
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    if session.review == nil { close() } else { session.cancelReview() }
                } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(PadButtonStyle()).frame(width: 40).accessibilityLabel("返回")
                Text("xem API").font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                if session.busy == nil && session.review == nil && (!session.history.isEmpty || !session.draft.isEmpty) {
                    Button { askClear = true } label: { Image(systemName: "trash") }
                        .buttonStyle(PadButtonStyle()).frame(width: 40).accessibilityLabel("清空本次对话")
                        .confirmationDialog("清除手表上的 xem 草稿和对话？", isPresented: $askClear, titleVisibility: .visible) {
                            Button("清空", role: .destructive) {
                                session.clear()
                                older = false
                                inputError = nil
                                followUp = false
                            }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    Text("第三方 · ai.xem8k5.top").font(.caption2).foregroundStyle(.orange)
                    if !session.model.isEmpty {
                        Text(verbatim: session.model).font(.footnote.bold()).foregroundStyle(Style.mint)
                    }
                    if let request = session.review {
                        confirmation(request)
                    } else if let busy = session.busy {
                        ProgressView()
                        Text(busy == "ask" ? "等待第三方回复…" : "正在检查 iPhone…")
                    } else {
                        conversation
                    }
                }
                .padding(.horizontal, 4).padding(.bottom, 8)
                .font(.footnote).multilineTextAlignment(.center)
            }
            .id(session.review?.requestId)
        }
        .sheet(item: $voiceTarget) { target in XEMVoiceView(target: target) }
        .onDisappear { session.cancelReview() }
        .onChange(of: phase) { _, next in if next != .active { session.cancelReview() } }
    }

    @ViewBuilder private var conversation: some View {
        if !session.note.isEmpty {
            Text(verbatim: session.note).foregroundStyle(.orange)
        }
        if !session.model.isEmpty {
            Button {
                guard phase == .active, session.busy == nil, session.review == nil else { return }
                voiceTarget = XEMVoiceTarget(model: session.model, revision: session.revision)
            } label: {
                Label("语音助手", systemImage: "waveform")
            }
            .buttonStyle(PadButtonStyle(primary: true))
            .accessibilityHint("确认后使用手表麦克风，由 iPhone 本机识别普通话")
        }
        if !followUp, session.draft.isEmpty, let turn = session.history.last {
            Button("继续提问") { followUp = true }
                .buttonStyle(PadButtonStyle(primary: true))
            Button("检查 iPhone") { session.check() }
                .buttonStyle(PadButtonStyle())
            exchange(turn)
            if session.history.count > 1 {
                Button(older ? "收起" : "较早的对话") { older.toggle() }
                    .buttonStyle(PadButtonStyle())
                if older {
                    ForEach(Array(session.history.dropLast().reversed().enumerated()), id: \.offset) { item in
                        exchange(item.element)
                    }
                }
            }
        } else {
            composer
        }
    }

    @ViewBuilder private var composer: some View {
        if session.model.isEmpty {
            Text("先在手机「xem API」选好模型。要用语音助手，请在手机点「准备手表语音」，再检查 iPhone。")
        }
        Button("检查 iPhone") { session.check() }
            .buttonStyle(PadButtonStyle())
        WatchPromptField(label: "文字提问", draft: input, error: $inputError)
        if !session.clean.isEmpty {
            if session.valid {
                Text(verbatim: session.clean).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("请移除凭据，最多 600 字。").foregroundStyle(.orange)
            }
        }
        Button("核对提问") { session.prepare() }
            .buttonStyle(PadButtonStyle(primary: true))
            .disabled(!session.canReview).opacity(session.canReview ? 1 : 0.45)
        if followUp && session.draft.isEmpty {
            Button("查看回答") { followUp = false }.buttonStyle(PadButtonStyle())
        }
        Text("文字和语音各自保留最近 6 轮，不共享聊天记录或健康数据。")
            .foregroundStyle(Style.secondary)
    }

    @ViewBuilder private func exchange(_ turn: WatchXEMSession.Turn) -> some View {
        Text(verbatim: turn.question).foregroundStyle(Style.lavender)
        Text(verbatim: turn.answer).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func confirmation(_ request: WatchXEMSession.Request) -> some View {
        Text(verbatim: request.question ?? "").fixedSize(horizontal: false, vertical: true)
        if let count = request.history?.count, count > 0 {
            Text("会附上最近 \(count) 轮 xem 对话，较长回答将截短。")
        }
        Text("iPhone 将把内容发给第三方。服务可能收费并保留内容。请勿发送敏感信息。")
            .foregroundStyle(.orange)
        Button("返回修改") { session.cancelReview() }.buttonStyle(PadButtonStyle())
        Button("发送给 xem") {
            guard phase == .active else { return }
            followUp = false
            session.confirm(request.requestId)
        }
        .buttonStyle(PadButtonStyle(primary: true))
        .disabled(phase != .active)
    }
}
