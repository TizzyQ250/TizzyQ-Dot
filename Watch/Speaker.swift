import AVFoundation
import Combine
import Foundation

// These controls only affect local fallback synthesis. Network speech already
// contains the delivery chosen on iPhone, so it isn't pitch-shifted again.
enum WatchPronunciation: String, CaseIterable {
    case automatic = "中英自动"
    case mandarin = "普通话"
    case cantonese = "粤语"
    case english = "英语"

    func language(for text: String) -> String {
        switch self {
        case .mandarin: return "zh-CN"
        case .cantonese: return "zh-HK"
        case .english: return "en-US"
        case .automatic:
            let hasLatin = text.range(of: "[A-Za-z]", options: .regularExpression) != nil
            let hasHan = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            return hasLatin && !hasHan ? "en-US" : "zh-CN"
        }
    }
}

/// Foreground, one reply at a time. No recording, audio files or background mode.
@MainActor
final class Speaker: NSObject, ObservableObject {
    @Published private(set) var speaking = false
    @Published private(set) var errorText: String?

    private let session = AVAudioSession.sharedInstance()
    private var player: AVAudioPlayer?
    private var synthesizer: AVSpeechSynthesizer?
    private var fallbackText = ""
    private var request = UUID()
    private var active = false
    private var timeout: Task<Void, Never>?
    private var observations = Set<AnyCancellable>()

    override init() {
        super.init()
        let center = NotificationCenter.default
        let interruption = center.publisher(for: AVAudioSession.interruptionNotification)
            .filter {
                let type = $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber
                return type?.uintValue == AVAudioSession.InterruptionType.began.rawValue
            }
        let disconnected = center.publisher(for: AVAudioSession.routeChangeNotification)
            .filter {
                let reason = $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber
                return reason?.uintValue == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            }
        Publishers.Merge3(interruption, disconnected,
                          center.publisher(for: AVAudioSession.mediaServicesWereResetNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.speaking else { return }
                // Never resume out loud automatically after a call or loss of headphones.
                self.finish("朗读已中断，点朗读可重播。")
            }
            .store(in: &observations)
    }

    func speak(_ text: String, audio: Data? = nil) {
        stop()
        fallbackText = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(260))
        let clip = audio.flatMap { !$0.isEmpty && $0.count <= 2_097_152 ? $0 : nil }
        guard !fallbackText.isEmpty || clip != nil else { return }
        let token = request
        speaking = true
        do {
            // Default route sharing permits short prompts without a long-form route picker.
            try session.setCategory(.playback, mode: .default, policy: .default, options: [])
        } catch {
            finish("无法设置音频输出，请稍后重试。")
            return
        }
        limit(seconds: 10, message: "音频设备没有响应，请重试。")
        session.activate(options: []) { [weak self] ok, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.request == token else {
                    // The previous activation may have completed after a tap on Stop.
                    if ok, !self.speaking { self.deactivate() }
                    return
                }
                guard ok else {
                    self.finish("无法播放，请检查手表或耳机。")
                    return
                }
                self.active = true
                guard self.session.outputVolume > 0 else {
                    self.finish("媒体音量为零，请调高音量后重播。")
                    return
                }
                self.limit(seconds: 75, message: "本次朗读已结束，完整回答见屏幕。")
                self.play(clip)
            }
        }
    }

    func stop() { finish(nil) }

    private func play(_ data: Data?) {
        if let data, let clip = try? AVAudioPlayer(data: data),
           clip.duration.isFinite, clip.duration > 0, clip.duration <= 70 {
            clip.delegate = self
            player = clip
            if clip.prepareToPlay(), clip.play() { return }
        }
        readText()
    }

    private func readText() {
        player?.delegate = nil
        player?.stop()
        player = nil
        guard !fallbackText.isEmpty else {
            finish("音频无法解码，请重试。")
            return
        }
        let prefs = UserDefaults.standard
        let pronunciation = WatchPronunciation(rawValue: prefs.string(forKey: "localPronunciation") ?? "") ?? .automatic
        let language = pronunciation.language(for: fallbackText)
        guard let voice = AVSpeechSynthesisVoice(language: language)
                ?? AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language.prefix(2) == language.prefix(2) }) else {
            finish("手表缺少相应的语音，请在语音设置中切换语言。")
            return
        }
        let speech = AVSpeechSynthesizer()
        synthesizer = speech
        speech.usesApplicationAudioSession = true
        speech.delegate = self
        let phrase = AVSpeechUtterance(string: fallbackText)
        phrase.voice = voice
        let rate = Float(prefs.integer(forKey: "localTempo"))
        let tone = Float(prefs.integer(forKey: "localPitch"))
        phrase.rate = AVSpeechUtteranceDefaultSpeechRate * (1 + min(1, max(-1, rate)) * 0.15)
        phrase.pitchMultiplier = 1 + min(1, max(-1, tone)) * 0.12
        speech.speak(phrase)
    }

    private func limit(seconds: UInt64, message: String) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(message)
        }
    }

    private func finish(_ message: String?) {
        request = UUID()
        timeout?.cancel()
        timeout = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        synthesizer?.delegate = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        fallbackText = ""
        if active { deactivate() }
        speaking = false
        errorText = message
    }

    private func deactivate() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        active = false
    }
}

extension Speaker: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard self.player === player else { return }
        if flag { finish(nil) } else { readText() }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard self.player === player else { return }
        readText()
    }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                      didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self, weak synthesizer] in
            guard let self, let synthesizer, self.synthesizer === synthesizer else { return }
            self.finish(nil)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                      didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self, weak synthesizer] in
            guard let self, let synthesizer, self.synthesizer === synthesizer else { return }
            self.finish("朗读已取消。")
        }
    }
}
