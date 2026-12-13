import Foundation
import WatchConnectivity
import Combine

enum AssistantState: Equatable {
    case idle, sending, speaking, failed(String)
}

@MainActor
private final class PendingReply<Reply> {
    private var receiver: CheckedContinuation<Reply, Error>?
    private var timer: Task<Void, Never>?
    private let id: UUID
    init(_ id: UUID) { self.id = id }
    func wait(on session: WCSession, data: Data, timeout: UInt64 = 7_000_000_000,
              decode: @escaping (Data, UUID) throws -> Reply) async throws -> Reply {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { receiver in
                self.receiver = receiver
                if Task.isCancelled { finish(.failure(CancellationError())); return }
                timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: timeout) } catch { return }
                    self?.finish(.failure(TransportIssue.link))
                }
                session.sendMessageData(data, replyHandler: { [weak self] value in
                    Task { @MainActor in
                        guard let self else { return }
                        do {
                            let result = try decode(value, self.id)
                            self.finish(.success(result))
                        } catch { self.finish(.failure(error)) }
                    }
                }, errorHandler: { [weak self] _ in
                    Task { @MainActor in self?.finish(.failure(TransportIssue.link)) }
                })
            }
        }, onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        })
    }
    private func finish(_ result: Result<Reply, Error>) {
        timer?.cancel()
        timer = nil
        guard let receiver else { return }
        self.receiver = nil
        receiver.resume(with: result)
    }
}

private enum TransportIssue: Error { case link }

@MainActor
final class AssistantModel: NSObject, ObservableObject {
    @Published private(set) var state: AssistantState = .idle
    @Published private(set) var turns: [ChatTurn] = []
    @Published private(set) var isOnline = false
    @Published private(set) var connectionHint = "正在检查配对的 iPhone…"
    @Published private(set) var pendingQuestion = ""
    @Published private(set) var notice: String?
    @Published private(set) var art: Data?
    @Published private(set) var drawing = false
    @Published private(set) var artNote = ""
    private var artID: UUID?
    private var artTask: Task<Void, Never>?
    @Published var autoSpeak: Bool = UserDefaults.standard.bool(forKey: "autoSpeak") {
        didSet {
            UserDefaults.standard.set(autoSpeak, forKey: "autoSpeak")
            if !autoSpeak { stopSpeaking() }
        }
    }
    private let session: WCSession? = WCSession.isSupported() ? WCSession.default : nil
    private let speaker = Speaker()
    private var observations = Set<AnyCancellable>()
    private var profile = ""
    private var label = ""
    private var voice = "system"
    private var memory = 16
    private var realtime = false
    private var task: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var warmup: Task<Void, Never>?
    private var probeID: UUID?
    private var activeID: UUID?
    private var clip: Data?
    private var clipVoice: String?
    private var clipTurn: UUID?
    private var playbackStarted = false

    override init() {
        super.init()
        speaker.$speaking.dropFirst().sink { [weak self] playing in
            guard let self, self.state == .speaking else { return }
            if playing { self.playbackStarted = true }
            else if self.playbackStarted {
                self.playbackStarted = false
                self.state = .idle
            }
        }.store(in: &observations)
        speaker.$errorText.sink { [weak self] error in
            if let error { self?.notice = error }
        }.store(in: &observations)
    }

    func start() {
        guard let session else { connectionHint = "此设备不支持 iPhone 通信。"; return }
        if session.delegate !== self { session.delegate = self }
        if session.activationState == .notActivated { session.activate() }
        warmup?.cancel()
        refresh()
        // A cold launch or watch switch can finish before reachability changes.
        // Bound the foreground retries. Never replay a question or an audio job.
        guard !isOnline, probe == nil else { return }
        warmup = Task { @MainActor [weak self] in
            for delay: UInt64 in [350, 750, 1500, 3000, 4500] {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000) } catch { return }
                guard let self, !self.isOnline, self.probe == nil else { return }
                if delay == 3000 && session.activationState == .notActivated { session.activate() }
                self.refresh()
            }
        }
    }

    func reconnect() {
        cancelProbe()
        start()
    }

    private func cancelProbe() {
        probeID = nil
        probe?.cancel()
        probe = nil
        label = ""
    }

    private func refresh() {
        guard let session else { return }
        guard session.activationState == .activated else {
            cancelProbe()
            isOnline = false
            connectionHint = "正在激活配对服务…"
            return
        }
        guard session.isCompanionAppInstalled else {
            cancelProbe()
            isOnline = false
            connectionHint = "请先在配对的 iPhone 安装并打开 TizzyQ Dot。"
            return
        }
        guard session.isReachable else {
            isOnline = false
            cancelProbe()
            connectionHint = "在 iPhone 的 Watch App 里选中这块表，再打开手机端 TizzyQ Dot。"
            return
        }
        connectionHint = label.isEmpty ? "正在等待 iPhone 确认…" : label
        guard probe == nil, state != .sending else { return }
        let id = UUID()
        probeID = id
        probe = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.probeID == id {
                    self.probe = nil
                    self.probeID = nil
                }
            }
            do {
                let info = try await self.queryStatus()
                try Task.checkCancellation()
                guard self.probeID == id else { return }
                self.configure(info)
            } catch {
                guard !Task.isCancelled, self.probeID == id else { return }
                self.isOnline = false
                self.connectionHint = (error as? AssistantIssue)?.message ?? "iPhone 暂无响应，请打开手机端后点重连。"
            }
        }
    }

    private func configure(_ response: BridgeReply) {
        if !response.profile.isEmpty {
            // 3.4 adds a per-activation suffix. Keep this Watch's own turns
            // when switching back, but never poll an old activation's job.
            let settings = profile.prefix { $0 != "." }
            let next = response.profile.prefix { $0 != "." }
            if !profile.isEmpty && settings != next {
                turns = []
                clearArt()
                clearClip()
                notice = "手机端模型、项目或记忆设置已变化，旧对话已清空。"
            }
            profile = response.profile
        }
        if let depth = response.memory, PromptRules.windows.contains(depth) { memory = depth }
        realtime = response.realtime ?? false
        if voice != response.voice { clearClip() }
        voice = response.voice
        if response.state == .ready {
            isOnline = session?.isReachable == true
            label = response.note
            connectionHint = label
        }
    }

    // The preflight is read-only, so a dropped packet can safely be retried.
    private func queryStatus() async throws -> BridgeReply {
        for attempt in 1...3 {
            do {
                let info = try await request(BridgeRequest(.status))
                guard info.state == .ready, !info.profile.isEmpty else {
                    throw AssistantIssue("请检查 iPhone 上的 TizzyQ Dot 版本。")
                }
                return info
            } catch TransportIssue.link {
                guard attempt < 3 else { throw TransportIssue.link }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 450_000_000)
            }
        }
        throw TransportIssue.link
    }

    private func request(_ packet: BridgeRequest) async throws -> BridgeReply {
        try Task.checkCancellation()
        guard let session, session.activationState == .activated, session.isReachable else {
            throw TransportIssue.link
        }
        let bytes = try PairedWire.encode(packet)
        let pending = PendingReply<BridgeReply>(packet.id)
        return try await pending.wait(on: session, data: bytes,
                                      timeout: packet.operation == .status ? 2_400_000_000 : 7_000_000_000) { data, id in
            let reply = try PairedWire.decode(data, as: BridgeReply.self)
            guard reply.id == id else { throw AssistantIssue("手机和手表响应不匹配，请更新两端。") }
            return reply
        }
    }

    func inviteChatGPTPage() async throws -> String {
        do {
            let result = try await request(BridgeRequest(.chatGPTPage))
            guard result.state == .ready else { throw AssistantIssue(result.note) }
            return result.note
        } catch TransportIssue.link {
            throw AssistantIssue("未收到手机确认。可直接在 iPhone 的「对话历史」点「ChatGPT 网页」。")
        }
    }

    func handoffToDot(_ text: String) async throws -> String {
        do {
            let result = try await request(BridgeRequest(.dotDraft, text: text))
            guard result.state == .ready else { throw AssistantIssue(result.note) }
            return result.note
        } catch TransportIssue.link {
            throw AssistantIssue("没有收到确认。请打开 iPhone 的「原生 Dot」检查草稿。")
        }
    }

    // An on-demand, read-only check. Never requests microphone permission or
    // opens an API session. The timing describes only the paired link.
    func liveCheck() async throws -> String {
        guard let session else { throw AssistantIssue("这台设备不支持 iPhone 通信。") }
        if session.activationState != .activated || !session.isReachable || !session.isCompanionAppInstalled {
            start()
            for _ in 0..<16 {
                if session.activationState == .activated && session.isCompanionAppInstalled && session.isReachable { break }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            guard session.activationState == .activated else { throw AssistantIssue("配对服务尚未激活。请将手表和 iPhone 解锁后重试。") }
            guard session.isCompanionAppInstalled else { throw AssistantIssue("未检测到配套的 iPhone 版本。请检查两端安装来源和签名。") }
            guard session.isReachable else { throw AssistantIssue("请在 iPhone 的 Watch App 选中这块表，开启蓝牙和 Wi-Fi，再打开两端的 TizzyQ Dot。") }
        }
        let start = ProcessInfo.processInfo.systemUptime
        let result = try await exchangeLive(LiveFrame(id: UUID(), op: .check, serial: 0))
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        guard result.phase == .idle else { throw AssistantIssue(result.note) }
        isOnline = session.isReachable
        if label.isEmpty { connectionHint = "iPhone 已响应" }
        let project = result.usingProject ? "项目摘录已启用。" : ""
        return "配对往返 \(elapsed) 毫秒。\(result.note)\(project)未调用 API，未验证额度或麦克风。"
    }

    func exchangeLive(_ frame: LiveFrame) async throws -> LiveUpdate {
        let bytes = try frame.encoded()
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard let session, session.activationState == .activated, session.isReachable else {
                throw AssistantIssue("请在配对的 iPhone 打开 TizzyQ Dot，并保持在前台。")
            }
            let pending = PendingReply<LiveUpdate>(frame.id)
            do {
                // If open was already accepted, fetch its receipt without ever
                // issuing a second open. Audio/cut retries are idempotent by serial.
                let query = frame.op == .open && attempt > 0
                    ? try LiveFrame(id: frame.id, op: .receipt, serial: frame.serial).encoded()
                    : bytes
                let timeout: UInt64 = attempt > 0 || frame.op == .check ? 1_600_000_000 : 850_000_000
                return try await pending.wait(on: session, data: query, timeout: timeout) { bytes, id in
                    let result = try LiveUpdate.decode(bytes)
                    guard result.id == id && result.serial == frame.serial else {
                        throw AssistantIssue("通话数据与本次请求不匹配，请更新两端。")
                    }
                    return result
                }
            } catch TransportIssue.link {
                if attempt == 0 { try await Task.sleep(nanoseconds: 65_000_000) }
            }
        }
        throw AssistantIssue("iPhone 没有响应。请靠近手机，并让两端应用保持在前台。")
    }

    private func operation(_ kind: BridgeOperation, id: UUID, text: String,
                           history: [ChatTurn] = []) async throws -> (ChatTurn?, Data?) {
        var next = BridgeRequest(kind, id: id, text: text, history: history)
        let started = ProcessInfo.processInfo.systemUptime
        let artwork = kind == .image
        var assembly = MediaAssembly(image: artwork)
        var misses = 0
        let initialProfile = profile
        while ProcessInfo.processInfo.systemUptime - started < (artwork ? 230 : 70) {
            try Task.checkCancellation()
            next.profile = initialProfile
            let response: BridgeReply
            do {
                response = try await request(next)
                misses = 0
                if artwork {
                    artNote = assembly.data.isEmpty ? "生成中，请保持 iPhone 端在前台。" : "正在接收手表预览…"
                } else if notice == "连接短暂中断，正在恢复…" { notice = nil }
            } catch TransportIssue.link {
                misses += 1
                guard misses <= (artwork ? 14 : 5) else {
                    throw AssistantIssue(artwork ? "连接中断。请先到 iPhone「画图」检查原图，避免重复计费。" : "连接已中断，请在 iPhone 打开 TizzyQ Dot 后重试。")
                }
                // Poll only. Never replay a possibly accepted paid request.
                next = BridgeRequest(.poll, id: id, offset: assembly.data.count)
                if artwork { artNote = "连接中断，正在查找原来的绘图请求…" }
                else { notice = "连接短暂中断，正在恢复…" }
                try await Task.sleep(nanoseconds: UInt64(min(misses, 3)) * 700_000_000)
                continue
            }
            try Task.checkCancellation()
            guard response.profile == initialProfile, profile == initialProfile else {
                throw AssistantIssue("手表已切换或手机设置已变化，请重新提问。")
            }
            switch response.state {
            case .waiting:
                try await Task.sleep(nanoseconds: artwork ? 1_800_000_000 : (kind == .ask ? 850_000_000 : 600_000_000))
            case .answer:
                guard kind == .ask, let turn = response.turn else { throw AssistantIssue("手机端未返回文字。") }
                return (turn, nil)
            case .systemVoice:
                guard kind == .speech else { throw AssistantIssue("手机端响应不匹配。") }
                return (nil, nil)
            case .image, .audio:
                guard (artwork && response.state == .image) || (kind == .speech && response.state == .audio)
                else { throw AssistantIssue("媒体响应不匹配。") }
                if try assembly.append(response) { return (nil, assembly.data) }
            case .gone, .failed:
                throw AssistantIssue(response.note.isEmpty ? "本次请求已结束。" : response.note)
            case .ready: throw AssistantIssue("请更新手机和手表两端。")
            }
            next = BridgeRequest(.poll, id: id, offset: assembly.data.count)
        }
        throw AssistantIssue(artwork ? "绘图等待超时。请先在 iPhone 查看是否已有结果。" : "等待超时，请打开 iPhone 端后重试。")
    }

    func draw(_ prompt: String) {
        guard !drawing, state != .sending else { return }
        let description = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty, description.count <= 600, description.utf8.count <= 4500 else {
            artNote = "请用 1 至 600 字描述画面。"
            return
        }
        stopSpeaking()
        art = nil
        artNote = "正在联系 iPhone…"
        let id = UUID()
        artID = id
        drawing = true
        artTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.artID == id {
                    self.drawing = false
                    self.artID = nil
                    self.artTask = nil
                }
            }
            do {
                let info = try await self.queryStatus()
                try Task.checkCancellation()
                self.configure(info)
                guard let enabled = info.imageEnabled else { throw AssistantIssue("请先将 iPhone 端更新到 3.4。") }
                guard enabled else { throw AssistantIssue("请先在 iPhone 上设置 OpenAI API 密钥。") }
                let result = try await self.operation(.image, id: id, text: description)
                guard !Task.isCancelled, self.artID == id, let jpeg = result.1 else { return }
                self.art = jpeg
                self.artNote = "原图可在 iPhone「画图」中查看和分享。"
            } catch {
                guard !Task.isCancelled, self.artID == id else { return }
                self.artNote = error is TransportIssue ? "无法连接到 iPhone，请先打开手机端。" : AssistantIssue.userMessage(error)
            }
        }
    }

    func cancelDrawing() {
        guard let id = artID else { return }
        artTask?.cancel()
        artTask = nil
        artID = nil
        drawing = false
        artNote = "已停止等待。已提交的请求仍可能产生费用。"
        Task { [weak self] in _ = try? await self?.request(BridgeRequest(.cancel, id: id)) }
    }

    func clearArt() {
        art = nil
        if !drawing { artNote = "" }
    }

    func send(_ question: String) {
        guard !drawing, state != .sending else { return }
        stopSpeaking()
        pendingQuestion = question
        notice = nil
        do { pendingQuestion = try PromptRules.question(question) }
        catch { state = .failed(AssistantIssue.userMessage(error)); return }
        let q = pendingQuestion
        let id = UUID()
        activeID = id
        state = .sending
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // Recheck provider before sending any previous turns.
                let info = try await self.queryStatus()
                try Task.checkCancellation()
                self.configure(info)
                let result = try await self.operation(.ask, id: id, text: q, history: ChatTurn.context(self.turns, for: q, limit: self.memory))
                guard !Task.isCancelled, self.activeID == id, let turn = result.0 else { return }
                self.clearClip()
                self.turns.append(turn)
                let web = PromptRules.isWeb(turn.question)
                let matching = self.turns.indices.filter { PromptRules.isWeb(self.turns[$0].question) == web }
                if matching.count > self.memory, let first = matching.first { self.turns.remove(at: first) }
                self.pendingQuestion = ""
                self.activeID = nil
                self.state = .idle
                if self.autoSpeak { self.replay() }
            } catch {
                guard !Task.isCancelled, self.activeID == id else { return }
                self.activeID = nil
                self.state = .failed(error is TransportIssue ? "iPhone 没有响应，请打开手机端并重连。" : AssistantIssue.userMessage(error))
            }
        }
    }

    func retry() {
        if case .failed = state, !pendingQuestion.isEmpty { send(pendingQuestion) }
    }

    func cancel() {
        if state == .speaking { stopSpeaking(); return }
        abort()
        pendingQuestion = ""
        notice = nil
        state = .idle
    }

    private func abort() {
        task?.cancel()
        task = nil
        if let id = activeID {
            Task { [weak self] in _ = try? await self?.request(BridgeRequest(.cancel, id: id)) }
        }
        activeID = nil
    }

    private func clearClip() {
        clip = nil
        clipTurn = nil
        clipVoice = nil
    }
    func newConversation() {
        cancel()
        clearClip()
        pendingQuestion = ""
        notice = nil
        turns = []
    }

    func replay() {
        guard !drawing, state != .sending, let turn = turns.last else { return }
        stopSpeaking()
        let limit = realtime && isOnline ? 110 : 260
        notice = turn.answer.count > limit ? "朗读前 \(limit) 字，完整回答见屏幕。" : nil
        state = .speaking
        let text = turn.spokenAnswer.isEmpty ? "请查看屏幕上的来源。" : String(turn.spokenAnswer.prefix(limit))
        if clipTurn == turn.id, clipVoice == voice, let clip {
            speaker.speak(text, audio: clip)
            return
        }
        if voice == "system" || !isOnline {
            if !isOnline && voice != "system" { notice = "手机离线，已切换到系统朗读。" }
            speaker.speak(text)
            return
        }
        let id = UUID()
        activeID = id
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.operation(.speech, id: id, text: text)
                guard !Task.isCancelled, self.activeID == id else { return }
                self.clip = result.1
                self.clipVoice = self.voice
                self.clipTurn = turn.id
                self.activeID = nil
                self.speaker.speak(text, audio: self.clip)
            } catch {
                guard !Task.isCancelled, self.activeID == id else { return }
                self.activeID = nil
                self.notice = "AI 语音未就绪，改用系统朗读。"
                self.speaker.speak(text)
            }
        }
    }

    func stopSpeaking() {
        if state == .speaking {
            abort()
            playbackStarted = false
            speaker.stop()
            state = .idle
        }
    }
}

extension AssistantModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                             replyHandler: @escaping (Data) -> Void) {
        guard session.activationState == .activated, let response = DeviceEcho.answer(messageData) else {
            replyHandler(Data())
            return
        }
        replyHandler(response)
        Task { @MainActor in self.refresh() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if error != nil {
                self.isOnline = false
                self.connectionHint = "配对服务启动失败，请重连。"
            } else { self.refresh() }
        }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.refresh() }
    }
}
