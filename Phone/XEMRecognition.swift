import AVFoundation
import Foundation
import Speech
import UIKit

/// One spoken turn from LiveAudio or WristCodec. The caller owns capture,
/// turn boundaries and the deadline for waiting for Apple's final result.
@MainActor
final class XEMRecognition {
    private final class Turn {
        let recognizer: SFSpeechRecognizer
        let format: AVAudioFormat
        let request = SFSpeechAudioBufferRecognitionRequest()
        let update: (String, Bool) -> Void
        let failed: (String) -> Void
        var task: SFSpeechRecognitionTask?
        var byteCount = 0
        var ended = false

        init(_ recognizer: SFSpeechRecognizer, format: AVAudioFormat,
             update: @escaping (String, Bool) -> Void, failed: @escaping (String) -> Void) {
            self.recognizer = recognizer
            self.format = format
            self.update = update
            self.failed = failed
        }

        deinit { task?.cancel() }
    }

    private var turn: Turn?

    /// Only call from an explicit iPhone action. Receiving a packet or checking
    /// readiness must never present a permission sheet on the companion phone.
    static func authorize() async throws {
        try Task.checkCancellation()
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            guard UIApplication.shared.applicationState == .active else {
                throw AssistantIssue("请先在 iPhone 前台打开 TizzyQ Dot，再允许语音识别。")
            }
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            try Task.checkCancellation()
        }
        try requirePermission(status)
    }

    private static func requirePermission(_ status: SFSpeechRecognizerAuthorizationStatus) throws {
        switch status {
        case .authorized: return
        case .notDetermined:
            throw AssistantIssue("请先在 iPhone 的「xem API」里允许语音识别。")
        case .restricted:
            throw AssistantIssue("iPhone 限制了语音识别，请检查屏幕使用时间或设备管理设置。")
        case .denied:
            throw AssistantIssue("请在 iPhone 的「设置 → 隐私与安全性 → 语音识别」允许 TizzyQ Dot。")
        @unknown default:
            throw AssistantIssue("请在 iPhone 上重新检查语音识别权限。")
        }
    }

    private static func recognizer(allowNetwork: Bool) throws -> SFSpeechRecognizer {
        try requirePermission(SFSpeechRecognizer.authorizationStatus())
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
            throw AssistantIssue("iPhone 缺少普通话识别器，请检查简体中文语言设置或使用打字。")
        }
        guard allowNetwork || recognizer.supportsOnDeviceRecognition else {
            throw AssistantIssue("iPhone 暂不支持本机普通话识别。请检查语言资源，或自行选择允许 Apple 联网识别。")
        }
        guard recognizer.isAvailable || recognizer.supportsOnDeviceRecognition else {
            throw AssistantIssue("iPhone 语音识别暂不可用，请检查听写设置和网络。")
        }
        return recognizer
    }

    static func check(allowNetwork: Bool = false) throws {
        _ = try recognizer(allowNetwork: allowNetwork)
    }

    func start(allowNetwork: Bool = false, update: @escaping (String, Bool) -> Void,
               failed: @escaping (String) -> Void) throws {
        cancel()
        try Task.checkCancellation()
        let recognizer = try Self.recognizer(allowNetwork: allowNetwork)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                         channels: 1, interleaved: false) else {
            throw AssistantIssue("iPhone 无法准备语音识别格式，请重新接通。")
        }
        let next = Turn(recognizer, format: format, update: update, failed: failed)
        next.request.requiresOnDeviceRecognition = !allowNetwork || !recognizer.isAvailable
        next.request.shouldReportPartialResults = true
        next.request.taskHint = .dictation
        next.request.addsPunctuation = true
        turn = next
        recognizer.queue = .main
        next.task = recognizer.recognitionTask(with: next.request) { [weak self, weak next] result, error in
            let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let final = result?.isFinal == true
            let interrupted = error != nil
            Task { @MainActor [weak self, weak next] in
                guard let self, let next, self.turn === next else { return }
                if interrupted || (text.isEmpty && final) {
                    let message = next.request.requiresOnDeviceRecognition
                        ? "未取得完整的本机识别结果。请再试一次，或检查 iPhone 普通话语言资源。"
                        : "未取得完整的语音识别结果。请检查 iPhone 的网络和语音识别权限。"
                    self.cancel()
                    next.failed(message)
                    return
                }
                guard !text.isEmpty else { return }
                guard text.unicodeScalars.count <= 600 else {
                    self.cancel()
                    next.failed("这句话超过 600 字，请分成几句再说。")
                    return
                }
                if final {
                    self.turn = nil
                    next.task = nil
                }
                next.update(text, final)
            }
        }
    }

    func append(_ pcm: Data) throws {
        guard let turn, !turn.ended else { throw AssistantIssue("本轮语音识别已结束。") }
        guard !pcm.isEmpty else { return }
        guard pcm.count <= 48_000, pcm.count.isMultiple(of: 2) else {
            cancel()
            throw AssistantIssue("语音片段长度异常，请重新接通。")
        }
        guard turn.byteCount + pcm.count <= 55 * 48_000 else {
            cancel()
            throw AssistantIssue("这句话太长，请分成几句再说。")
        }
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: turn.format, frameCapacity: frames),
              let samples = buffer.int16ChannelData?[0] else {
            cancel()
            throw AssistantIssue("iPhone 无法准备识别缓冲区，请重新接通。")
        }
        // iPhone is little-endian. Copy a fresh contiguous buffer for Speech
        // because recognition may outlive this packet's backing storage.
        buffer.frameLength = frames
        pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: pcm.count))
        turn.byteCount += pcm.count
        turn.request.append(buffer)
    }

    func finish() {
        guard let turn, !turn.ended else { return }
        turn.ended = true
        turn.request.endAudio()
    }

    func cancel() {
        let previous = turn
        turn = nil
        previous?.task?.cancel()
        previous?.task = nil
    }
}
