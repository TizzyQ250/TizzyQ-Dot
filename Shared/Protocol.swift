import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

enum Radio {
    static let service = CBUUID(string: "4C87764B-A4C2-419B-A136-38EA1471E801")
    static let key     = CBUUID(string: "4C87764B-A4C2-419B-A136-38EA1471E802")
    static let status  = CBUUID(string: "4C87764B-A4C2-419B-A136-38EA1471E803")
    static let hello   = CBUUID(string: "4C87764B-A4C2-419B-A136-38EA1471E805")
    static let input   = CBUUID(string: "4C87764B-A4C2-419B-A136-38EA1471E804")
}
#endif

// The optional hello characteristic lets 3.5 peers bind the declared device
// class to the session. Legacy peers continue using the unmodified key frames.
enum RemoteKind: UInt8 {
    case legacy = 0, watch = 1, phone = 2

    static var local: RemoteKind {
        #if os(iOS)
        return .phone
        #else
        return .watch
        #endif
    }

    var title: String {
        switch self {
        case .legacy: return "配对设备"
        case .watch: return "Apple Watch"
        case .phone: return "iPhone"
        }
    }
}

enum PadCommand: Equatable {
    case move(Int16, Int16), scroll(Int16), click, rightClick, previous, next, space

    var title: String {
        switch self {
        case .move: return "移动指针"
        case .scroll: return "滚动"
        case .click: return "单击"
        case .rightClick: return "右键"
        case .previous: return "上一页"
        case .next: return "下一页"
        case .space: return "空格"
        }
    }
    var continuous: Bool {
        switch self {
        case .move, .scroll: return true
        default: return false
        }
    }
}

// Keep the authenticated frame within the 20-byte minimum ATT payload.
enum Message: Equatable {
    case pending, approved, permissionNeeded, ping, end, action(PadCommand)

    var payload: Data {
        func pack(_ id: UInt8, _ a: Int16 = 0, _ b: Int16 = 0) -> Data {
            Data([id, UInt8(truncatingIfNeeded: a), UInt8(truncatingIfNeeded: a >> 8),
                  UInt8(truncatingIfNeeded: b), UInt8(truncatingIfNeeded: b >> 8)])
        }
        switch self {
        case .pending: return pack(1)
        case .approved: return pack(2)
        case .permissionNeeded: return pack(3)
        case .ping: return pack(4)
        case .end: return pack(5)
        case .action(.move(let x, let y)): return pack(10, x, y)
        case .action(.scroll(let y)): return pack(11, y)
        case .action(.click): return pack(12)
        case .action(.rightClick): return pack(13)
        case .action(.previous): return pack(14)
        case .action(.next): return pack(15)
        case .action(.space): return pack(16)
        }
    }

    init?(payload: Data) {
        let p = Array(payload)
        guard p.count == 5 else { return nil }
        let x = Int16(p[1]) | (Int16(p[2]) << 8)
        let y = Int16(p[3]) | (Int16(p[4]) << 8)
        switch p[0] {
        case 1: self = .pending
        case 2: self = .approved
        case 3: self = .permissionNeeded
        case 4: self = .ping
        case 5: self = .end
        case 10: self = .action(.move(x, y))
        case 11: self = .action(.scroll(x))
        case 12: self = .action(.click)
        case 13: self = .action(.rightClick)
        case 14: self = .action(.previous)
        case 15: self = .action(.next)
        case 16: self = .action(.space)
        default: return nil
        }
        guard self.payload == payload else { return nil }
    }
}

// Keys are 32 bytes. Two short writes work even before MTU negotiation completes.
struct KeyParts {
    private var partial = Data()
    static func split(_ key: Data, start: UInt8) -> [Data] {
        precondition(key.count == 32)
        return [Data([start]) + key.prefix(16), Data([start + 1]) + key.suffix(16)]
    }

    mutating func accept(_ data: Data, start: UInt8) throws -> Data? {
        guard data.count == 17, data.first == start + (partial.isEmpty ? 0 : 1) else {
            throw PairError.invalid
        }
        partial.append(data.dropFirst())
        if partial.count == 32 {
            defer { partial = Data() }
            return partial
        }
        return nil
    }
}
enum PairError: Error { case invalid }

// Group adjacent deltas only. A click must land after all preceding motion.
struct CommandQueue {
    private var items: [PadCommand] = []
    var first: PadCommand? { items.first }
    mutating func add(_ command: PadCommand) -> Bool {
        switch (items.last, command) {
        case (.move(let x, let y)?, .move(let dx, let dy)):
            items[items.count - 1] = .move(Int16(clamping: Int(x) + Int(dx)), Int16(clamping: Int(y) + Int(dy)))
        case (.scroll(let a)?, .scroll(let b)):
            items[items.count - 1] = .scroll(Int16(clamping: Int(a) + Int(b)))
        default:
            guard items.count < 24 else { return false }
            items.append(command)
        }
        return true
    }
    mutating func consume() { if !items.isEmpty { items.removeFirst() } }
}
