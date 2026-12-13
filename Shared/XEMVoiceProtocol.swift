import Foundation

// A distinct binary prefix keeps voice traffic out of OpenAI LiveFrame, Codex
// and XEM's existing, manually reviewed text protocol. No credentials or URL.
enum XEMVoiceOp: String, Codable { case open, listen, audio, finish, submit, poll, reset, end }
enum XEMVoiceState: String, Codable { case idle, listening, finishing, final, thinking, answered, failed }
enum XEMVoicePhase: String { case idle, connecting, listening, hearing, finishing, thinking, speaking, paused, failed, ended }

struct XEMVoiceFrame: Codable, Equatable {
    let id: UUID
    let serial: Int
    let op: XEMVoiceOp
    var model = ""
    var revision: UUID?
    var pcm = Data()

    private static let magic = Data([0x58,0x56,0x4d,1])
    static func accepts(_ data: Data) -> Bool { data.starts(with: magic) }
    var valid: Bool {
        guard (0...50_000).contains(serial) else { return false }
        if op == .open {
            return serial == 0 && !model.isEmpty && model.utf8.count <= 256 && revision != nil && pcm.isEmpty
        }
        return serial > 0 && model.isEmpty && revision == nil &&
            (op == .audio ? (!pcm.isEmpty && pcm.count <= 48_000 && pcm.count.isMultiple(of: 2)) : pcm.isEmpty)
    }

    func encoded() throws -> Data {
        guard valid else { throw Self.invalid }
        var packet = self
        packet.pcm = try WristCodec.encode(pcm)
        return Self.magic + (try PairedWire.encode(packet))
    }
    static func decode(_ data: Data) throws -> Self {
        guard accepts(data), data.count <= PairedWire.maxPacket else { throw invalid }
        var packet = try PairedWire.decode(Data(data.dropFirst(magic.count)), as: Self.self)
        packet.pcm = try WristCodec.decode(packet.pcm)
        guard packet.valid else { throw invalid }
        return packet
    }
    static let invalid = AssistantIssue("语音助手数据不匹配，请检查两端版本并重新接通。")
}

struct XEMVoiceResult: Codable, Equatable {
    let id: UUID
    let serial: Int
    var state: XEMVoiceState
    var text = ""
    var answer = ""
    var note = ""

    init(_ frame: XEMVoiceFrame, _ state: XEMVoiceState, text: String = "", answer: String = "", note: String = "") {
        self.id = frame.id
        self.serial = frame.serial
        self.state = state
        self.text = text
        self.answer = answer
        self.note = note
    }

    func checked(for frame: XEMVoiceFrame) throws -> Self {
        guard frame.id == id, frame.serial == serial, text.unicodeScalars.count <= 600,
              answer.unicodeScalars.count <= 1800, note.count <= 600,
              (state == .answered) == !answer.isEmpty,
              (state != .final && state != .thinking && state != .answered) || !text.isEmpty else {
            throw XEMVoiceFrame.invalid
        }
        if state == .failed { throw AssistantIssue(note.isEmpty ? "通话已结束，请重新连接。" : note) }
        return self
    }
}

/// Silence detection uses captured audio time. Network stalls and authorization
/// prompts cannot finish a question. A transcript is required before finishing.
struct XEMVoiceBoundary {
    private(set) var samples = 0
    private var lastLoud = 0
    private var lastChange = 0
    private var previous = ""
    private var floor = 0.002
    private(set) var level = 0.0
    var hasWords: Bool { !previous.isEmpty }
    var limitReached: Bool { samples >= 45 * 24_000 }
    var canFinish: Bool {
        hasWords && samples - lastLoud >= 24_000 && samples - lastChange >= 18_000
    }
    mutating func observe(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty && value != previous { previous = value; lastChange = samples }
    }
    mutating func feed(_ data: Data) {
        guard !data.isEmpty, data.count.isMultiple(of: 2) else { return }
        let count = data.count / 2
        let rms = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Double in
            var squares = 0.0
            for index in stride(from: 0, to: raw.count, by: 2) {
                let bits = UInt16(raw[index]) | UInt16(raw[index + 1]) << 8
                let sample = Double(Int16(bitPattern: bits)) / 32768
                squares += sample * sample
            }
            return (squares / Double(count)).squareRoot()
        }
        samples += count
        level = min(1, rms * 13)
        if rms > max(0.008, floor * 2.6) { lastLoud = samples }
        if rms < floor * 3 || !hasWords {
            floor = min(0.018, 0.94 * floor + 0.06 * min(0.02, rms))
        }
    }
}
