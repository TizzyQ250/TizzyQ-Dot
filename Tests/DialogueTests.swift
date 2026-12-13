import Foundation

@main enum DialogueTests {
    static func main() throws {
        let nonce = UUID()
        let probe = try PairedWire.encode(DeviceEcho(kind: .challenge, nonce: nonce, version: "3.5.0 (9)"))
        let echo = DeviceEcho.answer(probe)!
        precondition(DeviceEcho.verify(echo, nonce: nonce) == DeviceEcho.release)
        precondition(DeviceEcho.verify(probe, nonce: nonce) == nil)
        precondition(DeviceEcho.verify(echo, nonce: UUID()) == nil)
        precondition(DeviceEcho.answer(echo) == nil && DeviceEcho.answer(Data(count: 512)) == nil)
        let fake = try PairedWire.encode(DeviceEcho(kind: .reply, nonce: nonce, version: "请登录"))
        precondition(DeviceEcho.verify(fake, nonce: nonce) == nil)
        let invite = try PairedWire.encode(BridgeRequest(.chatGPTPage))
        let decoded = try PairedWire.decode(invite, as: BridgeRequest.self)
        precondition(decoded.operation == .chatGPTPage && decoded.text.isEmpty && decoded.history.isEmpty)
        precondition(DeviceEcho.answer(invite) == nil)
        precondition(PromptRules.instruction(web: true).contains("本次需要检索网络"))
        let q = try PromptRules.question("  联网查：SwiftUI 简介  ")
        precondition(PromptRules.isWeb(q) && !PromptRules.isWeb("请告诉我联网查是什么意思"))
        for bad in ["", "  ", "联网查： ", String(repeating:"长", count:601)] {
            precondition((try? PromptRules.question(bad)) == nil)
        }
        precondition((try? PromptRules.model("https://example.invalid")) == nil)
        precondition(ChatSource(title: "例", url: "file:///invalid") == nil)
        precondition(ChatSource(title: "例", url: "https://name:pw@example.org") == nil)
        let verified = ChatSource(title: "", url: "https://example.org/")!
        precondition(verified.title == "example.org")
        let turn = ChatTurn(question: String(repeating: "问", count: 600),
                            answer: String(repeating: "答", count: 2000), sources: [verified])
        let req = BridgeRequest(.ask, text: q, history: Array(repeating: turn, count: 8))
        let encoded = try PairedWire.encode(req)
        let roundTrip = try PairedWire.decode(encoded, as: BridgeRequest.self)
        precondition(roundTrip.id == req.id && roundTrip.text == q && roundTrip.history.count == 8)
        precondition(roundTrip.history[0].sources.isEmpty && roundTrip.history[3].answer.count == 550)
        precondition((try? PairedWire.decode(Data(repeating: 0, count: 102400), as: BridgeReply.self)) == nil)
        let history = (0..<65).map { i in
            ChatTurn(question: "\(i)" + String(repeating: "🌈", count: 585),
                     answer: String(repeating: "🪽猫", count: 900), sources: [verified])
        }
        for depth in PromptRules.windows {
            var packet = BridgeRequest(.ask, text: String(repeating: "🧡", count: 600),
                                       history: ChatTurn.context(history, for: "继续", limit: depth))
            packet.profile = UUID().uuidString
            let encoded = try PairedWire.encode(packet)
            let copy = try PairedWire.decode(encoded, as: BridgeRequest.self)
            precondition(copy.history.count == depth && copy.history.last?.id == history.last?.id)
            precondition(copy.history.first?.id == history[65 - depth].id)
            precondition(copy.history.allSatisfy { !$0.answer.isEmpty && $0.sources.isEmpty })
            precondition(encoded.count < 48 * 1024)
        }
        let web = ChatTurn(question: "联网查：新闻", answer: "网页")
        precondition(ChatTurn.context([web,turn], for: "继续", limit: 16).count == 1)
        precondition(ChatTurn.context([web,turn], for: "联网查：追问", limit: 16).first?.id == web.id)
        precondition(ChatTurn.context([web,turn], for: "继续", limit: 16).first?.id == turn.id)
        for length in [1, PairedWire.clipSize, PairedWire.clipSize + 1, 589_321, PairedWire.audioLimit] {
            var clip = MediaAssembly()
            let bytes = Data((0..<length).map { UInt8(truncatingIfNeeded: $0) })
            var ready = false
            while !ready {
                let r = BridgeReply.audio(req.id, bytes, offset: clip.data.count)
                let packet = try PairedWire.encode(r)
                let p = try PairedWire.decode(packet, as: BridgeReply.self)
                ready = try clip.append(p)
                precondition((try? clip.append(p)) == nil)
            }
            precondition(clip.data == bytes)
        }
        precondition(BridgeReply.audio(req.id, Data([1]), offset: -1).state == .failed)
        let preview = Data((0..<PairedWire.previewLimit).map { UInt8(truncatingIfNeeded: $0) })
        var art = MediaAssembly(image: true)
        var failed = MediaAssembly()
        let first = BridgeReply.binary(req.id, preview, offset: 0, image: true)
        precondition((try? failed.append(first)) == nil)
        precondition((try? art.append(BridgeReply.audio(req.id, preview, offset: 0))) == nil)
        while art.data.count < preview.count {
            let next = BridgeReply.binary(req.id, preview, offset: art.data.count, image: true)
            let bytes = try PairedWire.encode(next)
            let done = try art.append(PairedWire.decode(bytes, as: BridgeReply.self))
            precondition(done == (art.data.count == preview.count))
            precondition((try? art.append(next)) == nil)
        }
        precondition(art.data == preview)
        precondition(BridgeReply.binary(req.id, preview + Data([0]), offset: 0, image: true).state == .failed)
        print("通过 · 手表双向回执与网页接续、图片预览分片、媒体隔离、问题边界、上下文、来源校验和手机手表语音分片")
    }
}
