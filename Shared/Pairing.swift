import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto   // Linux test harness only, using Apple's Swift Crypto
#endif

// Each side generates one ephemeral X25519 key per connection. Watch commits
// to its public key before Mac discloses its own key. No persistent pairing.
struct Pairing {
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    var publicKey: Data { secret.publicKey.rawRepresentation }
    var commitment: Data { Self.commit(publicKey) }
    static func commit(_ key: Data) -> Data { Data(SHA256.hash(data: key)) }

    func establish(peer: Data, onMac: Bool, kind: RemoteKind = .legacy) throws -> Channel {
        let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        guard peer != publicKey else { throw PairError.invalid }
        let shared = try secret.sharedSecretFromKeyAgreement(with: other)
        var transcript = onMac ? peer + publicKey : publicKey + peer
        // Changing a declared role in transit changes the code and both keys.
        // A device label is self-reported. It never grants control by itself.
        if kind != .legacy { transcript.append(kind.rawValue) }
        func derive(_ purpose: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                sharedInfo: Data("WristPad/1/\(purpose)".utf8), outputByteCount: 32)
        }
        let digits = derive("digits").withUnsafeBytes { bytes in
            bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        }
        let input = derive("watch-input")
        let status = derive("mac-status")
        return Channel(code: String(format: "%06u", digits),
                       send: onMac ? status : input, receive: onMac ? input : status)
    }
}

struct Channel {
    let code: String
    private let tx: SymmetricKey
    private let rx: SymmetricKey
    private var sent: UInt32 = 0
    private var seen: UInt32 = 0
    init(code: String, send: SymmetricKey, receive: SymmetricKey) {
        self.code = code
        tx = send
        rx = receive
    }

    // The payload is visible to nearby receivers. A truncated 88-bit HMAC
    // authenticates the direction, sequence and contents; never carry text.
    mutating func sign(_ message: Message) -> Data? {
        guard sent < UInt32.max else { return nil }
        sent += 1
        var counter = sent.bigEndian
        let body = withUnsafeBytes(of: &counter) { Data($0) } + message.payload
        return body + Data(HMAC<SHA256>.authenticationCode(for: body, using: tx).prefix(11))
    }

    mutating func verify(_ frame: Data) -> Message? {
        guard frame.count == 20 else { return nil }
        let body = frame.prefix(9)
        let signature = HMAC<SHA256>.authenticationCode(for: body, using: rx)
        var diff: UInt8 = 0
        for (a, b) in zip(signature.prefix(11), frame.suffix(11)) { diff |= a ^ b }
        guard diff == 0 else { return nil }
        let counter = body.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard counter > seen, let message = Message(payload: Data(body.suffix(5))) else { return nil }
        seen = counter
        return message
    }
}
