import Foundation

/// Independent mono IMA ADPCM blocks on the WatchConnectivity hop only.
/// All 16-bit integers are little-endian. No predictor or audio survives a packet.
/// A1 | frame count | initial PCM16 | step index | low nibble first | CRC-16
enum WristCodec {
    private static let limit = 24_000
    private static let version: UInt8 = 0xA1
    private static let invalid = AssistantIssue("语音片段损坏，请重新连接手表和 iPhone。")
    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024,
        3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]
    private static let adjustment = [-1, -1, -1, -1, 2, 4, 6, 8]

    private struct State {
        var sample: Int
        var index: Int

        mutating func compress(_ next: Int) -> UInt8 {
            let step = steps[index]
            var error = abs(next - sample)
            var code = next < sample ? 8 : 0
            if error >= step { code |= 4; error -= step }
            if error >= step >> 1 { code |= 2; error -= step >> 1 }
            if error >= step >> 2 { code |= 1 }
            advance(code)
            return UInt8(code)
        }

        // Encoder and decoder advance from the same reconstructed sample.
        mutating func advance(_ code: Int) {
            let step = steps[index]
            var delta = step >> 3
            if code & 4 != 0 { delta += step }
            if code & 2 != 0 { delta += step >> 1 }
            if code & 1 != 0 { delta += step >> 2 }
            sample = min(32_767, max(-32_768, sample + ((code & 8) == 0 ? delta : -delta)))
            index = min(88, max(0, index + adjustment[code & 7]))
        }
    }

    static func encode(_ pcm: Data) throws -> Data {
        guard !pcm.isEmpty else { return Data() }
        guard pcm.count <= limit * 2, pcm.count.isMultiple(of: 2) else { throw invalid }
        return pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let count = raw.count / 2
            func sample(_ n: Int) -> Int {
                let bits = UInt16(raw[2 * n]) | UInt16(raw[2 * n + 1]) << 8
                return Int(Int16(bitPattern: bits))
            }
            let first = sample(0)
            let change = count > 1 ? abs(sample(1) - first) : 0
            // Seed from the first change to avoid a ramp-up at block boundaries.
            let seed = steps.firstIndex { $0 >= change } ?? 88
            var state = State(sample: first, index: seed)
            var block = [version, UInt8(truncatingIfNeeded: count), UInt8(count >> 8), raw[0], raw[1], UInt8(seed)]
            block.reserveCapacity(8 + count / 2)
            for i in stride(from: 1, to: count, by: 2) {
                var pair = state.compress(sample(i))
                if i + 1 < count { pair |= state.compress(sample(i + 1)) << 4 }
                block.append(pair)
            }
            let crc = checksum(block)
            block.append(UInt8(truncatingIfNeeded: crc))
            block.append(UInt8(crc >> 8))
            return Data(block)
        }
    }

    static func decode(_ packet: Data) throws -> Data {
        guard !packet.isEmpty else { return Data() }
        guard (8...8 + limit / 2).contains(packet.count) else { throw invalid }
        return try packet.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let count = Int(raw[1]) | Int(raw[2]) << 8
            let index = Int(raw[5])
            let crc = UInt16(raw[raw.count - 2]) | UInt16(raw[raw.count - 1]) << 8
            guard raw[0] == version, (1...limit).contains(count), index < steps.count,
                  raw.count == 8 + count / 2,
                  !count.isMultiple(of: 2) || raw[raw.count - 3] & 0xF0 == 0,
                  checksum(raw.dropLast(2)) == crc else { throw invalid }
            let first = Int16(bitPattern: UInt16(raw[3]) | UInt16(raw[4]) << 8)
            var state = State(sample: Int(first), index: index)
            var pcm = [raw[3], raw[4]]
            pcm.reserveCapacity(count * 2)
            for i in 1..<count {
                let pair = raw[6 + (i - 1) / 2]
                state.advance(Int(i.isMultiple(of: 2) ? pair >> 4 : pair & 0x0F))
                let sample = UInt16(bitPattern: Int16(state.sample))
                pcm.append(UInt8(truncatingIfNeeded: sample))
                pcm.append(UInt8(sample >> 8))
            }
            return Data(pcm)
        }
    }

    // CRC-16/CCITT-FALSE catches corruption. Authentication is provided by the paired transport.
    private static let table: [UInt16] = (0..<256).map { byte in
        var value = UInt16(byte) << 8
        for _ in 0..<8 { value = (value << 1) ^ ((value & 0x8000 == 0) ? 0 : 0x1021) }
        return value
    }

    private static func checksum<Bytes: Sequence>(_ bytes: Bytes) -> UInt16 where Bytes.Element == UInt8 {
        var crc = UInt16.max
        for byte in bytes { crc = (crc << 8) ^ table[Int(UInt8(crc >> 8) ^ byte)] }
        return crc
    }
}
