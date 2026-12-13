import Foundation

/// A main-chat transcript. Drafts and the decision to keep a chat only in
/// memory are intentionally absent from the archive format.
struct ConversationRecord: Identifiable, Equatable, Codable {
    let id: UUID
    fileprivate var name: String
    fileprivate(set) var model: String
    fileprivate(set) var updated: Date
    fileprivate(set) var turns: [ChatTurn]
    fileprivate(set) var draft = ""
    fileprivate(set) var isStored = true

    private enum CodingKeys: String, CodingKey { case id, name, model, updated, turns }

    var title: String {
        if !name.isEmpty { return name }
        let hint = turns.first?.question ?? ""
        let compact = hint.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return compact.isEmpty ? "未发送的草稿" : String(compact.prefix(36))
    }
}

/// Single local writer per application window. No networking, system keychain
/// reads, background synchronization, autosending, or loading a "last chat".
struct ConversationHistory {
    private struct Archive: Codable {
        let version: Int
        let records: [ConversationRecord]
    }

    enum Problem: LocalizedError {
        case unreadable, saveFailed, tooLarge, invalidName, missing, restricted, newIDRequired
        var errorDescription: String? {
            switch self {
            case .unreadable: return "本机历史暂时无法读取。请解锁后重试，原文件已保留。"
            case .saveFailed: return "无法更新本机历史。请检查设备解锁状态和可用空间。"
            case .tooLarge: return "本机历史空间已满。请自行删除不需要的对话再试。"
            case .invalidName: return "标题请填写 1 至 48 字，并移除密钥或登录凭据。"
            case .missing: return "找不到这段对话，请重新打开历史记录。"
            case .restricted: return "检测到敏感内容或其他窗口的消息，本轮未保存。"
            case .newIDRequired: return "本次保存方式已更改，请先新建对话。"
            }
        }
    }

    private let file: URL?
    private(set) var items: [ConversationRecord] = []
    private(set) var loaded = false
    private static let limit = 4 * 1024 * 1024
    private static let maximumChats = 100

    init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("TizzyQDot", isDirectory: true)
            .appendingPathComponent("Conversations-v1.plist")
    }

    /// Supply a dedicated, application-owned directory for alternate stores.
    init(file: URL) { self.file = file }

    func item(_ id: UUID) -> ConversationRecord? { items.first { $0.id == id } }

    func matching(_ query: String) -> [ConversationRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        return items.filter { item in
            item.title.localizedCaseInsensitiveContains(needle) ||
            item.turns.contains { $0.question.localizedCaseInsensitiveContains(needle) ||
                                   $0.answer.localizedCaseInsensitiveContains(needle) }
        }
    }

    // A Unicode word boundary would miss keys immediately following Chinese text.
    private static let credential = try? NSRegularExpression(
        pattern: #"(?i)(?<![a-z0-9])(?:sk-(?:proj-|ant-|svcacct-|admin-)?[a-z0-9_-]{12,}|github_pat_[a-z0-9_]{10,}|gh[oprsu]_[a-z0-9_]{12,}|bearer\s+\S{12,})|-----BEGIN (?:RSA |EC )?PRIVATE KEY-----"#
    )
    static func clean(_ line: String) -> Bool {
        guard let credential else { return false }
        let bounds = NSRange(location: 0, length: line.utf16.count)
        return credential.firstMatch(in: line, range: bounds) == nil
    }

    private static func valid(_ record: ConversationRecord) -> Bool {
        guard (1...32).contains(record.turns.count),
              record.updated.timeIntervalSinceReferenceDate.isFinite,
              !record.model.isEmpty, record.model.utf8.count <= 256,
              record.name.count <= 48, record.name.utf8.count <= 600,
              clean(record.model), clean(record.name),
              Set(record.turns.map(\.id)).count == record.turns.count else { return false }
        return record.turns.allSatisfy { turn in
            !turn.question.isEmpty && turn.question.count <= 600 && turn.question.utf8.count <= 4_500 &&
            !turn.answer.isEmpty && turn.answer.count <= 1_800 && turn.answer.utf8.count <= 32_768 &&
            !PromptRules.isWeb(turn.question.trimmingCharacters(in: .whitespacesAndNewlines)) &&
            turn.sources.isEmpty && clean(turn.question) && clean(turn.answer)
        }
    }

    mutating func load() throws {
        guard !loaded else { return }
        guard let file else { throw Problem.unreadable }
        do {
            let data: Data
            do {
                let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let length = values.fileSize, length <= Self.limit else { throw Problem.unreadable }
                data = try Data(contentsOf: file)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                loaded = true
                return
            }
            guard data.count <= Self.limit else { throw Problem.unreadable }
            let value = try PropertyListDecoder().decode(Archive.self, from: data)
            guard value.version == 1, value.records.count <= Self.maximumChats,
                  value.records.allSatisfy(Self.valid),
                  Set(value.records.map(\.id)).count == value.records.count else { throw Problem.unreadable }
            items = value.records.sorted { $0.updated > $1.updated }
            loaded = true
        } catch { throw Problem.unreadable }
    }

    private mutating func commit(_ next: [ConversationRecord]) throws {
        guard loaded, let file else { throw Problem.unreadable }
        guard next.count <= Self.maximumChats else { throw Problem.tooLarge }
        let persisted = next.filter { $0.isStored && !$0.turns.isEmpty }
        if persisted == items.filter({ $0.isStored && !$0.turns.isEmpty }) {
            items = next
            return
        }
        if persisted.isEmpty {
            try removeArchive()
            items = next
            return
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(Archive(version: 1, records: persisted))
        guard bytes.count <= Self.limit else { throw Problem.tooLarge }
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            #if canImport(Darwin)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try directory.setResourceValues(flags)
            #endif
            #if os(iOS)
            try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try bytes.write(to: file, options: [.atomic])
            #endif
        } catch { throw Problem.saveFailed }
        items = next
    }

    /// Call only after an ordinary, non-project exchange finishes. Never silently
    /// upgrade a temporary chat to a permanently stored one.
    mutating func record(id: UUID, model: String, turns: [ChatTurn], save: Bool) throws {
        try load()
        let existing = item(id)
        if let existing, !existing.turns.isEmpty, existing.isStored != save { throw Problem.newIDRequired }
        let record = ConversationRecord(id: id, name: existing?.name ?? "", model: model,
                                        updated: Date(), turns: Array(turns.suffix(32)), isStored: save)
        guard Self.valid(record) else { throw Problem.restricted }
        try commit([record] + items.filter { $0.id != id })
    }

    /// Stash an unsent ordinary draft while changing windows. A draft never
    /// becomes a title or goes into a file, even for an existing saved chat.
    mutating func draft(_ text: String, id: UUID, model: String, save: Bool) {
        guard loaded else { return }
        if let i = items.firstIndex(where: { $0.id == id }) {
            if text.isEmpty && items[i].turns.isEmpty { items.remove(at: i) }
            else { items[i].draft = text }
        } else if !text.isEmpty && items.count < Self.maximumChats {
            items.insert(ConversationRecord(id: id, name: "", model: model, updated: Date(),
                                            turns: [], draft: text, isStored: save), at: 0)
        }
    }

    mutating func rename(_ id: UUID, to name: String) throws {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw Problem.missing }
        let label = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !label.isEmpty, label.count <= 48, label.utf8.count <= 600, Self.clean(label)
        else { throw Problem.invalidName }
        var next = items
        next[i].name = label
        try commit(next)
    }

    mutating func delete(_ id: UUID) throws {
        guard items.contains(where: { $0.id == id }) else { throw Problem.missing }
        try commit(items.filter { $0.id != id })
    }

    mutating func clearTemporary() {
        items.removeAll { !$0.isStored || $0.turns.isEmpty }
        for i in items.indices { items[i].draft = "" }
    }

    private func removeArchive() throws {
        guard let file else { throw Problem.unreadable }
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
        catch { throw Problem.saveFailed }
    }

    mutating func clear() throws {
        try removeArchive()
        items = []
        loaded = true
    }
}
