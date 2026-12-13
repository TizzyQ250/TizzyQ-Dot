import AVFoundation
import Foundation
#if os(iOS) && canImport(UIKit)
import UIKit
#endif

/// Foreground duplex audio only. The caller controls network access, visibility
/// and user consent. Both boundaries carry raw little-endian signed PCM16, mono.
@MainActor
final class LiveAudio {
    var onMicrophone: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?

    // Advance on the device's playback callback, never on receipt of network data.
    // At most 40 ms of the current buffer is omitted when the user interrupts.
    var playedMS: Int { heard / 24 }
    var playing: Bool { scheduled > heard }
    var requiresManualInterrupt: Bool { hardware.gateSpeaker }

    /// At most one level per 40 ms. Use the *local* player timeline, accounting
    /// for hardware output latency and silent gaps between network bursts.
    var playbackLevel: Double {
        guard playing, let time = hardware.audibleTime else { return 0 }
        for slice in levels {
            if time < slice.start { return 0 }
            if time < slice.end { return slice.rms }
        }
        return 0
    }

    private struct Slice {
        let start: TimeInterval
        let end: TimeInterval
        let frame: Int
        let rms: Double
    }
    private var levels: ArraySlice<Slice> = []
    private var echoTail = 0.0
    private var graphID = UUID()
    private let hardware = DuplexGraph()
    private var run: UUID?
    private var utterance = UUID()
    private var scheduled = 0
    private var heard = 0
    private var lastInput = 0.0
    private var captured = false
    private var verifyingInput = false
    private var recoveredInput = false
    private var lastOutput = 0.0
    private var monitor: Task<Void, Never>?
    private var waiter: CheckedContinuation<Bool, Error>?
    private var deadline: Task<Void, Never>?
    private static weak var owner: LiveAudio?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static var occupied: Bool { owner != nil }

    /// localProbe is only used by the separately confirmed iPhone self-test.
    /// It never publishes packets, starts a watchdog or keeps the session open.
    func start(localProbe: Bool = false) async throws {
        try Task.checkCancellation()
        guard run == nil, Self.owner == nil else { throw AssistantIssue("已有实时语音在使用麦克风。") }
        let token = UUID()
        run = token
        Self.owner = self
        do {
            guard try await wait(token, permission: true) else {
                throw AssistantIssue("请在系统隐私设置中允许 TizzyQ Dot 使用麦克风。")
            }
            try check(token)
            #if os(iOS) && canImport(UIKit)
            // A permission sheet can still be dismissing on first launch. The
            // recorder and API session must both start in the foreground.
            for _ in 0..<30 where UIApplication.shared.applicationState == .inactive {
                try await Task.sleep(nanoseconds: 100_000_000)
                try check(token)
            }
            guard UIApplication.shared.applicationState == .active else {
                throw AssistantIssue("请回到 TizzyQ Dot 前台后再接通。")
            }
            #endif
            recoveredInput = false
            try await openGraph(token, localProbe: localProbe)
            try check(token)
            if localProbe { stop(); return }
            lastInput = now
            monitor = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard let self, self.run == token else { return }
                    if !self.hardware.running {
                        self.fail(token, "系统已停止通话音频。请结束其他通话，连接好耳机后重新接通。")
                        return
                    }
                    // Some Bluetooth routes delay or omit dataPlayedBack.
                    // Only local player time past the output latency may stand
                    // in for a missing receipt. Network timing is irrelevant.
                    if self.playing && self.now - self.lastOutput >= 0.75 {
                        self.reconcilePlaybackClock()
                    }
                    if self.playing && self.now - self.lastOutput > 4 {
                        self.fail(token, "扬声器播放停滞。请检查音量及蓝牙输出，或改用手机扬声器后重连。")
                        return
                    }
                    if self.now - self.lastInput > 4 {
                        #if os(iOS) && canImport(UIKit)
                        // One short local repair only. Do not reactivate an
                        // interrupted session, change routes, replay a pending
                        // reply, reconnect the socket, or request permission.
                        if self.captured && !self.recoveredInput && !self.playing &&
                            UIApplication.shared.applicationState == .active &&
                            AVAudioApplication.shared.recordPermission == .granted &&
                            self.hardware.rearmIdleInput() {
                            self.recoveredInput = true
                            self.lastInput = self.now
                            continue
                        }
                        #endif
                        self.fail(token, "麦克风停止提供音频。请关闭占用麦克风的应用，或断开蓝牙耳机后重试。")
                        return
                    }
                }
            }
        } catch {
            if run == token { stop() }
            if error is CancellationError || error is AssistantIssue { throw error }
            throw AssistantIssue("无法启用双向语音与回声消除，请检查音频设备，或改用听写。")
        }
    }

    private func checkForeground(_ token: UUID) throws {
        try check(token)
        #if os(iOS) && canImport(UIKit)
        guard UIApplication.shared.applicationState == .active else {
            throw AssistantIssue("请回到 TizzyQ Dot 前台后再接通。")
        }
        #endif
    }

    private func openGraph(_ token: UUID, localProbe: Bool) async throws {
        // Some Watch and Bluetooth routes support duplex but not Apple's
        // voice-processing unit. Retry hardware setup only, before networking.
        for processed in [true, false] {
            try checkForeground(token)
            #if os(iOS) && canImport(UIKit)
            if localProbe && AVAudioSession.sharedInstance().isOtherAudioPlaying {
                throw AssistantIssue("其他应用正在使用音频。请结束通话或播放后再测。")
            }
            #endif
            let id = UUID()
            graphID = id
            do {
                try hardware.configure(processed: processed)
            } catch {
                if processed { continue }
                throw error
            }
            guard try await wait(token, permission: false) else {
                if processed { continue }
                throw AssistantIssue("无法打开通话音频，请检查耳机或结束其他通话后重试。")
            }
            try check(token)
            // The route can lag the activation callback while HFP negotiates.
            for _ in 0..<12 where !hardware.hasRoute {
                try await Task.sleep(nanoseconds: 80_000_000)
                try check(token)
            }
            guard hardware.hasRoute else {
                hardware.close()
                if processed { continue }
                throw AssistantIssue("没有可用的麦克风和扬声器，请连接通话耳机或改用听写。")
            }
            try checkForeground(token)
            if !localProbe && hardware.prepareOutput() {
                // The receiver-to-speaker change also reconfigures the mic.
                // Build the audio graph only after the route has had a chance to settle.
                try await Task.sleep(nanoseconds: 120_000_000)
                try checkForeground(token)
            }
            do {
                captured = false
                verifyingInput = true
                try hardware.begin(processed: processed, localProbe: localProbe, input: { [weak self] bytes in
                    guard let self, self.run == token, self.graphID == id else { return }
                    self.lastInput = self.now
                    self.captured = true
                    guard !localProbe && !self.verifyingInput else { return }
                    // With no echo canceller or headset, never feed the
                    // assistant's own loudspeaker output back to server VAD.
                    let protect = self.hardware.gateSpeaker && (self.playing || self.now < self.echoTail)
                    self.onMicrophone?(protect ? Data(count: bytes.count) : bytes)
                }, failure: { [weak self] issue in
                    guard let self, self.graphID == id else { return }
                    self.fail(token, issue)
                })
                #if os(iOS) && canImport(UIKit)
                // engine.isRunning can be true even though a voice-processing
                // input unit produces no samples. Prove it with one complete
                // 80 ms packet (silence is valid) before opening the socket.
                // None of this local check is forwarded, buffered or saved.
                for _ in 0..<22 where !captured && hardware.running {
                    try await Task.sleep(nanoseconds: 80_000_000)
                    try checkForeground(token)
                }
                guard captured && hardware.running else {
                    throw AssistantIssue("未收到麦克风音频。请检查麦克风权限，断开占用音频的设备后重试。")
                }
                #endif
                verifyingInput = false
                return
            } catch {
                guard run == token else { throw CancellationError() }
                graphID = UUID()
                hardware.close()
                if error is CancellationError || !processed { throw error }
            }
        }
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard run == token else { throw CancellationError() }
    }

    // Permission dialogs and watch audio route selection both outlive cancelled tasks.
    private func wait(_ token: UUID, permission: Bool) async throws -> Bool {
        try await withTaskCancellationHandler(operation: {
            try check(token)
            return try await withCheckedThrowingContinuation { continuation in
                waiter = continuation
                deadline = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: permission ? 60_000_000_000 : 12_000_000_000) }
                    catch { return }
                    guard let self, self.run == token else { return }
                    self.resolve(.failure(AssistantIssue(permission ? "麦克风授权等待超时，请重试。" : "音频设备连接超时，请重试。")))
                }
                DuplexGraph.request(permission: permission) { [weak self] ok in
                    Task { @MainActor [weak self] in
                        guard let self, self.run == token, self.waiter != nil else {
                            if !permission && ok && Self.owner == nil { DuplexGraph.deactivate() }
                            return
                        }
                        if !permission && ok { self.hardware.active = true }
                        self.resolve(.success(ok))
                    }
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.run == token else { return }
                self.stop()
            }
        })
    }

    private func resolve(_ result: Result<Bool, Error>) {
        deadline?.cancel()
        deadline = nil
        let callback = waiter
        waiter = nil
        callback?.resume(with: result)
    }

    func enqueue(_ pcm: Data) throws {
        guard run != nil, hardware.running else { throw AssistantIssue("音频通道已关闭。") }
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2),
              pcm.count / 2 <= 24_000 * 45 - (scheduled - heard) else {
            throw AssistantIssue("语音片段无效或播放积压过多，请重新连接。")
        }
        let token = utterance
        if !playing { lastOutput = now }
        var clock = max(levels.last?.end ?? 0, hardware.renderTime ?? 0)
        try pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let size = min(1_920, raw.count - offset)
                let end = scheduled + size / 2
                let level = try hardware.schedule(raw, offset: offset, byteCount: size) { [weak self] in
                    guard let self, self.utterance == token else { return }
                    self.acknowledge(end)
                }
                let duration = Double(size) / 48_000
                if levels.isEmpty { levels = [] }
                levels.append(Slice(start: clock, end: clock + duration, frame: end, rms: level))
                clock += duration
                scheduled = end
                offset += size
            }
        }
    }

    private func acknowledge(_ frame: Int) {
        guard frame > heard, frame <= scheduled else { return }
        heard = frame
        lastOutput = now
        while let front = levels.first, front.frame <= heard { levels.removeFirst() }
        if !playing { echoTail = now + 0.18 }
    }

    private func reconcilePlaybackClock() {
        guard let audible = hardware.audibleTime, audible.isFinite else { return }
        var frame = heard
        for slice in levels {
            guard slice.end <= audible else { break }
            frame = slice.frame
        }
        acknowledge(frame)
    }

    func interrupt() {
        // AVAudioPlayerNode.stop() can flush outstanding completion handlers.
        utterance = UUID()
        if playing { echoTail = now + 0.18 }
        levels = []
        scheduled = 0
        heard = 0
        hardware.interrupt()
    }

    func stop() {
        run = nil
        resolve(.failure(CancellationError()))
        monitor?.cancel()
        monitor = nil
        interrupt()
        echoTail = 0
        hardware.close()
        if Self.owner === self { Self.owner = nil }
    }

    private func fail(_ token: UUID, _ message: String) {
        guard run == token else { return }
        stop()
        onFailure?(message)
    }

    deinit {
        monitor?.cancel()
        deadline?.cancel()
    }
}

/// The graph is managed on the main actor. Define AVFoundation callback bodies
/// outside its isolation so a render or notification queue cannot inherit it.
private final class DuplexGraph {
    var active = false
    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var outputFormat: AVAudioFormat?
    private var inputPipe: DuplexMic?
    private var tokens: [NSObjectProtocol] = []
    private(set) var gateSpeaker = false
    private var delay = 0.0
    #if os(iOS)
    private var speakerOverride = false
    #endif
    var running: Bool { engine?.isRunning == true }
    var hasRoute: Bool {
        let route = session.currentRoute
        return !route.inputs.isEmpty && !route.outputs.isEmpty
    }

    var renderTime: TimeInterval? {
        guard running, let player, player.isPlaying,
              let render = player.lastRenderTime, let clock = player.playerTime(forNodeTime: render),
              clock.isSampleTimeValid, clock.sampleTime >= 0, clock.sampleRate > 0 else { return nil }
        return Double(clock.sampleTime) / clock.sampleRate
    }

    var audibleTime: TimeInterval? { renderTime.map { $0 - delay } }

    static func request(permission: Bool, complete: @escaping @Sendable (Bool) -> Void) {
        if permission {
            AVAudioApplication.requestRecordPermission(completionHandler: complete)
            return
        }
        #if os(watchOS)
        AVAudioSession.sharedInstance().activate(options: []) { ok, error in
            complete(ok && error == nil)
        }
        #else
        // The async route API on iOS would require the iOS 27 SDK.
        DispatchQueue.global(qos: .userInitiated).async {
            do { try AVAudioSession.sharedInstance().setActive(true); complete(true) }
            catch { complete(false) }
        }
        #endif
    }

    func configure(processed: Bool) throws {
        // voiceChat opts in to Bluetooth HFP automatically. Keep .default
        // route sharing on Watch. Long-form playback is not a duplex route.
        var options: AVAudioSession.CategoryOptions = []
        if !processed {
            if #available(iOS 26.0, watchOS 11.0, *) {
                options.insert(.allowBluetoothHFP)
            } else {
                #if os(iOS)
                options.insert(.allowBluetooth)
                #endif
            }
        }
        try session.setCategory(.playAndRecord, mode: processed ? .voiceChat : .default,
                                policy: .default, options: options)
    }

    func prepareOutput() -> Bool {
        #if os(iOS)
        let route = session.currentRoute
        if route.outputs.count == 1, route.outputs.first?.portType == .builtInReceiver,
           !route.inputs.isEmpty, route.inputs.allSatisfy({ $0.portType == .builtInMic }) {
            do {
                try session.overrideOutputAudioPort(.speaker)
                speakerOverride = true
                return true
            } catch { /* The receiver remains a usable route. */ }
        }
        #endif
        return false
    }

    #if os(iOS) && canImport(UIKit)
    // Only when the same still-active graph stops producing input. Route
    // transitions and system interruptions are handled separately and stop it.
    func rearmIdleInput() -> Bool {
        guard active, hasRoute, let engine, engine.isRunning, let inputPipe,
              inputPipe.canResume(engine.inputNode.outputFormat(forBus: 0)),
              valid(engine.inputNode.inputFormat(forBus: 0)) else { return false }
        engine.stop()
        engine.prepare()
        do {
            try engine.start()
            return engine.isRunning && hasRoute
        } catch { return false }
    }
    #endif

    func begin(processed: Bool, localProbe: Bool, input: @escaping @MainActor @Sendable (Data) -> Void,
               failure: @escaping @MainActor @Sendable (String) -> Void) throws {
        let problem = AssistantIssue("当前音频设备不支持双向语音，请换用耳机或听写。")
        guard active, hasRoute else { throw problem }
        guard localProbe || session.outputVolume > 0 else { throw AssistantIssue("请调高音量后重试。") }

        let engine = AVAudioEngine()
        self.engine = engine
        let mic = engine.inputNode
        let speaker = engine.outputNode
        guard valid(mic.inputFormat(forBus: 0)), valid(speaker.outputFormat(forBus: 0)) else { throw problem }
        // Voice processing changes the hardware format. Inspect the tap format
        // only after enabling echo cancellation on the stopped engine.
        if processed {
            try mic.setVoiceProcessingEnabled(true)
            guard mic.isVoiceProcessingEnabled else { throw problem }
        }
        let source = mic.outputFormat(forBus: 0)
        guard valid(source),
              valid(mic.inputFormat(forBus: 0)), valid(speaker.outputFormat(forBus: 0)),
              let target = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1),
              let pipe = DuplexMic(source: source, input: input, failure: failure) else { throw problem }

        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: target)
        player = node
        outputFormat = target
        inputPipe = pipe
        mic.installTap(onBus: 0, bufferSize: AVAudioFrameCount(source.sampleRate * 0.08), format: nil) { [weak pipe] buffer, _ in
            pipe?.accept(buffer)
        }
        engine.prepare()
        try engine.start()
        guard engine.isRunning, hasRoute else { throw problem }
        let outputs = session.currentRoute.outputs
        let privateRoute = outputs.allSatisfy {
            $0.portType == .headphones || $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }
        gateSpeaker = !processed && !privateRoute
        delay = max(0, max(node.outputPresentationLatency, session.outputLatency))
        observe(failure)
    }

    private func valid(_ format: AVAudioFormat) -> Bool {
        (8_000...192_000).contains(format.sampleRate) && format.channelCount > 0
    }

    func schedule(_ raw: UnsafeRawBufferPointer, offset: Int, byteCount: Int,
                  completed: @escaping @MainActor @Sendable () -> Void) throws -> Double {
        let count = AVAudioFrameCount(byteCount / 2)
        guard running, let player, let outputFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: count),
              let samples = buffer.floatChannelData?[0] else {
            throw AssistantIssue("音频输出不可用，请检查当前音频设备。")
        }
        buffer.frameLength = count
        var sum = 0.0
        for i in 0..<Int(count) {
            // Data slices may be unaligned. Never bind their base address to Int16.
            let position = offset + 2 * i
            let bits = UInt16(raw[position]) | (UInt16(raw[position + 1]) << 8)
            let sample = Double(Int16(bitPattern: bits)) / 32_768
            samples[i] = Float(sample)
            sum += sample * sample
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            DispatchQueue.main.async { completed() }
        }
        if !player.isPlaying { player.play() }
        return min(1, sqrt(sum / Double(count)) * 5)
    }

    private func observe(_ failure: @escaping @MainActor @Sendable (String) -> Void) {
        let names: [Notification.Name] = [
            AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
            AVAudioSession.mediaServicesWereResetNotification, AVAudioSession.mediaServicesWereLostNotification
        ]
        let route = session.currentRoute
        let inputs = route.inputs.map(\.uid)
        let outputs = route.outputs.map(\.uid)
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                if name == AVAudioSession.routeChangeNotification {
                    let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber
                    let current = AVAudioSession.sharedInstance().currentRoute
                    guard reason?.uintValue == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                        reason?.uintValue == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue ||
                        current.inputs.map(\.uid) != inputs || current.outputs.map(\.uid) != outputs else { return }
                }
                if name == AVAudioSession.interruptionNotification {
                    let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber
                    guard type?.uintValue == AVAudioSession.InterruptionType.began.rawValue else { return }
                }
                DispatchQueue.main.async { failure("音频设备已切换或被其他应用占用，请重新开始语音。") }
            }
            tokens.append(token)
        }
    }

    func interrupt() { player?.stop() }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func close() {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens.removeAll()
        if let engine {
            if inputPipe != nil { engine.inputNode.removeTap(onBus: 0) }
            player?.stop()
            engine.stop()
        }
        inputPipe = nil
        player = nil
        engine = nil
        outputFormat = nil
        delay = 0
        gateSpeaker = false
        #if os(iOS)
        if speakerOverride {
            try? session.overrideOutputAudioPort(.none)
            speakerOverride = false
        }
        #endif
        if active { Self.deactivate(); active = false }
    }

    deinit { close() }
}

/// AVAudioConverter is stateful across taps (including silent frames).
/// The lock is never waited on from the audio callback. Only Data crosses
/// into SwiftUI. Retain at most a bounded number of queued microphone packets.
private final class DuplexMic: @unchecked Sendable {
    private let source: AVAudioFormat
    private let target: AVAudioFormat
    private let converter: AVAudioConverter
    private let input: @MainActor @Sendable (Data) -> Void
    private let failure: @MainActor @Sendable (String) -> Void
    private let lock = NSLock()
    private let slots = DispatchSemaphore(value: 8)
    private var pending = Data()
    private var failed = false

    init?(source: AVAudioFormat, input: @escaping @MainActor @Sendable (Data) -> Void,
          failure: @escaping @MainActor @Sendable (String) -> Void) {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false),
              let resampler = AVAudioConverter(from: source, to: mono) else { return nil }
        self.source = source
        target = mono
        converter = resampler
        self.input = input
        self.failure = failure
    }

    func canResume(_ format: AVAudioFormat) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !failed && format == source
    }

    func accept(_ buffer: AVAudioPCMBuffer) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        guard !failed, buffer.frameLength > 0 else { return }
        let frames = Double(buffer.frameLength) * 24_000 / source.sampleRate
        guard buffer.format == source, frames <= 24_000,
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(ceil(frames)) + 64) else {
            fail()
            return
        }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard result != .error, error == nil, let samples = out.int16ChannelData?[0] else { fail(); return }
        // iPhone and Apple Watch are little-endian. 1,920 mono frames = 80 ms.
        let bytes = UnsafeRawBufferPointer(start: samples, count: Int(out.frameLength) * 2)
        pending.append(contentsOf: bytes)
        while pending.count >= 3_840 {
            guard slots.wait(timeout: .now()) == .success else { fail(); return }
            let bytes = Data(pending.prefix(3_840))
            pending.removeFirst(3_840)
            DispatchQueue.main.async { [input, slots] in
                defer { slots.signal() }
                input(bytes)
            }
        }
    }

    private func fail() {
        guard !failed else { return }
        failed = true
        DispatchQueue.main.async { [failure] in failure("麦克风音频格式已改变或处理阻塞，请重新开始语音。") }
    }
}
