import Foundation
@main enum XEMVoiceTests {
    static func main() throws {
        let id = UUID(), revision = UUID()
        let frame = XEMVoiceFrame(id: id, serial: 0, op: .open, model: "anthropic/claude", revision: revision)
        let bytes = try frame.encoded()
        let decoded = try XEMVoiceFrame.decode(bytes)
        precondition(frame == decoded && XEMVoiceFrame.accepts(bytes))
        precondition((try? PairedWire.decode(bytes, as: BridgeRequest.self)) == nil)
        var broken = bytes
        broken[0] = 0
        precondition((try? XEMVoiceFrame.decode(broken)) == nil)
        let pcm = Data(repeating: 13, count: 3840)
        let audio = XEMVoiceFrame(id: id, serial: 1, op: .audio, pcm: pcm)
        let packed = try audio.encoded()
        let unpacked = try XEMVoiceFrame.decode(packed)
        precondition(unpacked.pcm.count == pcm.count && packed.count < pcm.count)
        for b in [Data(), Data(count: 9), Data(count: 48002)] {
            precondition(!XEMVoiceFrame(id: id, serial: 1, op: .audio, pcm: b).valid)
        }
        for op: XEMVoiceOp in [.submit, .finish, .poll, .listen, .end, .reset] {
            precondition(!XEMVoiceFrame(id: id, serial: 3, op: op, pcm: pcm).valid)
            precondition(!XEMVoiceFrame(id: id, serial: 3, op: op, model: "other").valid)
        }
        let ok = XEMVoiceResult(audio, .answered, text: "天气", answer: "晴朗")
        let checked = try ok.checked(for: audio)
        precondition(checked == ok && (try? ok.checked(for: frame)) == nil)
        precondition((try? XEMVoiceResult(frame, .final, text: "").checked(for: frame)) == nil)
        precondition((try? XEMVoiceResult(frame, .failed, note: "错误").checked(for: frame)) == nil)
        var boundary = XEMVoiceBoundary()
        let quiet = Data(count: 3840)
        for _ in 1...50 { boundary.feed(quiet) }
        precondition(!boundary.hasWords && !boundary.canFinish)
        boundary.observe("你好")
        for _ in 1...25 { boundary.feed(pcm) }
        precondition(!boundary.canFinish && boundary.level > 0)
        for _ in 1...12 { boundary.feed(quiet) }
        precondition(!boundary.canFinish)
        boundary.observe("你好啊")
        boundary.feed(quiet)
        precondition(!boundary.canFinish)
        for _ in 1...9 { boundary.feed(quiet); boundary.observe("你好啊") }
        precondition(boundary.canFinish)
        boundary.feed(pcm)
        precondition(!boundary.canFinish)
        for _ in 1...563 { boundary.feed(quiet) }
        precondition(boundary.limitReached)
        print("通过 · 第三方语音协议隔离、回执、语音边界、续说与静音保护")
    }
}
