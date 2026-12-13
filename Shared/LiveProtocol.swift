import Foundation

enum LivePhase: String, Codable {
    case idle, connecting, listening, hearing, thinking, speaking, failed
}

enum LiveOp: String, Codable {
    case check, open, packet, cut, receipt, end
}

// The watch has a single outstanding exchange. If a reply is lost, a receipt
// query carries no audio and cannot open a session. A retry for a missing block
// must use the same serial. The phone submits each block at most once.
struct LiveFrame: Codable {
    let id: UUID
    let op: LiveOp
    let serial: Int
    var epoch = 0
    var playedMS = 0
    var drained = false
    var pcm = Data()
    // One turn covers speech, generation and playback, even across epoch changes.
    var turn: Int?

    func encoded() throws -> Data {
        var copy = self
        copy.pcm = try WristCodec.encode(pcm)
        return try PairedWire.encode(copy)
    }

    static func decode(_ data: Data) throws -> LiveFrame {
        var frame = try PairedWire.decode(data, as: LiveFrame.self)
        frame.pcm = try WristCodec.decode(frame.pcm)
        return frame
    }
}

struct LiveUpdate: Codable {
    let id: UUID
    let serial: Int
    let phase: LivePhase
    var epoch = 0
    var finished = false
    var usingProject = false
    var user = ""
    var reply = ""
    var note = ""
    var pcm = Data()
    var turn: Int?

    static func failed(_ frame: LiveFrame, _ note: String) -> LiveUpdate {
        LiveUpdate(id: frame.id, serial: frame.serial, phase: .failed, note: note)
    }

    func encoded() throws -> Data {
        var copy = self
        copy.pcm = try WristCodec.encode(pcm)
        return try PairedWire.encode(copy)
    }

    static func decode(_ data: Data) throws -> LiveUpdate {
        var update = try PairedWire.decode(data, as: LiveUpdate.self)
        update.pcm = try WristCodec.decode(update.pcm)
        return update
    }
}
