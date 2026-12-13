import Foundation

@main
enum ConversationTests {
    static func rejected(_ body: () throws -> Void) {
        do { try body(); preconditionFailure("Expected the operation to be rejected") }
        catch is ConversationHistory.Problem {}
        catch { preconditionFailure("Unexpected error") }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tizzyq-history-test-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.plist")
        var history = ConversationHistory(file: file)
        try history.load()
        precondition(history.loaded && history.items.isEmpty)
        let alpha = UUID(), beta = UUID(), temporary = UUID(), draftOnly = UUID()
        let model = "gpt-test"
        let token = "sk-" + String(repeating: "x", count: 20)
        precondition(!ConversationHistory.clean("我的密钥" + token))
        precondition(ConversationHistory.clean("task-experimental-123456"))
        let turns = (1...34).map { ChatTurn(question: "测试 \($0)", answer: "response \($0)") }
        let reply = ChatTurn(question: "周末计划", answer: "去图书馆")
        try history.record(id: alpha, model: model, turns: turns, save: true)
        precondition(history.item(alpha)?.turns == Array(turns.suffix(32)))
        try history.rename(alpha, to: "   读书\n 笔记   ")
        let firstName = history.item(alpha)?.title
        precondition(firstName == "读书 笔记")
        try history.record(id: beta, model: "gpt-second", turns: [reply], save: true)
        precondition(history.items.map(\.id) == [beta, alpha])
        precondition(history.matching("读书").first?.id == alpha)
        precondition(history.matching("图书馆").first?.id == beta)
        precondition(history.matching("RESPONSE").first?.id == alpha)
        precondition(history.matching("空结果").isEmpty)
        let original = try Data(contentsOf: file)
        history.draft("草稿永不落盘", id: beta, model: model, save: true)
        history.draft("独立草稿", id: draftOnly, model: model, save: true)
        try history.record(id: temporary, model: model,
                           turns: [ChatTurn(question: "临时问题", answer: "不保存")], save: false)
        let same = try Data(contentsOf: file)
        precondition(same == original)
        precondition(history.item(beta)?.draft == "草稿永不落盘")
        precondition(history.item(draftOnly)?.title == "未发送的草稿")
        precondition(history.item(temporary)?.isStored == false)
        precondition(history.items.count == 4)
        rejected { try history.record(id: temporary, model: model, turns: [reply], save: true) }
        rejected { try history.record(id: alpha, model: model, turns: [reply], save: false) }
        rejected { try history.rename(beta, to: "   ") }
        rejected { try history.rename(beta, to: "密钥" + token) }
        rejected { try history.rename(beta, to: String(repeating: "x", count: 49)) }
        for bad in [
            ChatTurn(question: "联网查：热门问题", answer: "仅搜索窗口显示"),
            ChatTurn(question: "有引用", answer: "网页内容", sources: [ChatSource(title: "ref", url: "https://example.com/")!]),
            ChatTurn(question: "普通问题", answer: "Bearer " + String(repeating: "a", count: 30)),
            ChatTurn(question: "", answer: "没有提问")
        ] {
            rejected { try history.record(id: alpha, model: model, turns: [bad], save: true) }
        }
        rejected { try history.record(id: alpha, model: model, turns: [reply, reply], save: true) }
        precondition(history.item(alpha)?.title == firstName)
        try history.record(id: alpha, model: model, turns: [turns.last!], save: true)
        var reopened = ConversationHistory(file: file)
        try reopened.load()
        precondition(reopened.items.count == 2 && reopened.item(temporary) == nil)
        precondition(reopened.item(draftOnly) == nil && reopened.item(beta)?.draft == "")
        precondition(reopened.item(alpha)?.title == firstName && reopened.item(alpha)?.turns.count == 1)
        history.clearTemporary()
        precondition(history.items.count == 2 && history.item(beta)?.draft == "")
        try reopened.delete(beta)
        var afterDeletion = ConversationHistory(file: file)
        try afterDeletion.load()
        precondition(afterDeletion.items.map(\.id) == [alpha])
        try afterDeletion.delete(alpha)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try afterDeletion.clear()
        let malformed = Data("unsupported archive".utf8)
        try malformed.write(to: file)
        var locked = ConversationHistory(file: file)
        rejected { try locked.load() }
        rejected { try locked.record(id: UUID(), model: model, turns: [reply], save: true) }
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == malformed && !locked.loaded)
        try locked.clear()
        precondition(locked.items.isEmpty && locked.loaded && !FileManager.default.fileExists(atPath: file.path))
        print("通过 · 本机历史、32 轮、搜索、改名、临时对话、草稿隔离、异常归档保护、删除和清空")
    }
}
