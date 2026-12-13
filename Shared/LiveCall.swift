import Foundation
import Combine

/// A call exists only while LiveView is foregrounded. Exactly one packet in
/// flight makes playback acknowledgements and manual interruption unambiguous.
@MainActor
final class LiveCall: ObservableObject {
    @Published private(set) var phase: LivePhase = .idle
    @Published private(set) var userText = ""
    @Published private(set) var replyText = ""
    @Published private(set) var note = ""
    @Published private(set) var level = 0.0
    @Published private(set) var elapsed = 0
    @Published private(set) var muted = false
    @Published private(set) var usingProject = false
    @Published private(set) var requiresManualInterrupt = false
    @Published private(set) var linkSlow = false
    private var meter: Task<Void, Never>?
    private var turn: Int?
    private let audio = LiveAudio()
    private var run: UUID?
    private var worker: Task<Void, Never>?
    private var opened = false
    // Permission dialogs can briefly deactivate the scene before audio starts.
    var preparingAudio: Bool { run != nil && !opened }
    private var pending = Data()
    private var skipAfterUnmute = false
    private var serial = 0
    private var epoch = 0
    private var finished = false
    private var cutAt: Int?
    private var lastSent = 0.0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    #if os(watchOS)
    private let model: AssistantModel
    init(model: AssistantModel) { self.model = model }
    #else
    private let bridge: PhoneBridge
    init(bridge: PhoneBridge) { self.bridge = bridge }
    #endif

    func start() {
        guard run == nil else { return }
        #if os(watchOS)
        model.stopSpeaking()
        #endif
        let id = UUID()
        run = id
        phase = .connecting
        note = ""
        elapsed = 0
        serial = 0
        epoch = 0
        turn = nil
        linkSlow = false
        requiresManualInterrupt = false
        muted = false
        skipAfterUnmute = false
        audio.onMicrophone = { [weak self] bytes in
            guard let self, self.run == id, self.phase != .connecting else { return }
            if self.pending.count + bytes.count > 96_000 {
                self.fail("实时传输跟不上录音，请靠近 iPhone，或改用听写。")
                return
            }
            // Keep sending silent samples while muted so VAD can close the turn.
            if self.muted || self.skipAfterUnmute {
                self.pending.append(Data(count: bytes.count))
                self.skipAfterUnmute = false
                if self.phase != .speaking { self.level = 0 }
                return
            }
            self.pending.append(bytes)
            if self.phase != .speaking { self.level = Self.energy(bytes) }
        }
        audio.onFailure = { [weak self] message in
            guard let self, self.run == id else { return }
            self.fail(message)
        }
        worker = Task { [weak self] in
            do {
                // A missing key, old companion or inactive phone must fail before
                // the user is asked for the microphone, with no API traffic.
                guard let audio = self?.audio, self?.run == id else { return }
                #if os(watchOS)
                _ = try await self?.model.liveCheck()
                #else
                let probe = LiveFrame(id: UUID(), op: .check, serial: 0)
                guard let result = self?.bridge.live.exchange(probe, watch: false) else { return }
                guard result.phase == .idle else { throw AssistantIssue(result.note) }
                #endif
                try Task.checkCancellation()
                guard self?.run == id else { return }
                try await audio.start()
                guard self?.run == id else { return }
                self?.requiresManualInterrupt = audio.requiresManualInterrupt
                let started = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    guard let self, self.run == id else { return }
                    let seconds = Int(self.now - started)
                    if seconds != self.elapsed { self.elapsed = seconds }
                    guard seconds < 600 else {
                        self.fail("通话已满 10 分钟。如需继续，请重新接通。")
                        return
                    }
                    if let sent = self.next(id) {
                        let update: LiveUpdate
                        #if os(watchOS)
                        update = try await self.model.exchangeLive(sent)
                        #else
                        update = self.bridge.live.exchange(sent, watch: false)
                        #endif
                        guard self.run == id else { return }
                        try self.apply(update, for: sent)
                    }
                    try await Task.sleep(nanoseconds: 15_000_000)
                }
            } catch {
                guard let self, self.run == id else { return }
                self.fail(AssistantIssue.userMessage(error))
            }
        }
    }

    private func next(_ id: UUID) -> LiveFrame? {
        if !opened {
            opened = true
            lastSent = now
            return LiveFrame(id: id, op: .open, serial: 0)
        }
        #if os(watchOS)
        let interval = 0.125
        #else
        let interval = 0.045
        #endif
        let age = now - lastSent
        guard cutAt != nil || (age >= interval && (!pending.isEmpty || age >= 0.16 || phase == .speaking)) else { return nil }
        serial += 1
        var frame = LiveFrame(id: id, op: cutAt == nil ? .packet : .cut, serial: serial)
        frame.turn = turn
        frame.epoch = epoch
        frame.playedMS = cutAt ?? audio.playedMS
        frame.drained = cutAt == nil && finished && !audio.playing
        cutAt = nil
        frame.pcm = Data(pending.prefix(32_640))
        pending.removeFirst(frame.pcm.count)
        lastSent = now
        return frame
    }

    private func apply(_ update: LiveUpdate, for sent: LiveFrame) throws {
        guard update.id == sent.id, update.serial == sent.serial, update.phase != .idle else {
            throw AssistantIssue("通话数据已失效，请重新接通。")
        }
        guard update.phase != .failed else { throw AssistantIssue(update.note) }
        // A tap while the Watch was waiting for an earlier reply is authoritative.
        // Do not requeue audio from the interrupted response.
        if cutAt != nil {
            guard update.turn != turn else { return }
            // A new speech turn has overtaken the local stop. Keep its audio.
            cutAt = nil
        }
        turn = update.turn
        #if os(watchOS)
        let delayed = now - lastSent > 0.5 || pending.count > 24_000
        if linkSlow != delayed { linkSlow = delayed }
        #endif
        if requiresManualInterrupt != audio.requiresManualInterrupt {
            requiresManualInterrupt = audio.requiresManualInterrupt
        }
        if epoch != update.epoch {
            stopMeter()
            audio.interrupt()
            epoch = update.epoch
            level = 0
        }
        finished = update.finished
        if phase != update.phase {
            if phase == .speaking { stopMeter() }
            phase = update.phase
        }
        if usingProject != update.usingProject { usingProject = update.usingProject }
        if userText != update.user { userText = update.user }
        if replyText != update.reply { replyText = update.reply }
        if !update.pcm.isEmpty {
            try audio.enqueue(update.pcm)
            startMeter()
        }
    }

    // The network can deliver many seconds of audio in a burst. Animate using
    // only the chunk at the speaker's play head, even while waiting for the phone.
    private func startMeter() {
        guard meter == nil, let id = run else { return }
        meter = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.run == id, self.phase == .speaking else { return }
                let reading = self.audio.playbackLevel
                let value = reading.isFinite ? max(0, min(1, reading)) : 0
                if abs(value - self.level) >= 0.015 || (value == 0 && self.level > 0) {
                    self.level = value
                }
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
        }
    }

    private func stopMeter() {
        meter?.cancel()
        meter = nil
        level = 0
    }

    func interrupt() {
        guard run != nil, phase == .speaking || phase == .thinking else { return }
        cutAt = audio.playedMS
        stopMeter()
        audio.interrupt()
        level = 0
        replyText = ""
        finished = false
        phase = .listening
    }

    func toggleMute() {
        guard run != nil else { return }
        muted.toggle()
        skipAfterUnmute = !muted
        pending = Data()
        if phase != .speaking { level = 0 }
    }

    private func fail(_ reason: String) {
        end()
        note = reason
        phase = .failed
    }

    func end() {
        let id = run
        run = nil
        worker?.cancel()
        worker = nil
        stopMeter()
        linkSlow = false
        requiresManualInterrupt = false
        audio.onFailure = nil
        audio.onMicrophone = nil
        audio.stop()
        if let id, opened {
            let frame = LiveFrame(id: id, op: .end, serial: serial + 1)
            #if os(watchOS)
            let model = model
            Task { _ = try? await model.exchangeLive(frame) }
            #else
            _ = bridge.live.exchange(frame, watch: false)
            #endif
        }
        opened = false
        finished = false
        usingProject = false
        pending = Data()
        cutAt = nil
        level = 0
        userText = ""
        replyText = ""
        note = ""
        phase = .idle
    }

    private static func energy(_ bytes: Data) -> Double {
        guard bytes.count >= 2 else { return 0 }
        return bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Double in
            var sum = 0.0
            var count = 0
            for offset in stride(from: 0, to: raw.count - 1, by: 16) {
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32768
                sum += sample * sample
                count += 1
            }
            return min(1, sqrt(sum / Double(count)) * 5)
        }
    }
}
