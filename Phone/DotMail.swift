import Foundation

/// One recipient only. This offline check cannot verify mailbox ownership,
/// account eligibility or delivery. Never interpret input as a mailto: URL.
/// https://help.openai.com/en/articles/20001732-set-up-and-use-your-dots-email
enum DotMail {
    static func address(_ raw: String) -> String? {
        guard raw.utf8.count <= 108,
              raw.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let parts = raw.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let handle = parts[0]
        guard (1...30).contains(handle.utf8.count),
              !handle.hasPrefix("."), !handle.hasSuffix("."), !handle.contains(".."),
              handle.utf8.allSatisfy({ identifierByte($0) || $0 == 46 }) else { return nil }
        let domain = parts[1].lowercased()
        if domain != "dotmail.com" {
            let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count == 3, labels[1] == "dotmail", labels[2] == "com" else { return nil }
            let slug = labels[0]
            guard (1...63).contains(slug.utf8.count),
                  !slug.hasPrefix("-"), !slug.hasSuffix("-"),
                  slug.utf8.allSatisfy(identifierByte) else { return nil }
        }
        return String(handle) + "@" + domain
    }

    private static func identifierByte(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
    }

    static func task(_ raw: String) -> String? {
        guard raw.utf8.count <= 4500,
              !raw.unicodeScalars.contains(where: {
                  ($0.value < 32 || (127...159).contains($0.value)) && ![9, 10, 13].contains($0.value)
              }) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...600).contains(text.count) else { return nil }
        return text
    }

    struct Draft: Identifiable {
        let id = UUID()
        let recipient: String
        let body: String
        init?(recipient: String, task: String) {
            guard let address = DotMail.address(recipient), let text = DotMail.task(task) else { return nil }
            self.recipient = address
            body = text
        }
    }
}
