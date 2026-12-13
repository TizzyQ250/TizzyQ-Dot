import Foundation
import UIKit

/// Local recognition session for one foreground phone OR one active Watch.
/// A final transcript has no side effects until the originating device confirms
/// that turn is still live. Duplicated submissions return a receipt, never a job.
@MainActor
final class XEMVoiceRelay {
    private weak var bridge: PhoneBridge?
    private let recognition = XEMRecognition()
    private var owner: UUID?
    private var watch: UUID?
    private var revision: UUID?
    private var appleNetwork = false
    private var retired = [UUID]()
    private var lastOp: XEMVoiceOp?
    private var lastSerial = -1
    private var lastResult: XEMVoiceResult?
    private var lastSeen: TimeInterval = 0
    private var began: TimeInterval = 0
    private var previousIdleTimer = false
    private var generation = UUID()
    private var state: XEMVoiceState = .idle
    private var words = ""
    private var response = ""
    private var failure = ""
    private var history = [ChatTurn]()
    private var task: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var active: Bool { owner != nil }

    init(bridge: PhoneBridge) { self.bridge = bridge }

    func exchange(_ frame: XEMVoiceFrame, watchEpoch: UUID?, allowNetwork: Bool = false) -> XEMVoiceResult {
        guard frame.valid else { return .init(frame, .failed, note: XEMVoiceFrame.invalid.message) }
        let same = frame.id == owner && watchEpoch == watch
        if frame.op == .end {
            if same { stop() }
            else if frame.id != owner { retire(frame.id) }
            return .init(frame, .idle)
        }
        guard UIApplication.shared.applicationState == .active, let bridge else {
            if same { stop() }
            return .init(frame, .failed, note: "请保持 iPhone 的 TizzyQ Dot 在前台。")
        }
        if same, lastSerial == frame.serial, lastOp == frame.op, let lastResult { return lastResult }
        if frame.op == .open {
            guard owner == nil, !bridge.live.engaged, !retired.contains(frame.id), let revision = frame.revision else {
                return .init(frame, .failed, note: "通话已结束或另一个语音会话正在使用，请先挂断再试。")
            }
            do {
                let network = watchEpoch == nil && allowNetwork
                try XEMRecognition.check(allowNetwork: network)
                try bridge.xem.reserveVoice(frame.id, model: frame.model, revision: revision, watchEpoch: watchEpoch)
                self.revision = revision
                self.appleNetwork = network
                watch = watchEpoch
                owner = frame.id
                previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
                bridge.setXEMWatchCalling(watchEpoch != nil)
                began = now
                monitor(frame.id)
            } catch {
                retire(frame.id)
                return .init(frame, .failed, note: error.localizedDescription)
            }
        } else {
            guard same, frame.serial == lastSerial + 1 else {
                return .init(frame, .failed, note: "语音助手已结束或手表连接发生变化，请重新接通。")
            }
            guard now - began < 605 else {
                stop()
                return .init(frame, .failed, note: "本次通话已到时间上限。")
            }
            do {
                if state != .failed {
                    switch frame.op {
                    case .listen:
                        guard state == .idle || state == .answered else { throw XEMVoiceFrame.invalid }
                        try listen()
                    case .audio:
                        // A final callback can overtake the last in-flight audio block.
                        guard state == .listening || state == .final else { throw XEMVoiceFrame.invalid }
                        if state == .listening { try recognition.append(frame.pcm) }
                    case .finish:
                        guard state == .listening || state == .final else { throw XEMVoiceFrame.invalid }
                        if state == .listening {
                            state = .finishing
                            recognition.finish()
                        }
                    case .submit:
                        guard state == .final, !words.isEmpty, let revision else { throw XEMVoiceFrame.invalid }
                        submit(frame.id, revision: revision, service: bridge.xem)
                    case .reset: resetTurn()
                    case .poll: break
                    case .open, .end: throw XEMVoiceFrame.invalid
                    }
                }
            } catch { fail(error.localizedDescription) }
        }
        if state == .failed {
            let reason = failure
            stop()
            return .init(frame, .failed, note: reason)
        }
        lastSeen = now
        lastSerial = frame.serial
        lastOp = frame.op
        let result = XEMVoiceResult(frame, state, text: words, answer: response)
        lastResult = result
        return result
    }

    private func listen() throws {
        resetTurn()
        state = .listening
        let token = generation
        try recognition.start(allowNetwork: appleNetwork, update: { [weak self] text, final in
            guard let self, self.generation == token,
                  self.state == .listening || self.state == .finishing else { return }
            self.words = text
            if final { self.state = .final }
        }, failed: { [weak self] note in
            guard let self, self.generation == token else { return }
            self.fail(note)
        })
    }

    private func submit(_ owner: UUID, revision: UUID, service: XEMService) {
        recognition.cancel()
        let token = generation
        let question = words
        let context = history
        state = .thinking
        task = Task { @MainActor [weak self] in
            guard self?.generation == token, !Task.isCancelled else { return }
            guard UIApplication.shared.applicationState == .active else { self?.stop(); return }
            do {
                let turn = try await service.voiceAnswer(question, history: context, owner: owner, revision: revision)
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.history = Array((context + [turn]).suffix(6))
                self.response = turn.answer
                self.state = .answered
                self.task = nil
            } catch {
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.fail(error.localizedDescription)
            }
        }
    }

    private func monitor(_ id: UUID) {
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.owner == id else { return }
                // On the first turn allow time for the microphone permission sheet.
                let grace = self.lastSerial == 0 ? 82.0 : 8.0
                if self.now - self.lastSeen > grace || self.now - self.began >= 605 ||
                    UIApplication.shared.applicationState == .background {
                    self.stop()
                    return
                }
            }
        }
    }

    private func fail(_ note: String) {
        resetTurn()
        failure = note
        state = .failed
    }

    private func retire(_ id: UUID) {
        if !retired.contains(id) { retired = Array((retired + [id]).suffix(64)) }
    }

    private func resetTurn() {
        generation = UUID()
        task?.cancel()
        task = nil
        recognition.cancel()
        words = ""
        response = ""
        failure = ""
        state = .idle
    }

    func stop() {
        guard let owner else { return }
        self.owner = nil
        retire(owner)
        resetTurn()
        history.removeAll()
        lastSerial = -1
        lastOp = nil
        lastResult = nil
        revision = nil
        appleNetwork = false
        watch = nil
        watchdog?.cancel()
        watchdog = nil
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        bridge?.xem.releaseVoice(owner)
        bridge?.setXEMWatchCalling(false)
    }
}
