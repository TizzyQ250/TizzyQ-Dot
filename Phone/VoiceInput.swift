import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

/// Live transcripts stay in the sheet until the user chooses where to put them.
@MainActor
final class VoiceInput: ObservableObject {
    enum Stage { case idle, preparing, capturing, finishing }
    @Published private(set) var stage: Stage = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var issue: String?
    @Published private(set) var needsSettings = false
    var recording: Bool { stage != .idle }

    private var current: UUID?
    private var permissions: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var capture: DictationCapture?
    private let notifications = DictationNotifications()
    private var reachedLimit = false

    func start(allowNetwork: Bool = false) {
        guard current == nil else { return }
        transcript = ""
        issue = nil
        needsSettings = false
        reachedLimit = false
        guard UIApplication.shared.applicationState == .active else {
            issue = "请在前台打开 TizzyQ Dot 后再听写。"
            return
        }
        let id = UUID()
        current = id
        stage = .preparing
        observe(UIApplication.didEnterBackgroundNotification, id: id)
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 90_000_000_000) } catch { return }
            self?.stop(id, message: "听写准备超时。请再次检查系统权限和麦克风。")
        }
        permissions = Task { @MainActor [weak self] in
            let allowed = await Self.speechAllowed()
            guard !Task.isCancelled, self?.current == id else { return }
            guard allowed else {
                self?.needsSettings = true
                let restricted = SFSpeechRecognizer.authorizationStatus() == .restricted
                self?.stop(id, message: restricted
                    ? "系统限制了语音识别，请检查屏幕使用时间或设备管理设置。"
                    : "请在系统「设置 → 隐私与安全性 → 语音识别」允许 TizzyQ Dot。")
                return
            }
            // Wait for the first system sheet to close before presenting the next.
            guard await Self.foreground(), self?.current == id else {
                self?.stop(id, message: "请回到前台后重新开始听写。")
                return
            }
            let microphone = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, self?.current == id else { return }
            guard microphone else {
                self?.needsSettings = true
                self?.stop(id, message: "请在系统「设置 → 隐私与安全性 → 麦克风」允许 TizzyQ Dot。")
                return
            }
            guard await Self.foreground(), self?.current == id else {
                self?.stop(id, message: "请回到前台后重新开始听写。")
                return
            }
            await self?.begin(id, allowNetwork: allowNetwork)
        }
    }

    /// Release the microphone immediately. Keep the recognizer alive only long
    /// enough to return the last words it has already accepted.
    func finish() {
        guard let id = current, stage != .finishing else { return }
        guard stage == .capturing, let capture else { stop(id, message: nil); return }
        stage = .finishing
        timeout?.cancel()
        capture.finishAudio()
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
            guard let self, self.current == id else { return }
            self.stop(id, message: self.transcript.isEmpty
                ? "没有收到听写结果。请检查麦克风和识别方式，或直接输入。"
                : "已保留收到的文字。请核对最后一句。")
        }
    }

    func cancel() {
        if let id = current { stop(id, message: nil, discard: true) }
        else { transcript = ""; issue = nil }
    }

    private static func foreground() async -> Bool {
        for _ in 0..<30 where UIApplication.shared.applicationState == .inactive {
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return false }
        }
        return !Task.isCancelled && UIApplication.shared.applicationState == .active
    }

    private nonisolated static func speechAllowed() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() != .notDetermined {
            return SFSpeechRecognizer.authorizationStatus() == .authorized
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func begin(_ id: UUID, allowNetwork: Bool) async {
        guard current == id, UIApplication.shared.applicationState == .active else {
            stop(id, message: "听写需要保持在前台。")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
            stop(id, message: "当前系统没有普通话识别器。请检查简体中文语言设置或直接输入。")
            return
        }
        guard allowNetwork || recognizer.supportsOnDeviceRecognition else {
            stop(id, message: "当前系统不支持普通话离线听写。可开启「允许联网识别」再说一次，或直接打字。")
            return
        }
        guard recognizer.isAvailable || (!allowNetwork && recognizer.supportsOnDeviceRecognition) else {
            stop(id, message: "系统语音识别暂不可用。请检查网络及系统「听写」设置。")
            return
        }
        observe(UIApplication.willResignActiveNotification, id: id)
        observe(AVAudioSession.interruptionNotification, id: id)
        observe(AVAudioSession.mediaServicesWereResetNotification, id: id)
        observe(AVAudioSession.mediaServicesWereLostNotification, id: id)
        observe(AVAudioSession.routeChangeNotification, id: id)
        let stream = DictationCapture(recognizer)
        capture = stream
        do {
            try await stream.prepareAudio()
            guard current == id, !Task.isCancelled else { return }
            guard UIApplication.shared.applicationState == .active else {
                stop(id, message: "请回到前台后重新开始听写。")
                return
            }
            try stream.start(allowNetwork: allowNetwork) { [weak self] text, final, failed in
                Task { @MainActor [weak self] in
                    guard let self, self.current == id else { return }
                    if let text, !text.isEmpty { self.transcript = text }
                    if final {
                        let note = self.reachedLimit ? "听写已到 50 秒，请检查草稿或继续输入。" : nil
                        self.stop(id, message: self.transcript.isEmpty ? "没有识别到内容，请再说一次。" : note)
                    } else if failed {
                        let note = allowNetwork
                            ? "系统听写中断。请检查语音识别权限和网络，或直接打字。"
                            : "本机听写中断。请检查普通话语言资源，或开启「允许联网识别」后重新听写。"
                        self.stop(id, message: self.transcript.isEmpty ? note : "听写已中断。已保留收到的文字，请核对最后一句。")
                    }
                }
            }
            stage = .capturing
            timeout?.cancel()
            // Do not count time spent in permission dialogs as recorded speech.
            timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 50_000_000_000) } catch { return }
                guard let self, self.current == id else { return }
                self.reachedLimit = true
                self.finish()
            }
        } catch {
            stop(id, message: "麦克风未就绪。请结束其他录音或通话，确认耳机连接后重试。")
        }
    }

    private func observe(_ name: Notification.Name, id: UUID) {
        // Never block a system audio thread on the main queue during teardown.
        // Only the asynchronous stop mutates state, on the main actor.
        let audioEvent = name != UIApplication.willResignActiveNotification && name != UIApplication.didEnterBackgroundNotification
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            if note.name == AVAudioSession.routeChangeNotification {
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                      reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue else { return }
            }
            if note.name == AVAudioSession.interruptionNotification {
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
            }
            Task { @MainActor [weak self] in
                guard let self, !(audioEvent && self.stage == .finishing) else { return }
                self.stop(id, message: "听写已中断，请检查草稿后再发送。")
            }
        }
        notifications.tokens.append(token)
    }

    private func stop(_ id: UUID, message: String?, discard: Bool = false) {
        guard current == id else { return }
        // Invalidate callbacks before teardown. Cancellation must never apply a late result.
        current = nil
        permissions?.cancel()
        permissions = nil
        timeout?.cancel()
        timeout = nil
        notifications.clear()
        capture?.stop()
        capture = nil
        if discard { transcript = "" }
        issue = message
        stage = .idle
    }

    deinit {
        permissions?.cancel()
        timeout?.cancel()
    }
}

private final class DictationNotifications {
    var tokens: [NSObjectProtocol] = []
    func clear() {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens.removeAll()
    }
    deinit { clear() }
}

/// The engine lives on the main actor. Audio callbacks run outside the actor
/// and never pass a live buffer to the UI.
private final class DictationCapture {
    private let recognizer: SFSpeechRecognizer
    private var engine: AVAudioEngine?
    private var recognition: SFSpeechRecognitionTask?
    private let pipe = DictationPipe()
    private var active = false
    private var tapped = false

    init(_ recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }

    @MainActor
    func prepareAudio() async throws {
        let audio = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = []
        if #available(iOS 26, *) { options.insert(.allowBluetoothHFP) }
        else { options.insert(.allowBluetooth) }
        try audio.setCategory(.record, mode: .measurement, options: options)
        try audio.setActive(true)
        active = true
        // Wireless input routing may settle after setActive returns.
        for _ in 0..<18 where audio.currentRoute.inputs.isEmpty {
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        try Task.checkCancellation()
    }

    func start(allowNetwork: Bool, _ update: @escaping @Sendable (String?, Bool, Bool) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        guard active, !audio.currentRoute.inputs.isEmpty else { throw InputError.noMicrophone }
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              format.sampleRate > 0, format.channelCount > 0 else { throw InputError.noMicrophone }

        let request = pipe.request
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = !allowNetwork
        recognition = recognizer.recognitionTask(with: request) { result, error in
            let line = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            update(line, result?.isFinal ?? false, error != nil)
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [pipe] buffer, _ in
            pipe.push(buffer)
        }
        tapped = true
        engine.prepare()
        try engine.start()
        guard engine.isRunning else { throw InputError.noMicrophone }
    }

    private func releaseAudio() {
        if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
        engine?.stop()
        engine = nil
        pipe.close()
        if active {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }

    func finishAudio() {
        releaseAudio()
        recognition?.finish()
    }

    func stop() {
        releaseAudio()
        recognition?.cancel()
        recognition = nil
    }

    deinit { stop() }
    private enum InputError: Error { case noMicrophone }
}

/// Serialize the last audio callback with endAudio without waiting on the tap thread.
private final class DictationPipe: @unchecked Sendable {
    let request = SFSpeechAudioBufferRecognitionRequest()
    private let lock = NSLock()
    private var closed = false

    func push(_ buffer: AVAudioPCMBuffer) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        if !closed { request.append(buffer) }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        request.endAudio()
    }
}
