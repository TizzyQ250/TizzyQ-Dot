import Foundation

/// No networking, account access, persistence or model calls. Only visible text
/// from the selected branch is eligible to be previewed in the project editor.
enum ProjectContext {
    static let limit = 2_000
    static let fileLimit = 64 * 1024 * 1024
    static let home = URL(string: "https://chatgpt.com/")!

    struct Issue: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    private static func containsCredential(_ text: String) -> Bool {
        let pattern = #"(?i)(?:\bsk-(?:proj-|svcacct-|admin-)?[a-z0-9_-]{12,}|\bbearer\s+\S{10,}|\b(?:access_token|refresh_token|session-token|session_token|authorization|cookie)["']?\s*[:=]\s*\S{6,}|\beyJ[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}\.[a-z0-9_-]{8,})"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func validate(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= limit, value.utf8.count <= 16_384 else {
            throw Issue("请将资料精简到 2,000 字以内，避免过长的组合字符。")
        }
        guard !value.unicodeScalars.contains(where: {
            ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127
        }) else { throw Issue("请移除不可见的控制字符。") }
        guard !containsCredential(value) else {
            throw Issue("这段文字可能含有密钥或登录凭据，请删去后再使用。")
        }
        return value
    }

    /// Reconstruct a URL from a fixed host and validated path segments.
    /// Reject query strings, fragments, escapes that change the path, and userinfo.
    static func dotURL(_ input: String) -> URL? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "https://chatgpt.com/"
        guard raw.utf8.count <= 1_024, raw.lowercased().hasPrefix(prefix) else { return nil }
        var parts = raw.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true { parts.removeLast() }
        var path: [String] = []
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        for part in parts {
            guard let token = String(part).removingPercentEncoding, !token.isEmpty,
                  token.utf8.count <= 512, token.unicodeScalars.allSatisfy(allowed.contains),
                  !containsCredential(token) else { return nil }
            path.append(token)
        }
        switch path.count {
        case 2 where path[0] == "g" || path[0] == "c": break
        case 3 where path[0] == "g" && path[2] == "project": break
        case 4 where path[0] == "g" && path[2] == "c": break
        default: return nil
        }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "chatgpt.com"
        url.path = "/" + path.joined(separator: "/")
        guard let result = url.url, result.absoluteString.utf8.count <= 1_024 else { return nil }
        return result
    }

    enum Pick: String, CaseIterable, Sendable {
        case balanced = "首尾兼顾"
        case recent = "最近内容"
        case manual = "手选轮次"
    }

    struct Turn: Identifiable, Sendable {
        let id: Int
        let text: String
        let length: Int
        init(id: Int, visible: String) {
            self.id = id
            // Retain both ends of a very long turn. No choice can expose more
            // than 2,000 characters from either end.
            if visible.count > 2 * limit {
                text = String(visible.prefix(limit)) + "\n…\n" + visible.suffix(limit)
            } else { text = visible }
            length = text.count
        }

        func bookends(_ budget: Int) -> String {
            guard length > budget else { return text }
            let beginning = (budget - 3) / 3
            return String(text.prefix(beginning)) + "\n…\n" + text.suffix(budget - 3 - beginning)
        }
    }

    struct Conversation: Identifiable, Sendable {
        let id: Int
        let title: String
        let turns: [Turn]
        let clipped: Bool
        static let maximumPicks = 6

        var text: String { excerpt(.balanced) }

        private func latest(_ stream: ArraySlice<Turn>, budget: Int, markCut: Bool = true) -> String {
            var room = budget
            var result: [String] = []
            for turn in stream.reversed() {
                if !result.isEmpty { room -= 1 }
                guard room > 1 else { break }
                if turn.length > room {
                    let cut = markCut ? "…" : ""
                    result.append(cut + turn.text.suffix(room - cut.count))
                    break
                }
                result.append(turn.text)
                room -= turn.length
            }
            return result.reversed().joined(separator: "\n")
        }

        func excerpt(_ mode: Pick, selected: Set<Int> = []) -> String {
            guard let first = turns.first else { return "" }
            if mode == .manual {
                guard (1...Self.maximumPicks).contains(selected.count) else { return "" }
                let chosen = selected.sorted().compactMap { id -> Turn? in
                    guard (1...turns.count).contains(id) else { return nil }
                    return turns[id - 1]
                }
                guard chosen.count == selected.count else { return "" }
                let separators = chosen.indices.map { index in
                    index == 0 ? "" : (chosen[index].id == chosen[index - 1].id + 1 ? "\n" : "\n…\n")
                }
                // Short turns keep their complete text. Divide the remaining
                // space among long turns so an early selection never vanishes.
                var room = limit - separators.reduce(0) { $0 + $1.count }
                var sizes = Array(repeating: 0, count: chosen.count)
                let shortest = chosen.indices.sorted { chosen[$0].length < chosen[$1].length }
                for (position, index) in shortest.enumerated() {
                    sizes[index] = min(chosen[index].length, room / (chosen.count - position))
                    room -= sizes[index]
                }
                return chosen.indices.map { separators[$0] + chosen[$0].bookends(sizes[$0]) }.joined()
            }
            if !clipped || mode == .recent { return latest(turns[...], budget: limit) }
            guard turns.count > 1 else { return first.bookends(limit) }
            let tail = latest(turns.dropFirst(), budget: limit - 3 - min(650, first.length), markCut: false)
            let head = String(first.text.prefix(limit - 3 - tail.count))
            return head + "\n…\n" + tail
        }
    }

    struct Archive: Identifiable, Sendable {
        let id = UUID()
        let items: [Conversation]
        let skipped: Int
    }

    static func readFile(_ url: URL) throws -> Archive {
        guard url.isFileURL,
              url.lastPathComponent.range(of: #"^conversations(?:-[0-9]+)?\.json\z"#,
                                          options: [.regularExpression, .caseInsensitive]) != nil else {
            throw Issue("请解压 ChatGPT 数据导出包，选择 conversations.json 或 conversations-001.json 等分卷。")
        }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              (1...fileLimit).contains(size) else { throw Issue("每次可读一个不超过 64 MB 的非空普通文件。也可以直接粘贴资料。") }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let data = try input.read(upToCount: size + 1), data.count == size else {
            throw Issue("没有完整读到文件。请将文件下载到 iPhone 后重试。")
        }
        try Task.checkCancellation()
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Archive {
        guard !data.isEmpty, data.count <= fileLimit else { throw Issue("请选择不超过 64 MB 的数据分卷。") }
        do {
            return try JSONDecoder().decode(Index.self, from: data).archive
        } catch let issue as Issue { throw issue }
        catch is CancellationError { throw CancellationError() }
        catch { throw Issue("无法识别 ChatGPT 对话列表。请检查文件格式，或直接粘贴项目说明。") }
    }

    // Decode one conversation at a time. Discard each mapping after taking a
    // bounded preview. Neither file URLs nor raw export data enter the bridge.
    private struct Index: Decodable {
        let archive: Archive
        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            var items: [Conversation] = []
            var total = 0
            var bytes = 0
            while !list.isAtEnd {
                try Task.checkCancellation()
                total += 1
                guard total <= 20_000 else { throw Issue("这份列表超过两万条，请改用较小分卷或粘贴资料。") }
                let row = try list.superDecoder()
                guard let value = try? Export(from: row), let item = value.preview(index: total) else { continue }
                bytes += item.turns.reduce(item.title.utf8.count) { $0 + $1.text.utf8.count }
                guard bytes <= 24 * 1024 * 1024 else {
                    throw Issue("可预览的文字过多。请改用较小分卷或粘贴资料。")
                }
                items.append(item)
            }
            guard !items.isEmpty else { throw Issue("没有找到可读取的当前对话分支。请另选分卷或粘贴项目说明。") }
            archive = Archive(items: items, skipped: total - items.count)
        }
    }

    private struct Export: Decodable {
        let title: String?
        let current_node: String
        let mapping: [String: Node]

        func preview(index: Int) -> Conversation? {
            guard !current_node.isEmpty, mapping.count <= 50_000 else { return nil }
            var seen: Set<String> = []
            var cursor: String? = current_node
            var grouped: [String] = []
            var current: [String] = []
            while let id = cursor {
                // Do not guess another branch if the exported parent chain is invalid.
                guard !Task.isCancelled, seen.insert(id).inserted, let node = mapping[id],
                      node.id == nil || node.id == id else { return nil }
                cursor = node.parent
                guard let message = node.message, let label = message.label else { continue }
                let strings = message.content?.parts?.compactMap(\.value) ?? []
                let text = strings.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                // Check before any truncation, which could otherwise hide only
                // the beginning of an API key and expose its remaining bytes.
                current.append(label + (ProjectContext.containsCredential(text) ? "〔已略去可能含凭据的消息〕" : text))
                if message.author?.role == "user" {
                    grouped.append(current.reversed().joined(separator: "\n"))
                    current.removeAll(keepingCapacity: true)
                }
            }
            if !current.isEmpty { grouped.append(current.reversed().joined(separator: "\n")) }
            guard !grouped.isEmpty else { return nil }
            let rawTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawTitle.isEmpty || ProjectContext.containsCredential(rawTitle) ? "未命名对话" : String(rawTitle.prefix(120))
            let turns = grouped.reversed().enumerated().map { Turn(id: $0.offset + 1, visible: $0.element) }
            guard name.utf8.count <= 1_024, turns.allSatisfy({ $0.text.utf8.count <= 32_768 }) else { return nil }
            let length = turns.reduce(turns.count - 1) { $0 + $1.length }
            return Conversation(id: index, title: name, turns: turns, clipped: length > ProjectContext.limit)
        }
    }

    private struct Node: Decodable {
        let id: String?
        let parent: String?
        let message: Message?
    }

    private struct Message: Decodable {
        struct Author: Decodable { let role: String? }
        struct Metadata: Decodable {
            let is_visually_hidden_from_conversation: Bool?
            let is_user_system_message: Bool?
        }
        struct Part: Decodable {
            let value: String?
            init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
        }
        struct Content: Decodable {
            let content_type: String?
            let parts: [Part]?
        }
        let author: Author?
        let content: Content?
        let metadata: Metadata?
        let recipient: String?
        let channel: String?
        var label: String? {
            guard metadata?.is_visually_hidden_from_conversation != true, metadata?.is_user_system_message != true,
                  recipient == nil || recipient == "all", channel == nil || channel == "final",
                  content?.content_type == "text" || content?.content_type == "multimodal_text" else { return nil }
            switch author?.role {
            case "user": return "用户 · "
            case "assistant": return "GPT · "
            default: return nil
            }
        }
    }
}
