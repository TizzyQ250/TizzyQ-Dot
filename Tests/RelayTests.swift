// Offline macOS command-line test. No platform microphone, network, or real key.
import Foundation

enum LiveEvent {
    case ready, userStarted, userStopped, userText(String)
    case replyStarted, audio(Data), replyText(String), replyEnded, failed(String)
}
@MainActor final class LiveSocket {
    static var current: LiveSocket?
    var onEvent: ((LiveEvent) -> Void)?
    var cuts: [Int] = []
    var completed = 0
    var samples = [Data]()
    var closed = false
    var context = ""
    var pause = 0
    static var opens = 0
    func connect(key: String, voice: String, style: String, speed: Double, project: String, silenceMS: Int) throws {
        Self.opens += 1
        pause = silenceMS
        Self.current = self
        context = project
    }
    func push(_ pcm: Data) { samples.append(pcm) }
    func stop() { closed = true }
    func interrupt(playedMS: Int) { cuts.append(playedMS) }
    func playbackFinished() { completed += 1 }
}

@MainActor final class PhoneBridge {
    let voice = "system", style = "轻快", speed = 1.0
    let projectText = "Only on iPhone"
    var busy = false
    let silenceMS = 420
    func liveKey() throws -> String { "dummy-offline-fixture" }
    func setWatchCalling(_ active: Bool) { busy = active }
}

@main enum RelayTests {
    @MainActor static func main() throws {
        let owner = PhoneBridge()
        let relay = LiveRelay(bridge: owner)
        let check = relay.exchange(.init(id: UUID(), op: .check, serial: 0), watch: true)
        precondition(check.phase == .idle && check.usingProject && !owner.busy && check.note.contains("420"))
        precondition(LiveSocket.opens == 0)
        let id = UUID()
        let start = LiveFrame(id: id, op: .open, serial: 0)
        precondition(relay.exchange(start, watch: true).phase == .connecting)
        precondition(owner.busy)
        let link = LiveSocket.current!
        precondition(link.context == owner.projectText && link.pause == 420)
        let receipt = relay.exchange(.init(id: id, op: .receipt, serial: 0), watch: true)
        precondition(receipt.phase == .connecting && LiveSocket.opens == 1)
        let busy = relay.exchange(.init(id: UUID(), op: .check, serial: 0), watch: true)
        precondition(busy.phase == .failed && !link.closed && owner.busy)
        precondition(relay.exchange(start, watch: true).phase == .failed)
        precondition(relay.exchange(.init(id: UUID(), op: .open, serial: 0), watch: false).phase == .failed)
        var serial = 0
        var epoch = 0
        var turn: Int?
        var requestCopy: LiveFrame?
        let audio = Data(repeating: 85, count: 3840)
        @MainActor func poll(_ ms: Int = 0, done: Bool = false, cut: Bool = false) throws -> LiveUpdate {
            serial += 1
            let request = LiveFrame(id: id, op: cut ? .cut : .packet, serial: serial, epoch: epoch,
                                    playedMS: ms, drained: done, pcm: audio, turn: turn)
            let frame = try LiveFrame.decode(request.encoded())
            requestCopy = frame
            let raw = try relay.exchange(frame, watch: true).encoded()
            precondition(raw.range(of: Data(owner.projectText.utf8)) == nil)
            let update = try LiveUpdate.decode(raw)
            precondition(update.id == id && update.serial == serial)
            epoch = update.epoch
            turn = update.turn
            return update
        }
        _ = try poll()
        precondition(link.samples.isEmpty)
        link.onEvent?(.ready)
        let connected = try poll()
        precondition(connected.usingProject && connected.phase == .listening && link.samples.last?.count == 3840)
        link.onEvent?(.userStarted)
        link.onEvent?(.userText("你在吗"))
        link.onEvent?(.userStopped)
        link.onEvent?(.replyStarted)
        link.onEvent?(.replyText("我在这里"))
        link.onEvent?(.audio(Data(repeating: 2, count: 48_000)))
        link.onEvent?(.replyEnded)
        let first = try poll()
        precondition(first.phase == .speaking && !first.finished && first.pcm.count == 32_640)
        precondition(first.reply == "我在这里" && first.user == "你在吗")
        let oldRequest = requestCopy!
        let sampleCount = link.samples.count
        let duplicate = relay.exchange(oldRequest, watch: true)
        precondition(duplicate.pcm.count == first.pcm.count && !duplicate.finished)
        precondition(link.samples.count == sampleCount && !link.closed)
        let last = try poll(80)
        let delayed = relay.exchange(oldRequest, watch: true)
        precondition(delayed.phase == .failed && !link.closed)
        precondition(last.finished && last.pcm.count == 15_360 && link.completed == 0)
        // Barge in after network end, before the local player finished.
        link.onEvent?(.userStarted)
        let afterCut = relay.exchange(requestCopy!, watch: true)
        precondition(afterCut.pcm.isEmpty && afterCut.phase == .hearing && afterCut.turn != first.turn)
        let hearing = try poll(960, done: true)
        precondition(hearing.phase == .hearing && hearing.epoch != first.epoch && hearing.pcm.isEmpty)
        precondition(link.cuts == [0,80] && link.completed == 0 && hearing.reply.isEmpty)
        link.onEvent?(.userStopped)
        link.onEvent?(.replyStarted)
        link.onEvent?(.audio(audio))
        _ = try poll()
        let manual = try poll(40, cut: true)
        precondition(link.cuts.last == 40 && manual.phase == .listening && manual.pcm.isEmpty)
        link.onEvent?(.userStarted)
        link.onEvent?(.userStopped)
        link.onEvent?(.replyStarted)
        link.onEvent?(.audio(audio))
        link.onEvent?(.replyEnded)
        let third = try poll()
        precondition(third.finished && link.completed == 0)
        let back = try poll(80, done: true)
        precondition(back.phase == .listening && link.completed == 1)
        // A delayed stop from turn 3 must not silence the new turn.
        link.onEvent?(.userStarted)
        link.onEvent?(.userStopped)
        link.onEvent?(.replyStarted)
        link.onEvent?(.audio(audio))
        let cutCount = link.cuts.count
        let staleCut = try poll(80, cut: true)
        precondition(staleCut.phase == .speaking && !staleCut.pcm.isEmpty && link.cuts.count == cutCount)
        link.onEvent?(.userStarted)
        link.onEvent?(.userStopped)
        let thinking = try poll()
        // Stop during thinking, received after audio begins in the SAME turn.
        link.onEvent?(.replyStarted)
        link.onEvent?(.audio(audio))
        let earlyCut = try poll(0, cut: true)
        precondition(earlyCut.turn == thinking.turn && earlyCut.phase == .listening && earlyCut.pcm.isEmpty)
        let beforeRetry = link.cuts.count
        _ = relay.exchange(requestCopy!, watch: true)
        precondition(link.cuts.count == beforeRetry)
        link.onEvent?(.failed("offline"))
        let failure = try poll()
        precondition(failure.phase == .failed && failure.note == "offline" && !owner.busy && link.closed)
        precondition(relay.exchange(start, watch: true).phase == .failed)
        let other = UUID()
        _ = relay.exchange(.init(id: other, op: .open, serial: 0), watch: false)
        precondition(!owner.busy)
        _ = relay.exchange(.init(id: id, op: .end, serial: 10), watch: true)
        precondition(LiveSocket.current?.closed == false)
        let gap = relay.exchange(.init(id: other, op: .packet, serial: 2), watch: false)
        precondition(gap.phase == .failed && LiveSocket.current?.closed == true)
        print("Realtime relay · preflight, opening receipt, timing, audio dedup, missed reply, late interrupt, duplex, drain, overlap, barge-in, manual cutoff and closure OK")
    }
}
