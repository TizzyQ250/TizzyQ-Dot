import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

/// Foreground dictation only. The latest partial result becomes an editable draft.
/// No audio is written to disk or sent to a chat provider by this component.
@MainActor
final class VoiceInput: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var transcript = ""
    @Published private(set) var issue: String?

    private var current: UUID?
    private var permissions: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var capture: DictationCapture?
    private let notifications = DictationNotifications()

    func start() {
        guard current == nil else { return }
        transcript = ""
        issue = nil
        guard UIApplication.shared.applicationState == .active else {
            issue = "请在前台打开 TizzyQ Dot 后再听写。"
            return
        }
        let id = UUID()
        current = id
        recording = true
        observe(UIApplication.didEnterBackgroundNotification, id: id)

        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 50_000_000_000) } catch { return }
            self?.stop(id, message: "听写已到 50 秒，请检查草稿或继续输入。")
        }
        permissions = Task { @MainActor [weak self] in
            let allowed = await Self.speechAllowed()
            guard !Task.isCancelled, self?.current == id else { return }
            guard allowed else {
                self?.stop(id, message: "请在系统「设置 → 隐私与安全性 → 语音识别」允许 TizzyQ Dot。")
                return
            }
            let microphone = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, self?.current == id else { return }
            guard microphone else {
                self?.stop(id, message: "请在系统「设置 → 隐私与安全性 → 麦克风」允许 TizzyQ Dot。")
                return
            }
            // Dismissing a permission prompt can briefly leave the scene inactive.
            for _ in 0..<25 where UIApplication.shared.applicationState == .inactive {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            }
            guard !Task.isCancelled, self?.current == id else { return }
            self?.begin(id)
        }
    }

    func finish() {
        guard let id = current else { return }
        stop(id, message: transcript.isEmpty ? "还没有识别到内容，请再试一次。" : nil)
    }

    func cancel() {
        if let id = current { stop(id, message: nil, discard: true) }
        else { transcript = ""; issue = nil }
    }

    // The system may call this completion handler on a non-main queue.
    private nonisolated static func speechAllowed() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func begin(_ id: UUID) {
        guard current == id, UIApplication.shared.applicationState == .active else {
            stop(id, message: "听写需要保持在前台。")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else {
            stop(id, message: "系统普通话听写暂不可用，请检查网络或用键盘输入。")
            return
        }
        observe(UIApplication.willResignActiveNotification, id: id)
        observe(AVAudioSession.interruptionNotification, id: id)
        observe(AVAudioSession.mediaServicesWereResetNotification, id: id)
        observe(AVAudioSession.routeChangeNotification, id: id)
        let stream = DictationCapture(recognizer)
        capture = stream
        do {
            try stream.start { [weak self] text, final, failed in
                Task { @MainActor [weak self] in
                    guard let self, self.current == id else { return }
                    if let text, !text.isEmpty { self.transcript = text }
                    if failed {
                        self.stop(id, message: "系统听写中断，请检查草稿或重试。")
                    } else if final {
                        self.finish()
                    }
                }
            }
        } catch {
            stop(id, message: "麦克风未就绪，请检查音频设备或结束其他录音后重试。")
        }
    }

    private func observe(_ name: Notification.Name, id: UUID) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            if note.name == AVAudioSession.routeChangeNotification {
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber
                guard reason?.uintValue == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            }
            Task { @MainActor [weak self] in
                self?.stop(id, message: "听写已中断，请检查草稿后再发送。")
            }
        }
        notifications.tokens.append(token)
    }

    private func stop(_ id: UUID, message: String?, discard: Bool = false) {
        guard current == id else { return }
        // Invalidate all in-flight authorization and speech callbacks before teardown.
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
        recording = false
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

/// Main-thread lifecycle, with the tap and Speech callbacks deliberately created
/// outside @MainActor. Neither callback touches UI state or transfers audio buffers.
private final class DictationCapture {
    private let recognizer: SFSpeechRecognizer
    private var engine: AVAudioEngine?
    private var recognition: SFSpeechRecognitionTask?
    private let pipe = DictationPipe()
    private var active = false
    private var tapped = false

    init(_ recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }

    func start(_ update: @escaping @Sendable (String?, Bool, Bool) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: [])
        try audio.setActive(true)
        active = true

        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard !audio.currentRoute.inputs.isEmpty, format.sampleRate > 0, format.channelCount > 0 else {
            throw InputError.noMicrophone
        }
        let request = pipe.request
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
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
    }

    func stop() {
        if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
        engine?.stop()
        engine = nil
        pipe.close()
        recognition?.cancel()
        recognition = nil
        if active {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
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
