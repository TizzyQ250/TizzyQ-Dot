import Foundation

@main enum CodecTests {
    static func pack(_ samples: [Int16]) -> Data {
        var result = Data()
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            result.append(UInt8(truncatingIfNeeded: bits))
            result.append(UInt8(bits >> 8))
        }
        return result
    }

    static func main() throws {
        let reference = pack([0, 1, 4, 8, 15, 27, 47])
        // Six IMA codes 1...6, increasing step indices, checksum calculated independently.
        let known = Data([0xA1,7,0,0,0,0,0x21,0x43,0x65,0x6D,0xF9])
        let encoded = try WristCodec.encode(reference)
        let decoded = try WristCodec.decode(known)
        precondition(encoded == known && decoded == reference)
        let empty = try WristCodec.decode(WristCodec.encode(Data()))
        precondition(empty.isEmpty)
        for invalid in [Data([0]), Data(count: 3), Data(count: 48_002)] {
            precondition((try? WristCodec.encode(invalid)) == nil)
        }
        for invalid in [known.dropLast(), known.dropFirst(), Data(count: 12_009),
                        // Valid checksums with nonzero padding or invalid step index.
                        Data([0xA1,2,0,0,0,0,0xF0,0xFF,0xE8]),
                        Data([0xA1,1,0,0,0,89,0x15,0xCB])] {
            precondition((try? WristCodec.decode(invalid)) == nil)
        }
        for byte in known.indices {
            for bit in 0..<8 {
                var broken = known
                broken[byte] ^= UInt8(1) << bit
                precondition((try? WristCodec.decode(broken)) == nil)
            }
        }
        let negative = pack([-32768,32767,-32768,32767,-32768])
        for count in [1,2,3,23,1024,1920,23999,24000] {
            let silence = Data(count: count * 2)
            let quiet = try WristCodec.encode(silence)
            let result = try WristCodec.decode(quiet)
            precondition(result == silence && quiet.count == 8 + count / 2)
            let pcm = pack((0..<count).map { $0.isMultiple(of: 2) ? Int16.min : Int16.max })
            let raw = (Data([0x55]) + pcm).dropFirst()
            let damaged = try WristCodec.encode(negative)
            let full = try WristCodec.encode(raw)
            let copy = try WristCodec.decode((Data([0x55]) + full).dropFirst())
            let independent = try WristCodec.encode(negative)
            precondition(damaged == independent && copy.count == pcm.count && copy.prefix(2) == pcm.prefix(2))
        }

        let wave: [Int16] = (0..<1920).map { index in
            let t = Double(index) * 2 * Double.pi / 24_000
            let base: Double = 12000 * sin(220 * t)
            let mid: Double = 4400 * sin(880 * t)
            let high: Double = 2000 * sin(1760 * t)
            return Int16(base + mid + high)
        }
        let packet = try WristCodec.encode(pack(wave))
        let out = try WristCodec.decode(packet)
        precondition(packet.count == 968 && out.count == 3840)
        var signal = 0.0, noise = 0.0
        for (i, expected) in wave.enumerated() {
            let bits = UInt16(out[i * 2]) | UInt16(out[i * 2 + 1]) << 8
            let delta = Double(Int16(bitPattern: bits)) - Double(expected)
            signal += Double(expected) * Double(expected)
            noise += delta * delta
        }
        let ratio = 10 * log10(signal / noise)
        precondition(ratio > 30)
        print("通过 · 独立 IMA 语音帧、边界、校验、错位字节、静音、满幅与波形保真度，80 毫秒 3840 → 968 字节，测试信噪比约 \(Int(ratio)) dB")
    }
}
