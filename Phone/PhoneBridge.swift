import Foundation
import Combine
import UIKit
import WatchConnectivity

/// WCSession reuses its singleton for every paired Watch. Retire callbacks at
/// delegate entry, before a packet waiting on the main actor can start a job.
private final class WatchEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var token = UUID()
    var current: UUID {
        lock.lock()
        defer { lock.unlock() }
        return token
    }
    func advance() -> UUID {
        lock.lock()
        defer { lock.unlock() }
        token = UUID()
        return token
    }
}

@MainActor
final class PhoneBridge: NSObject, ObservableObject {
    @Published private(set) var model = PromptRules.standardModel
    @Published private(set) var voice = "system"
    @Published private(set) var speechModels = VoiceModels.load()
    var liveModel: String { speechModels.live }
    var ttsModel: String { speechModels.tts }
    var liveCaptions: Bool { speechModels.captions }
    @Published private(set) var hasKey = false
    @Published private(set) var latestImage: Data?
    @Published private(set) var imageBusy = false
    private var imageEpoch = UUID()
    @Published private(set) var style = "轻快"
    @Published private(set) var speed = 1.0
    @Published private(set) var realtime = false
    @Published private(set) var memory = 16
    enum WatchState {
        case checking, switching, unsupported, failed, unpaired, missing, installed, online
    }
    @Published private(set) var watchState: WatchState = .checking
    @Published private(set) var watchCheckedAt: Date?
    var watchReady: Bool { watchState == .installed || watchState == .online }
    var watchStatus: String {
        switch watchState {
        case .checking: return "正在检查 Apple Watch…"
        case .switching: return "正在切换手表…"
        case .unsupported: return "这台设备不支持配对手表"
        case .failed: return "配对服务启动失败，请重试"
        case .unpaired: return "尚未检测到配对手表"
        case .missing: return "在当前手表上未检测到此 App"
        case .installed: return "手表端已安装，请抬腕打开"
        case .online: return "系统显示手表可达"
        }
    }
    @Published private(set) var projectText = ""
    @Published private(set) var watchCalling = false
    @Published private(set) var dotDraft = ""
    @Published private(set) var webInvitation = false
    func dismissWebInvitation() { webInvitation = false }
    func clearDotDraft() { dotDraft = "" }

    /// Tap-to-stage only. Never send mail, invoke the API or replace another task.
    @discardableResult
    func prepareDotDraft(_ raw: String) throws -> String {
        guard let text = DotMail.task(raw), (try? ProjectContext.validate(text)) != nil else {
            throw AssistantIssue("请保留 1 至 600 字任务，移除密钥和敏感信息。")
        }
        guard dotDraft.isEmpty || dotDraft == text else {
            throw AssistantIssue("手机已有待核对任务。请先在「原生 Dot」里处理，再试一次。")
        }
        dotDraft = text
        return "已存到手机的「原生 Dot」，请核对后自行发送。"
    }

    var silenceMS: Int {
        let value = UserDefaults.standard.integer(forKey: "dot.silenceMS")
        return [420, 650, 1000].contains(value) ? value : 650
    }
    lazy var live = LiveRelay(bridge: self)
    func setWatchCalling(_ value: Bool) { watchCalling = value }
    func endWatchCall() { if watchCalling { live.stop() } }

    func liveKey() throws -> String {
        guard let key = try PhoneVault.load() else { throw AssistantIssue("请在 iPhone 设置 OpenAI API 密钥。") }
        return try openAIKey(key)
    }

    func setProject(_ text: String) throws {
        let next = try ProjectContext.validate(text)
        guard next != projectText else { return }
        projectText = next
        apply(reset: true)
    }

    private let defaults = UserDefaults.standard
    private let session: WCSession? = WCSession.isSupported() ? WCSession.default : nil
    private nonisolated let watchEpoch = WatchEpoch()
    private var activeWatch: UUID?
    private var profile = ""
    // Settings and transport revisions are independent. Changing Watch never
    // invalidates an in-flight local iPhone chat or the other Watch's own history.
    private var watchProfile: String { profile + "." + (activeWatch?.uuidString ?? "") }
    private var jobs: [UUID: Job] = [:]

    // Keeping a short-lived result lets the watch poll after a temporary
    // disconnect. Only an explicit .ask, .image or .speech can start a billable job.
    private final class Job {
        let created = ProcessInfo.processInfo.systemUptime
        var response: BridgeReply
        let isImage: Bool
        var isSpeech = false
        var clip: Data?
        var lifetime: TimeInterval { isImage ? 245 : 120 }
        var task: Task<Void, Never>?
        var background: UIBackgroundTaskIdentifier = .invalid
        init(id: UUID, isImage: Bool) { self.isImage = isImage; response = BridgeReply(id, .waiting) }
    }

    #if os(iOS)
    let codex = CodexRelay()
    let xem = XEMService()
    lazy var xemVoice = XEMVoiceRelay(bridge: self)
    @Published private(set) var xemWatchCalling = false
    func setXEMWatchCalling(_ value: Bool) { xemWatchCalling = value }
    var anyWatchCall: Bool { watchCalling || xemWatchCalling }
    func endXEMWatchCall() { if xemWatchCalling { xemVoice.stop() } }

    // Only a local equality/containment check crosses providers. Never expose
    // the OpenAI credential to a third-party client or request builder.
    static func containsOpenAIKey(_ value: String) throws -> Bool {
        guard let key = try PhoneVault.load(), !key.isEmpty else { return false }
        return value.contains(key)
    }

    private var backgroundObserver: AnyCancellable?
    #endif

    override init() {
        super.init()
        #if os(iOS)
        backgroundObserver = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.live.stop(); self?.xemVoice.stop() }
            }
        #endif
        // A selected excerpt is RAM-only. A fresh phone process must also
        // invalidate any Watch turns that referenced the previous excerpt.
        profile = defaults.bool(forKey: "dotUsingExcerpt") ? UUID().uuidString :
            (defaults.string(forKey: "dotGPTProfile") ?? UUID().uuidString)
        defaults.removeObject(forKey: "dotUsingExcerpt")
        defaults.set(profile, forKey: "dotGPTProfile")
        hasKey = (try? PhoneVault.load()) != nil
        let window = defaults.integer(forKey: "memory")
        if PromptRules.windows.contains(window) { memory = window }
        if let saved = defaults.string(forKey: "style"), PromptRules.styles.contains(saved) { style = saved }
        let storedSpeed = defaults.double(forKey: "speed")
        if (0.75...1.5).contains(storedSpeed) { speed = storedSpeed }
        if let stored = defaults.string(forKey: "modelName"), ModelCatalog.isChatModel(stored) { model = stored }
        if let saved = defaults.string(forKey: "voice"), PromptRules.acceptsVoice(saved) { voice = saved }
        realtime = voice != "system" && defaults.bool(forKey: "realtime")
    }

    func start() {
        hasKey = (try? PhoneVault.load()) != nil
        #if os(iOS)
        codex.restoreIfNeeded()
        xem.restoreIfNeeded()
        #endif
        guard let session else { watchState = .unsupported; return }
        if session.delegate !== self { session.delegate = self }
        if session.activationState == .notActivated { session.activate() }
        refresh()
    }

    private func openAIKey(_ key: String, newlyEntered: Bool = false) throws -> String {
        #if os(iOS)
        if newlyEntered, try XEMService.containsKey(key) {
            throw AssistantIssue("请分别使用 OpenAI 与 xem 的专用密钥。")
        }
        #endif
        guard !key.lowercased().hasPrefix("sk-ant-"), (16...1024).contains(key.utf8.count),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AssistantIssue("请使用 OpenAI 的个人 API 密钥，不要填入其他服务的密钥。")
        }
        return key
    }

    private func catalogClient(newKey: String) throws -> PhoneCloud {
        let draft = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = try openAIKey(draft.isEmpty ? (try PhoneVault.load() ?? "") : draft, newlyEntered: !draft.isEmpty)
        return PhoneCloud(key: key, model: model)
    }

    func listModels(newKey: String) async throws -> [String] {
        try await catalogClient(newKey: newKey).listModels()
    }

    #if os(iOS)
    func checkVoiceModels(newKey: String) async throws -> Set<String> {
        try await catalogClient(newKey: newKey).voiceModels()
    }
    #endif

    func save(model: String, voice: String, newKey: String,
              style: String = "轻快", speed: Double = 1, memory: Int = 16, realtime: Bool = false,
              speechModels requested: VoiceModels? = nil) throws {
        let options = requested ?? speechModels
        guard options.valid else { throw AssistantIssue("请重新选择通话和朗读模型。") }
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PromptRules.windows.contains(memory), PromptRules.styles.contains(style),
              speed.isFinite, (0.75...1.5).contains(speed) else { throw AssistantIssue("请检查记忆与朗读设置。") }
        let nextVoice = voice
        let useRealtime = nextVoice != "system" && realtime
        guard PromptRules.acceptsVoice(nextVoice),
              !useRealtime || RealtimeVoice.voices.contains(nextVoice) || PromptRules.isCustomVoice(nextVoice)
        else { throw AssistantIssue("请选择引擎支持的音色，或填写已获授权的 voice_ 音色 ID。") }
        guard useRealtime || nextVoice == "system" || options.permitsTTS(nextVoice) else {
            throw AssistantIssue("此朗读模型不支持该声音，请改选 Coral 或更换朗读模型。")
        }
        let name = try PromptRules.model(model)
        guard ModelCatalog.isChatModel(name) else { throw AssistantIssue("请选择有效的 GPT 对话模型。") }
        if !key.isEmpty { try PhoneVault.save(openAIKey(key, newlyEntered: true)) }
        guard let value = try PhoneVault.load() else { throw AssistantIssue("请填写 OpenAI API 密钥。") }
        _ = try openAIKey(value)
        let reset = self.model != name || self.memory != memory || !key.isEmpty
        self.model = name
        if !key.isEmpty { clearImage(); projectText = "" }
        if self.voice != nextVoice || self.style != style || self.speed != speed ||
           self.realtime != useRealtime || self.speechModels != options {
            defaults.set(UUID().uuidString, forKey: "voiceRevision")
            for id in jobs.filter({ $0.value.isSpeech }).keys { discard(id) }
        }
        // Both the phone and the watch use this snapshot for the next connection or readout.
        options.save(to: defaults)
        self.speechModels = options
        self.memory = memory
        self.voice = nextVoice
        self.style = style
        self.speed = speed
        self.realtime = useRealtime
        hasKey = (try? PhoneVault.load()) != nil
        apply(reset: reset)
    }

    func forgetKey() throws {
        try PhoneVault.clear()
        hasKey = false
        projectText = ""
        voice = "system"
        realtime = false
        clearImage()
        apply(reset: true)
    }

    private func apply(reset: Bool) {
        live.stop()
        if reset {
            defaults.set(!projectText.isEmpty, forKey: "dotUsingExcerpt")
            for id in Array(jobs.keys) { discard(id) }
            profile = UUID().uuidString
            defaults.set(profile, forKey: "dotGPTProfile")
        }
        defaults.set(model, forKey: "modelName")
        defaults.set(style, forKey: "style")
        defaults.set(memory, forKey: "memory")
        defaults.set(speed, forKey: "speed")
        defaults.set(realtime, forKey: "realtime")
        defaults.set(voice, forKey: "voice")
        refresh()
    }

    // Use a short local cache identifier for approved custom voices.
    private var pairedVoice: String {
        if voice == "system" { return voice }
        let tag = PromptRules.isCustomVoice(voice) ? "custom" : voice
        return tag + "-" + (defaults.string(forKey: "voiceRevision") ?? "1")
    }

    private var support: String {
        return hasKey ? "iPhone · OpenAI · \(model)" + (projectText.isEmpty ? "" : " · 项目已启用") : "请先在 iPhone 配置 API 密钥。"
    }

    @Published private(set) var linkTesting = false
    @Published private(set) var linkReport = ""
    private var echoTask: Task<Void, Never>?
    private var echoID: UUID?

    private func finishEcho(_ id: UUID, _ note: String) {
        guard echoID == id else { return }
        echoID = nil
        echoTask?.cancel()
        echoTask = nil
        linkTesting = false
        linkReport = note
    }

    func testWatch() {
        guard !linkTesting else { return }
        start()
        guard let session else { linkReport = watchStatus; return }
        let id = UUID()
        echoID = id
        linkTesting = true
        linkReport = "请保持手表 App 在前台，正在等待响应…"
        echoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<16 {
                guard self.echoID == id else { return }
                self.refresh()
                if self.watchState == .online { break }
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            }
            guard self.echoID == id else { return }
            self.refresh()
            guard self.watchState == .online, let epoch = self.activeWatch,
                  epoch == self.watchEpoch.current,
                  let packet = try? PairedWire.encode(DeviceEcho(kind: .challenge, nonce: id, version: DeviceEcho.release)) else {
                self.finishEcho(id, self.watchStatus + "。请在 Watch App 核对当前手表并打开两端应用。")
                return
            }
            let start = ProcessInfo.processInfo.systemUptime
            session.sendMessageData(packet, replyHandler: { [weak self] data in
                Task { @MainActor in
                    guard let self, self.echoID == id else { return }
                    guard epoch == self.watchEpoch.current, epoch == self.activeWatch,
                          session.activationState == .activated, session.isPaired,
                          session.isWatchAppInstalled, session.isReachable else {
                        self.finishEcho(id, "手表连接已改变，请重新检查。")
                        return
                    }
                    guard let version = DeviceEcho.verify(data, nonce: id) else {
                        self.finishEcho(id, "未收到匹配的回执。请将手机和手表更新到同一版本。")
                        return
                    }
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    let note = version == DeviceEcho.release ? "" : " · 两端版本不同，请同步更新"
                    self.finishEcho(id, "双向已验证 · \(elapsed) 毫秒 · 手表 \(version)" + note)
                }
            }, errorHandler: { [weak self] _ in
                Task { @MainActor in self?.finishEcho(id, "手表未应答。请保持两端 App 在前台，确认手表已更新。") }
            })
            do { try await Task.sleep(nanoseconds: 3_500_000_000) } catch { return }
            self.finishEcho(id, "手表回复超时。请打开手表端 3.5 或更新版本，再点手表首页的 iPhone 状态。")
        }
    }

    private func retireWatch() {
        webInvitation = false
        if let id = echoID { finishEcho(id, "手表已切换，请重新验证当前手表。") }
        else { linkReport = "" }
        #if os(iOS)
        codex.retireWatch()
        endXEMWatchCall()
        xem.retireWatch()
        #endif
        activeWatch = nil
        watchCheckedAt = nil
        watchState = .switching
        endWatchCall()
        for id in Array(jobs.keys) { discard(id) }
        // Staged drafts and completed originals live only on the phone. They
        // are never included in the new Watch's status or application context.
    }

    private func refresh() {
        guard let session else { return }
        guard session.activationState == .activated else {
            if activeWatch != nil { retireWatch() }
            if session.activationState == .inactive { watchState = .switching }
            else if watchState != .switching { watchState = .checking }
            return
        }
        guard session.isPaired && session.isWatchAppInstalled else {
            if activeWatch != nil {
                _ = watchEpoch.advance()
                retireWatch()
            }
            watchState = session.isPaired ? .missing : .unpaired
            watchCheckedAt = Date()
            return
        }
        let epoch = watchEpoch.current
        if let activeWatch, activeWatch != epoch { retireWatch() }
        activeWatch = epoch
        if watchState == .online && !session.isReachable {
            #if os(iOS)
            endXEMWatchCall()
            #endif
            if let id = echoID { finishEcho(id, "连接中断，请抬腕打开应用后重试。") }
            else { linkReport = "" }
        }
        watchState = session.isReachable ? .online : .installed
        watchCheckedAt = Date()
        let metadata = ["profile": watchProfile, "voice": pairedVoice, "label": support]
        if (session.applicationContext as? [String: String]) != metadata {
            try? session.updateApplicationContext(metadata)
        }
    }

    private func cloud() throws -> PhoneCloud {
        guard let key = try PhoneVault.load() else { throw AssistantIssue("请在 iPhone 设置 OpenAI API 密钥。") }
        return PhoneCloud(key: try openAIKey(key), model: model)
    }

    func askTurn(_ question: String, history: [ChatTurn], useProject: Bool = true) async throws -> ChatTurn {
        let q = try PromptRules.question(question)
        do {
            let context = ChatTurn.context(history, for: q, limit: memory)
            let activeProfile = profile
            let excerpt = useProject && !PromptRules.isWeb(q) ? projectText : ""
            let turn = try await cloud().ask(q, history: context, project: excerpt)
            guard activeProfile == profile else { throw AssistantIssue("项目或模型已更改，请重新提问。") }
            return turn
        } catch is CancellationError { throw CancellationError() }
        catch { throw AssistantIssue(AssistantIssue.userMessage(error)) }
    }

    func audio(for text: String) async throws -> Data? {
        guard voice != "system" else { return nil }
        do { return try await cloud().speech(text, voice: voice, style: style, speed: speed, realtime: realtime) }
        catch is CancellationError { throw CancellationError() }
        catch { throw AssistantIssue(AssistantIssue.userMessage(error)) }
    }

    // Keep only the latest original in this phone process. No conversation,
    // voice transcript history, health data or photos are attached to a request.
    func generateImage(_ prompt: String, model: String, quality: String, size: String) async throws -> Data {
        try Task.checkCancellation()
        guard !imageBusy else { throw AssistantIssue("已有一张图片正在生成，请等待完成。") }
        guard let stored = try PhoneVault.load() else { throw AssistantIssue("请先在手机设置 OpenAI API 密钥。") }
        let service = ImageService(key: try openAIKey(stored))
        let epoch = imageEpoch
        imageBusy = true
        defer { imageBusy = false }
        do {
            let data = try await service.generate(prompt, model: model, quality: quality, size: size)
            try Task.checkCancellation()
            guard imageEpoch == epoch else { throw AssistantIssue("图片已清除。") }
            latestImage = data
            return data
        } catch is CancellationError { throw CancellationError() }
        catch { throw AssistantIssue(AssistantIssue.userMessage(error)) }
    }

    func clearImage() {
        imageEpoch = UUID()
        latestImage = nil
        for id in Array(jobs.keys) where jobs[id]?.isImage == true { discard(id) }
    }

    private func discard(_ id: UUID) {
        guard let job = jobs.removeValue(forKey: id) else { return }
        job.task?.cancel()
        endBackground(job)
    }

    private func endBackground(_ job: Job) {
        if job.background != .invalid {
            UIApplication.shared.endBackgroundTask(job.background)
            job.background = .invalid
        }
    }

    private func route(_ request: BridgeRequest) -> BridgeReply {
        let id = request.id
        for (key, job) in Array(jobs) where ProcessInfo.processInfo.systemUptime - job.created > job.lifetime {
            discard(key)
        }
        // Only an invitation. No URL, message, cookie, key or automatic navigation.
        if request.operation == .chatGPTPage {
            guard request.text.isEmpty, request.history.isEmpty, request.profile.isEmpty, request.offset == 0 else {
                return BridgeReply(id, .failed, note: "网页接续不接受链接或聊天内容。")
            }
            webInvitation = true
            return BridgeReply(id, .ready, note: "已通知手机。请在 iPhone 的 TizzyQ Dot 首页轻点「ChatGPT 网页」。")
        }
        // An explicit handoff only stages user-entered text on the paired phone.
        // No API key, project data, other history, model call or outgoing email.
        if request.operation == .dotDraft {
            #if os(iOS)
            guard UIApplication.shared.applicationState == .active else {
                return BridgeReply(id, .failed, note: "请在 iPhone 打开 TizzyQ Dot 后再传送。")
            }
            #endif
            guard request.history.isEmpty, request.offset == 0 else {
                return BridgeReply(id, .failed, note: "仅支持一条任务，不附带对话历史。")
            }
            do {
                return BridgeReply(id, .ready, note: try prepareDotDraft(request.text))
            } catch {
                return BridgeReply(id, .failed, note: AssistantIssue.userMessage(error))
            }
        }
        if request.operation == .status { return BridgeReply(id, .ready, note: support) }
        if request.operation == .cancel { discard(id); return BridgeReply(id, .gone) }
        guard request.profile == watchProfile else { return BridgeReply(id, .failed, note: "手表已切换或设置已更新，请重新提问。") }
        if let job = jobs[id] {
            if let data = job.clip { return .binary(id, data, offset: request.offset, image: job.isImage) }
            return job.response
        }
        guard request.operation != .poll else {
            return BridgeReply(id, .gone, note: "本次请求已过期，请在手机打开应用后重试。")
        }
        if request.operation == .speech && voice == "system" {
            return BridgeReply(id, .systemVoice)
        }
        guard request.history.count <= 32, request.text.count <= 600, request.offset == 0,
              request.operation == .ask || request.history.isEmpty else {
            return BridgeReply(id, .failed, note: "请求格式不正确。")
        }
        if jobs.values.filter({ $0.response.state == .waiting }).count >= 2 {
            return BridgeReply(id, .failed, note: "已有请求在处理，请稍后再试。")
        }
        while jobs.count >= 6, let oldest = jobs.filter({ $0.value.response.state != .waiting }).min(by: { $0.value.created < $1.value.created })?.key {
            discard(oldest)
        }
        let job = Job(id: id, isImage: request.operation == .image)
        job.isSpeech = request.operation == .speech
        jobs[id] = job
        job.background = UIApplication.shared.beginBackgroundTask(withName: "TizzyQ Dot 回答") { [weak self, weak job] in
            Task { @MainActor in
                guard let self, let job, job.response.state == .waiting else { return }
                job.task?.cancel()
                job.response = BridgeReply(id, .failed, note: "手机后台时间不足，请打开 iPhone 端后重试。")
                self.endBackground(job)
            }
        }
        job.task = Task { [weak self, weak job] in
            guard let self, let job else { return }
            defer { self.endBackground(job) }
            do {
                try Task.checkCancellation()
                if job.isImage {
                    // One explicit Watch confirmation means one fixed-size, low quality generation.
                    let original = try await self.generateImage(request.text, model: ImageService.models[0],
                                                               quality: "low", size: "1024x1024")
                    try Task.checkCancellation()
                    let preview = try await WatchThumbnail.make(original)
                    try Task.checkCancellation()
                    job.clip = preview
                    job.response = BridgeReply(id, .image)
                } else if request.operation == .ask {
                    let turn = try await self.askTurn(request.text, history: request.history)
                    try Task.checkCancellation()
                    job.response = BridgeReply(id, .answer, turn: turn)
                } else if let data = try await self.audio(for: request.text) {
                    try Task.checkCancellation()
                    job.clip = data
                    job.response = BridgeReply(id, .audio)
                } else { job.response = BridgeReply(id, .systemVoice) }
            } catch {
                if !Task.isCancelled {
                    job.response = BridgeReply(id, .failed, note: AssistantIssue.userMessage(error))
                }
            }
        }
        let ttl = UInt64(job.lifetime * 1_000_000_000)
        Task { [weak self, weak job] in
            try? await Task.sleep(nanoseconds: ttl)
            if let self, let job, self.jobs[id] === job { self.discard(id) }
        }
        return job.response
    }

    private func respond(to data: Data) -> Data {
        if let frame = try? LiveFrame.decode(data) {
            let update = live.exchange(frame, watch: true)
            do { return try update.encoded() }
            catch { endWatchCall(); return Data() }
        }
        var id = UUID()
        do {
            let request = try PairedWire.decode(data, as: BridgeRequest.self)
            id = request.id
            var reply = route(request)
            reply.voice = pairedVoice
            reply.memory = memory
            reply.realtime = realtime
            reply.imageEnabled = hasKey
            reply.profile = watchProfile
            return try PairedWire.encode(reply)
        } catch {
            return (try? PairedWire.encode(BridgeReply(id, .failed, note: "配对消息异常。"))) ?? Data()
        }
    }
}

extension PhoneBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let epoch = watchEpoch.current
        Task { @MainActor in
            guard epoch == self.watchEpoch.current else { return }
            if error != nil {
                self.retireWatch()
                self.watchState = .failed
            } else { self.refresh() }
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        let epoch = watchEpoch.advance()
        Task { @MainActor in
            guard epoch == self.watchEpoch.current else { return }
            self.retireWatch()
        }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        let epoch = watchEpoch.advance()
        Task { @MainActor in
            guard epoch == self.watchEpoch.current else { return }
            // A foreground refresh may already have activated the replacement.
            if self.activeWatch != epoch { self.retireWatch() }
            if session.activationState == .activated { self.refresh() }
            else { session.activate() }
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                             replyHandler: @escaping (Data) -> Void) {
        let epoch = watchEpoch.current
        guard session.activationState == .activated else { replyHandler(Data()); return }
        Task { @MainActor in
            guard epoch == self.watchEpoch.current,
                  session.activationState == .activated,
                  session.isPaired, session.isWatchAppInstalled else {
                replyHandler(Data())
                return
            }
            // On a background launch, a request can arrive before the UI or
            // before the activation callback has run on the main actor.
            if self.activeWatch != epoch { self.refresh() }
            guard self.activeWatch == epoch else { replyHandler(Data()); return }
            #if os(iOS)
            if XEMVoiceFrame.accepts(messageData) {
                guard session.isReachable, let frame = try? XEMVoiceFrame.decode(messageData) else {
                    replyHandler(Data())
                    return
                }
                let result = self.xemVoice.exchange(frame, watchEpoch: epoch)
                replyHandler(epoch == self.watchEpoch.current ? ((try? PairedWire.encode(result)) ?? Data()) : Data())
                return
            }
            if messageData.first == 0x7b {
                let active = {
                    self.watchEpoch.current == epoch && self.activeWatch == epoch &&
                        session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
                }
                let response: Data
                if XEMService.accepts(messageData) {
                    response = await self.xem.watch(messageData, epoch: epoch, active: active)
                } else {
                    response = await self.codex.watch(messageData, epoch: epoch, active: active)
                }
                replyHandler(active() ? response : Data())
                return
            }
            #endif
            let reply = self.respond(to: messageData)
            replyHandler(epoch == self.watchEpoch.current ? reply : Data())
        }
    }
}
