import Foundation
#if os(iOS)
import UIKit
#endif

/// One explicit foreground call at a time. Watch requests never contain credentials.
/// Only the iPhone opens a socket or inserts a user-selected project excerpt.
@MainActor
final class LiveRelay {
    private weak var bridge: PhoneBridge?
    private var socket: LiveSocket?
    private var session: UUID?
    private var fromWatch = false
    private var recent = [UUID]()
    private var serial = 0
    private var turn = 0
    private var lastReply: LiveUpdate?
    private var epoch = 0
    private var lastPlayed = 0
    private var phase = LivePhase.idle
    private var user = ""
    private var reply = ""
    private var output = Data()
    private var done = false
    private var failure = ""
    private var lastPacket: TimeInterval = 0
    private var timeout: Task<Void, Never>?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    #if os(iOS)
    private var wasDisabled = false
    #endif

    var engaged: Bool { session != nil && phase != .failed }
    init(bridge: PhoneBridge) { self.bridge = bridge }

    func exchange(_ frame: LiveFrame, watch: Bool) -> LiveUpdate {
        if frame.op == .end {
            if session == frame.id && fromWatch == watch { stop() }
            remember(frame.id)
            return LiveUpdate(id: frame.id, serial: frame.serial, phase: .idle)
        }
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else {
            if session == frame.id && fromWatch == watch { stop() }
            return .failed(frame, "请在 iPhone 打开 TizzyQ Dot，并保持它在前台。")
        }
        #endif
        guard let bridge else { return .failed(frame, "请重新打开 iPhone 端。") }
        #if os(iOS)
        if (frame.op == .check || frame.op == .open) && bridge.xemVoice.active {
            return .failed(frame, "请先结束 xem 语音助手。")
        }
        #endif
        if frame.op == .check {
            guard frame.serial == 0, frame.pcm.isEmpty else {
                return .failed(frame, "无法识别检查请求，请更新两端。")
            }
            guard session == nil || phase == .failed else {
                return .failed(frame, "手机已有通话，请先挂断。")
            }
            do { _ = try bridge.liveKey() }
            catch { return .failed(frame, AssistantIssue.userMessage(error)) }
            var note = "iPhone 在前台，已配置密钥。接话停顿 \(bridge.silenceMS) 毫秒。"
            #if os(iOS)
            note += bridge.liveModel + (bridge.liveCaptions ? " · 开启我的字幕" : " · 已关我的字幕")
            #endif
            return LiveUpdate(id: frame.id, serial: 0, phase: .idle,
                              usingProject: !bridge.projectText.isEmpty, note: note)
        }

        // The active session keeps one reply. A repeated packet, lost acknowledgement
        // or delayed cut must never consume another reply chunk or advance the VAD.
        if frame.op == .receipt || frame.op == .packet || frame.op == .cut {
            guard session == frame.id, fromWatch == watch else {
                return .failed(frame, "通话已结束，请让 iPhone 端保持在前台。")
            }
            if phase == .failed {
                let result = LiveUpdate.failed(frame, failure)
                stop()
                return result
            }
            if frame.serial == serial, let lastReply {
                if lastReply.epoch == epoch { return lastReply }
                // Playback was interrupted while the reply was in transit.
                return LiveUpdate(id: frame.id, serial: serial, phase: phase, epoch: epoch,
                                  usingProject: !bridge.projectText.isEmpty, user: user,
                                  reply: reply, turn: turn)
            }
            if frame.serial < serial { return .failed(frame, "已忽略旧的通话数据。") }
            if frame.op == .receipt {
                return .failed(frame, "手机没有收到接通请求，请手动重试。")
            }
        }
        if frame.op == .open {
            guard frame.serial == 0, frame.pcm.isEmpty, !recent.contains(frame.id) else {
                return .failed(frame, "本次通话请求已结束，请重新接通。")
            }
            if phase == .failed { stop() }
            guard session == nil else { return .failed(frame, "已有通话，请先挂断。") }
            remember(frame.id)
            let link = LiveSocket()
            session = frame.id
            fromWatch = watch
            serial = 0
            epoch = 0
            turn = 0
            lastReply = nil
            phase = .connecting
            socket = link
            lastPacket = now
            #if os(iOS)
            wasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            bridge.setWatchCalling(watch)
            link.onEvent = { [weak self, weak link] event in
                guard let self, let link, self.socket === link else { return }
                self.receive(event)
            }
            do {
                try link.connect(key: bridge.liveKey(), voice: bridge.voice, style: bridge.style,
                                 speed: bridge.speed, project: bridge.projectText, silenceMS: bridge.silenceMS)
            } catch {
                stop()
                return .failed(frame, AssistantIssue.userMessage(error))
            }
            let id = frame.id
            timeout = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard let self, self.session == id else { return }
                    if self.now - self.lastPacket > 5 { self.stop(); return }
                }
            }
        } else {
            guard frame.serial == serial + 1, frame.playedMS >= 0, frame.playedMS <= 90_000,
                  frame.pcm.count <= 48_000, frame.pcm.count.isMultiple(of: 2) else {
                stop()
                return .failed(frame, "通话数据不同步，请重新连接。")
            }
            serial = frame.serial
            lastPacket = now
            if frame.epoch == epoch {
                lastPlayed = max(lastPlayed, frame.playedMS)
                if frame.drained && done && output.isEmpty {
                    socket?.playbackFinished()
                    done = false
                    phase = .listening
                }
            }
            // A cut issued in thinking may reach us after replyStarted. It still
            // applies to this turn, but not to a new question that arrived meanwhile.
            let sameTurn = frame.turn.map { $0 == turn } ?? (frame.epoch == epoch)
            if frame.op == .cut && sameTurn && (phase == .speaking || phase == .thinking) {
                cut(to: .listening)
            }
            if phase != .connecting && phase != .failed && !frame.pcm.isEmpty {
                socket?.push(frame.pcm)
            }
        }
        if phase == .failed {
            let result = LiveUpdate.failed(frame, failure)
            stop()
            return result
        }
        let chunk = Data(output.prefix(32_640))
        output.removeFirst(chunk.count)
        let result = LiveUpdate(id: frame.id, serial: frame.serial, phase: phase, epoch: epoch,
                          finished: done && output.isEmpty, usingProject: !bridge.projectText.isEmpty,
                          user: user, reply: reply, pcm: chunk, turn: turn)
        if watch { lastReply = result }
        return result
    }

    private func remember(_ id: UUID) {
        if !recent.contains(id) { recent = Array((recent + [id]).suffix(64)) }
    }

    private func flush() {
        epoch += 1
        output = Data()
        lastPlayed = 0
        done = false
        reply = ""
    }

    private func cut(to next: LivePhase) {
        // Use the last device playback acknowledgment, never total received bytes.
        socket?.interrupt(playedMS: lastPlayed)
        guard phase != .failed else { return }
        flush()
        phase = next
    }

    private func receive(_ event: LiveEvent) {
        guard phase != .failed else { return }
        switch event {
        case .ready: phase = .listening
        case .userStarted:
            turn += 1
            cut(to: .hearing)
            user = ""
        case .userStopped: phase = .thinking
        case .userText(let text): user = String(text.unicodeScalars.suffix(900))
        case .replyStarted:
            flush()
            phase = .thinking
        case .audio(let chunk):
            guard output.count + chunk.count <= 2_160_000 else {
                receive(.failed("播放积压过多，请检查配对连接。"))
                return
            }
            phase = .speaking
            output.append(chunk)
        case .replyText(let text): reply = String(text.unicodeScalars.suffix(900))
        case .replyEnded: done = true
        case .failed(let note):
            failure = note
            phase = .failed
            socket?.stop()
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        socket?.onEvent = nil
        socket?.stop()
        socket = nil
        if session != nil {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = wasDisabled
            #endif
            bridge?.setWatchCalling(false)
        }
        session = nil
        lastReply = nil
        phase = .idle
        user = ""
        failure = ""
        flush()
    }
}
