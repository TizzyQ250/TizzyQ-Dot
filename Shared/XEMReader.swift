import AVFoundation
import Foundation

/// One local utterance at a time. Only a confirmed normal finish may resume
/// listening. The caller owns the microphone and the inter-turn delay.
@MainActor
final class XEMReader: NSObject, AVSpeechSynthesizerDelegate {
    private static weak var owner: XEMReader?
    private var output: XEMOutput?
    private var completion: ((String?) -> Void)?
    private var timeout: Task<Void, Never>?
    private var started = false

    func speak(_ text: String, completion: @escaping (String?) -> Void) {
        stop()
        guard Self.owner == nil else {
            completion("已有语音正在播放，请稍后再试。")
            return
        }
        let line = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(260))
        guard line.rangeOfCharacter(from: .alphanumerics) != nil else {
            completion("这段回复没有可朗读的文字，请查看字幕。")
            return
        }
        let language = languageForReply(line)
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            completion("设备缺少对应的系统语音，请检查语言和语音设置。")
            return
        }
        let current = XEMOutput()
        Self.owner = self
        output = current
        self.completion = completion
        do {
            try current.prepare()
        } catch {
            finish("无法启用系统朗读，请检查耳机连接或结束其他通话。")
            return
        }
        if let issue = current.routeIssue {
            finish(issue)
            return
        }

        let id = current.id
        current.observe { [weak self] in
            Task { @MainActor in
                guard let self, self.output?.id == id else { return }
                self.finish("音频播放已中断。请检查输出设备，确认后再继续。")
            }
        }
        let phrase = AVSpeechUtterance(string: line)
        phrase.voice = voice
        #if os(watchOS)
        let prefs = UserDefaults.standard
        let rate = Float(prefs.integer(forKey: "localTempo"))
        let tone = Float(prefs.integer(forKey: "localPitch"))
        phrase.rate = AVSpeechUtteranceDefaultSpeechRate * (1 + min(1, max(-1, rate)) * 0.15)
        phrase.pitchMultiplier = 1 + min(1, max(-1, tone)) * 0.12
        #endif
        current.speech.delegate = self
        limit(10, message: "系统朗读没有启动，请检查设备声音和音量。")
        current.speech.speak(phrase)
    }

    /// A manual cut, pause or hang-up must never be interpreted as didFinish.
    func stop() {
        completion = nil
        finish(nil)
    }

    private func languageForReply(_ text: String) -> String {
        #if os(watchOS)
        switch UserDefaults.standard.string(forKey: "localPronunciation") {
        case "普通话": return "zh-CN"
        case "粤语": return "zh-HK"
        case "英语": return "en-US"
        default: break
        }
        #endif
        let english = text.range(of: "[A-Za-z]", options: .regularExpression) != nil
        let chinese = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        return english && !chinese ? "en-US" : "zh-CN"
    }

    private func limit(_ seconds: UInt64, message: String) {
        timeout?.cancel()
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(message)
        }
    }

    private func finish(_ error: String?) {
        guard let current = output else { return }
        let done = completion
        output = nil
        completion = nil
        started = false
        timeout?.cancel()
        timeout = nil
        let released = current.release()
        if Self.owner === self { Self.owner = nil }
        done?(error ?? (released ? nil : "音频设备正在使用中，请稍候再继续。"))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self, weak synthesizer] in
            guard let self, let synthesizer, let output = self.output,
                  output.speech === synthesizer, !self.started else { return }
            self.started = true
            self.limit(90, message: "系统朗读超时，已暂停语音助手。")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self, weak synthesizer] in
            guard let self, let synthesizer, let output = self.output,
                  output.speech === synthesizer else { return }
            self.finish(self.started ? output.routeIssue : "系统未能播放这段回复。")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        interrupted(synthesizer)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        interrupted(synthesizer)
    }

    private nonisolated func interrupted(_ speech: AVSpeechSynthesizer) {
        Task { @MainActor [weak self, weak speech] in
            guard let self, let speech, self.output?.speech === speech else { return }
            self.finish("系统暂停了朗读，请确认设备状态后再继续。")
        }
    }
}

/// Keep notifications, the synthesizer and any acquired audio session scoped
/// to the same utterance. Callbacks from an earlier object cannot finish a new one.
private final class XEMOutput {
    let id = UUID()
    let speech = AVSpeechSynthesizer()
    private let session = AVAudioSession.sharedInstance()
    private var active = false
    private var released = false
    private var observers = [NSObjectProtocol]()

    func prepare() throws {
        #if os(watchOS)
        // System-managed short speech avoids a long-form route picker and a
        // late asynchronous activation overwriting the next recording session.
        speech.usesApplicationAudioSession = false
        #else
        speech.usesApplicationAudioSession = true
        try session.setCategory(.playback, mode: .spokenAudio, options: [])
        try session.setActive(true)
        active = true
        #endif
    }

    var routeIssue: String? {
        #if os(watchOS)
        // The system-owned speech route may not appear in the app session.
        guard !session.currentRoute.outputs.isEmpty else { return nil }
        #else
        guard !session.currentRoute.outputs.isEmpty else { return "没有可用的声音输出，请检查扬声器或耳机。" }
        #endif
        return session.outputVolume > 0 ? nil : "媒体音量为零，请调高后再试。"
    }

    func observe(_ failure: @escaping @Sendable () -> Void) {
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification, AVAudioSession.mediaServicesWereLostNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { note in
                if name == AVAudioSession.interruptionNotification {
                    let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                    if type == AVAudioSession.InterruptionType.ended.rawValue { return }
                }
                if name == AVAudioSession.routeChangeNotification {
                    let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                    guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                          reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue else { return }
                }
                failure()
            })
        }
    }

    func release() -> Bool {
        guard !released else { return true }
        released = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        speech.delegate = nil
        // Include an utterance that is queued but has not reached didStart yet.
        _ = speech.stopSpeaking(at: .immediate)
        guard active else { return true }
        active = false
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            return true
        } catch { return false }
    }

    deinit { _ = release() }
}
