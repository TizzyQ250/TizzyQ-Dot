import Foundation

@main enum ProtocolTests {
    static func main() throws {
        let commands: [PadCommand] = [.click, .rightClick, .move(-11, 203),
            .move(.min, .max), .scroll(97), .scroll(.min), .previous, .next, .space]
        for _ in 0..<64 {
            let watch = Pairing(), mac = Pairing()
            var w = try watch.establish(peer: mac.publicKey, onMac: false)
            var m = try mac.establish(peer: watch.publicKey, onMac: true)
            precondition(w.code.count == 6 && m.code == w.code && w.code.allSatisfy { $0.isNumber })
            var parts = KeyParts()
            let packets = KeyParts.split(watch.commitment, start: 1)
            let partial = try parts.accept(packets[0], start: 1)
            let complete = try parts.accept(packets[1], start: 1)
            precondition(partial == nil && complete == Pairing.commit(watch.publicKey))
            do {
                _ = try parts.accept(packets[1], start: 1)
                fatalError("Out-of-order part accepted")
            } catch {}
            for message: Message in [.pending, .approved, .permissionNeeded] {
                let frame = m.sign(message)!
                precondition(w.verify(frame) == message)
            }
            for message in commands.map(Message.action) + [.ping, .end] {
                let frame = w.sign(message)!
                precondition(frame.count == 20 && w.verify(frame) == nil)
                for index in 0..<20 {
                    var bad = frame
                    bad[index] ^= 0x40
                    precondition(m.verify(bad) == nil)
                }
                precondition(m.verify(frame.dropLast()) == nil)
                precondition(m.verify(frame) == message && m.verify(frame) == nil)
            }
            let skipped = w.sign(.ping)!, newer = w.sign(.ping)!
            precondition(m.verify(newer) == .ping && m.verify(skipped) == nil)
            var other = try Pairing().establish(peer: watch.publicKey, onMac: true)
            precondition(other.verify(newer) == nil)
        }
        precondition(Message(payload: Data([12, 4, 0, 0, 0])) == nil)
        precondition(Message(payload: Data([99, 0, 0, 0, 0])) == nil)
        var queue = CommandQueue()
        for cmd: PadCommand in [.move(1, 2), .move(2, -2), .click, .scroll(11), .scroll(2)] {
            precondition(queue.add(cmd))
        }
        precondition(queue.first == .move(3, 0))
        queue.consume()
        precondition(queue.first == .click)
        queue.consume()
        precondition(queue.first == .scroll(13))
        queue.consume()
        precondition(queue.first == nil)
        for _ in 0..<24 { precondition(queue.add(.click)) }
        precondition(!queue.add(.rightClick))
        print("通过 · 64 轮双向密钥协商、六位配对码、消息完整性、防重放、指令队列")
    }
}
