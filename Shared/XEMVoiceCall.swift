import Foundation
import Combine
#if os(watchOS)
import WatchConnectivity
#else
import UIKit
#endif

/// Sequential turns avoid synthesizer feedback. The receiver only starts an
/// inference for a final transcript followed by an explicit .submit packet.
@MainActor
final class XEMVoiceCall: ObservableObject {
    @Published private(set) var phase = XEMVoicePhase.idle
    @Published private(set) var userText = ""
    @Published private(set) var replyText = ""
    @Published private(set) var note = ""
    @Published private(set) var elapsed = 0
    @Published private(set) var level = 0.0
    var canInterrupt: Bool { phase == .speaking || phase == .thinking }
    var canPause: Bool { active != nil && phase != .connecting }
    var preparing: Bool { phase == .connecting && !hasListened }
    private let audio = LiveAudio()
    private let reader = XEMReader()
    private let model: String
    private var revision: UUID?
    private var active: UUID?
    private var worker: Task<Void, Never>?
    private var serial = 0
    private var network = false
    private var hasListened = false
    private var resetPending = false
    private var buffer = Data()
    private var spoken = XEMVoiceBoundary()
    private var lastExchange = 0.0
    private var deadline = 0.0
    private var captureStarted = 0.0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    #if os(watchOS)
    init(model: String, revision: String) {
        self.model = model
        self.revision = UUID(uuidString: revision)
    }
    #else
    private let bridge: PhoneBridge
    init(bridge: PhoneBridge, model: String) { self.bridge = bridge; self.model = model }
    #endif

    func start(allowNetwork: Bool) {
        guard phase == .idle, active == nil else { return }
        let id = UUID()
        active = id
        phase = .connecting
        audio.onFailure = { [weak self] reason in
            if let self, self.active == id { self.end(reason) }
        }
        audio.onMicrophone = { [weak self] packet in
            guard let self, self.active == id, self.phase == .listening || self.phase == .hearing else { return }
            guard self.buffer.count + packet.count <= 96_000 else {
                self.end("语音传输跟不上录音，请靠近 iPhone 后重试。")
                return
            }
            self.buffer.append(packet)
            self.spoken.feed(packet)
            self.level = self.spoken.level
        }
        worker = Task { @MainActor [weak self] in
            guard let self, self.active == id else { return }
            do {
                #if os(iOS)
                guard !self.bridge.anyWatchCall, !PhoneSpeaker.hasActiveOutput else {
                    throw AssistantIssue("请先结束当前语音播放或手表通话。")
                }
                self.revision = try self.bridge.xem.voiceRevision(for: self.model)
                self.network = allowNetwork
                try await XEMRecognition.authorize()
                for _ in 0..<30 where UIApplication.shared.applicationState == .inactive {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                #endif
                try Task.checkCancellation()
                guard self.active == id, self.revision != nil else {
                    throw AssistantIssue("请重新检查 iPhone 的 xem 设置。")
                }
                let opened = try await self.send(.open, id)
                guard opened.state == .idle else { throw XEMVoiceFrame.invalid }
                let started = self.now
                while self.active == id {
                    try Task.checkCancellation()
                    let seconds = Int(self.now - started)
                    if seconds != self.elapsed { self.elapsed = seconds }
                    guard seconds < 600 else { throw AssistantIssue("已满 10 分钟，通话已结束。") }
                    try await self.step(id)
                    try await Task.sleep(nanoseconds: 22_000_000)
                }
            } catch {
                guard self.active == id else { return }
                self.end(AssistantIssue.userMessage(error))
            }
        }
    }

    private func step(_ id: UUID) async throws {
        if resetPending {
            resetPending = false
            _ = try await send(.reset, id)
            return
        }
        switch phase {
        case .connecting:
            if hasListened { try await Task.sleep(nanoseconds: 380_000_000) }
            try Task.checkCancellation()
            spoken = XEMVoiceBoundary()
            buffer.removeAll()
            try await audio.start()
            try Task.checkCancellation()
            _ = try await send(.listen, id)
            hasListened = true
            captureStarted = now
            phase = .listening
            note = ""
        case .listening, .hearing:
            if spoken.limitReached || now - captureStarted > 46 {
                throw AssistantIssue("本轮已到 45 秒，未提交未完成的语音。请分成短句再试。")
            }
            guard !buffer.isEmpty else {
                if now - lastExchange > 1 { _ = try await send(.poll, id) }
                return
            }
            let bytes = Data(buffer.prefix(48_000))
            buffer.removeFirst(bytes.count)
            let event = try await send(.audio, id, pcm: bytes)
            guard !resetPending else { return }
            try update(event)
            if event.state == .final {
                closeMic()
                try await submit(id)
            } else if spoken.canFinish {
                // On a slow Watch link there is generally another packet ready.
                // Freeze capture, drain the tail and only then finish recognition.
                phase = .finishing
                let tail = buffer
                closeMic()
                var offset = 0
                while offset < tail.count {
                    let end = min(tail.count, offset + 48_000)
                    let part = try await send(.audio, id, pcm: tail.subdata(in: offset..<end))
                    guard !resetPending else { return }
                    try update(part)
                    if part.state == .final { try await submit(id); return }
                    offset = end
                }
                deadline = now + 5
                let result = try await send(.finish, id)
                guard !resetPending else { return }
                try update(result)
                if result.state == .final { try await submit(id) }
            }
        case .finishing, .thinking:
            guard now < deadline else {
                throw AssistantIssue(phase == .finishing ? "未收到完整的识别结果，本轮没有发送。" : "模型等待超时，没有自动重发。")
            }
            guard now - lastExchange > (phase == .finishing ? 0.09 : 0.24) else { return }
            let event = try await send(.poll, id)
            guard !resetPending else { return }
            try update(event)
            if event.state == .final { try await submit(id) }
            else if event.state == .answered {
                replyText = event.answer
                phase = .speaking
                // Acknowledge the response, clearing the transient payload on
                // the relay. Poll only for liveness during long spoken replies.
                _ = try await send(.reset, id)
                guard phase == .speaking, !resetPending else { return }
                reader.speak(replyText) { [weak self] error in
                    guard let self, self.active == id, self.phase == .speaking else { return }
                    if let error { self.end(error); return }
                    self.phase = .connecting
                    self.level = 0
                }
            }
        case .paused, .speaking:
            if now - lastExchange > 0.8 { _ = try await send(.poll, id) }
        default: break
        }
    }

    private func update(_ event: XEMVoiceResult) throws {
        if !event.text.isEmpty {
            if phase == .listening { replyText = ""; phase = .hearing }
            if userText != event.text { userText = event.text }
            spoken.observe(event.text)
        }
        if event.state == .final && !event.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) {
            throw AssistantIssue("没有识别到有效内容，本轮未发送。")
        }
    }

    private func submit(_ id: UUID) async throws {
        guard !resetPending, phase != .paused else { return }
        phase = .thinking
        deadline = now + 50
        _ = try await send(.submit, id)
    }

    private func send(_ op: XEMVoiceOp, _ id: UUID, pcm: Data = Data()) async throws -> XEMVoiceResult {
        try Task.checkCancellation()
        guard active == id else { throw CancellationError() }
        if op != .open { serial += 1 }
        let frame = XEMVoiceFrame(id: id, serial: serial, op: op, model: op == .open ? model : "",
                                  revision: op == .open ? revision : nil, pcm: pcm)
        let result: XEMVoiceResult
        #if os(watchOS)
        result = try await exchange(frame)
        #else
        result = bridge.xemVoice.exchange(frame, watchEpoch: nil, allowNetwork: network)
        #endif
        try Task.checkCancellation()
        guard active == id else { throw CancellationError() }
        lastExchange = now
        return try result.checked(for: frame)
    }

    #if os(watchOS)
    private func exchange(_ frame: XEMVoiceFrame) async throws -> XEMVoiceResult {
        let packet = try frame.encoded()
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard WCSession.isSupported(), WCSession.default.activationState == .activated,
                  WCSession.default.isReachable else {
                throw AssistantIssue("请保持配对的 iPhone 在前台打开 TizzyQ Dot。")
            }
            let pending = PendingReply<XEMVoiceResult>(frame.id)
            do {
                return try await pending.wait(on: .default, data: packet, timeout: 1_600_000_000) { bytes, _ in
                    try PairedWire.decode(bytes, as: XEMVoiceResult.self)
                }
            } catch is AssistantIssue { throw XEMVoiceFrame.invalid }
            catch {
                try Task.checkCancellation()
                // Never replay a request to begin a paid generation.
                guard attempt == 0, frame.op != .submit, !resetPending else { break }
                try await Task.sleep(nanoseconds: 70_000_000)
            }
        }
        throw AssistantIssue("与 iPhone 的语音连接已中断。已提交的请求可能计费，未自动重发问题。")
    }
    #endif

    private func closeMic() {
        audio.stop()
        buffer.removeAll()
        level = 0
    }

    func interrupt() {
        guard canInterrupt else { return }
        reset(to: .connecting)
    }

    func togglePause() {
        guard canPause else { return }
        reset(to: phase == .paused ? .connecting : .paused)
    }

    private func reset(to next: XEMVoicePhase) {
        phase = next
        resetPending = true
        closeMic()
        reader.stop()
        note = ""
    }

    func stop() { end(nil) }

    private func end(_ reason: String?) {
        guard let id = active else { return }
        active = nil
        worker?.cancel()
        worker = nil
        closeMic()
        audio.onMicrophone = nil
        audio.onFailure = nil
        reader.stop()
        let frame = XEMVoiceFrame(id: id, serial: serial + 1, op: .end)
        #if os(watchOS)
        if WCSession.isSupported(), WCSession.default.activationState == .activated,
           WCSession.default.isReachable, let bytes = try? frame.encoded() {
            WCSession.default.sendMessageData(bytes, replyHandler: { _ in }, errorHandler: nil)
        }
        #else
        _ = bridge.xemVoice.exchange(frame, watchEpoch: nil)
        #endif
        userText = ""
        replyText = ""
        note = reason ?? ""
        phase = reason == nil ? .ended : .failed
    }
}
