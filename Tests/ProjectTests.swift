import Foundation

@main enum ProjectTests {
    static func main() throws {
        let clean = try ProjectContext.validate(" \n  轻松交流。 \n ")
        let blank = try ProjectContext.validate(" \t\n ")
        precondition(clean == "轻松交流。" && blank.isEmpty)
        let full = try ProjectContext.validate(String(repeating: "云", count: 2_000))
        precondition(full.count == 2_000)
        for invalid in [full + "。", "a\u{0}b", "sk-" + String(repeating: "x", count: 40),
                        "Authorization: Bearer example-secret", "cookie=private-session-secret"] {
            precondition((try? ProjectContext.validate(invalid)) == nil)
        }

        for path in ["g/g-12345-name", "g/g-p-1234-项目名称/project", "c/abcd-1234",
                     "g/g-xxx/c/d-3/", "g/g-123-%E6%97%A5%E5%BF%97"] {
            let value = ProjectContext.dotURL("  https://chatgpt.com/" + path + " \n")
            precondition(value?.scheme == "https" && value?.host == "chatgpt.com")
            precondition(value != nil && ProjectContext.dotURL(value!.absoluteString) == value)
        }
        for bad in ["http://chatgpt.com/c/abc", "https://chatgpt.com:443/g/abc",
                    "https://someone@chatgpt.com/g/abc", "https://chatgpt.com.evil.invalid/g/abc",
                    "https://chatgpt.com@untrusted.invalid/c/a", "file:///g/abc", "javascript:alert(1)"] {
            precondition(ProjectContext.dotURL(bad) == nil)
        }
        for path in ["", "g", "g/", "g//", "g/../project", "g/x/other", "c/abc/project",
                     "share/abc", "g/a%2Fb", "g/a%252Fb", "g/a%5Cb", "g/a%3Fb", "g/%2E%2E",
                     "g/abc?foo=1", "g/abc#key", "g/sk-" + String(repeating:"z", count: 30),
                     "c/a\nb", "c/a%00b", "g/abc/c/", "g/foo/c/bar/other"] {
            precondition(ProjectContext.dotURL("https://chatgpt.com/" + path) == nil)
        }

        typealias Object = [String: Any]
        func node(_ role: String, _ text: String, _ parent: String, flags: Object = [:]) -> Object {
            let message: Object = ["author": ["role": role], "content": ["content_type": "text", "parts": [text]]]
            return ["parent": parent, "message": message.merging(flags) { _, new in new }]
        }
        let nodes: Object = [
            "root": ["parent": NSNull(), "message": NSNull()] as Object,
            "instructions": node("system", "hidden-system", "root"),
            "start": node("user", "我的问题", "instructions"),
            "other": node("assistant", "other-branch", "start"),
            "hidden": node("assistant", "hidden-answer", "start",
                           flags: ["metadata": ["is_visually_hidden_from_conversation": true]]),
            "tool": node("tool", "tool-result", "hidden"),
            "call": node("assistant", "tool-call", "tool", flags: ["recipient": "tool"]),
            "internal": node("assistant", "unpublished", "call", flags: ["channel": "analysis"]),
            "active": node("assistant", "ignored", "internal",
                           flags: ["channel": "final", "recipient": "all",
                                   "content": ["content_type": "multimodal_text",
                                               "parts": [["asset_pointer": "hidden-image"], "当前回答"] as [Any]] as Object])
        ]
        let item: Object = ["title": "示例", "current_node": "active", "mapping": nodes]
        let cycle: Object = ["current_node":"a", "mapping":["a":node("user","循环","a")]]
        let missing: Object = ["current_node":"none", "mapping":nodes]
        let long: Object = ["current_node":"a", "mapping":["a":node("user", full + "结尾","missingRoot")]]
        let validLong: Object = ["current_node":"a", "mapping":["a":node("user",full + "结尾","root"),
                                                                 "root":["parent":NSNull()] as Object]]
        let data = try JSONSerialization.data(withJSONObject: [item, cycle, missing, long, validLong, [:]])
        let file = try ProjectContext.parse(data)
        precondition(file.items.count == 2 && file.skipped == 4)
        let one = file.items[0], two = file.items[1]
        precondition(one.title == "示例" && one.text == "用户 · 我的问题\nGPT · 当前回答" && !one.clipped)
        precondition(two.text.count == 2_000 && two.text.hasSuffix("结尾") && two.clipped)
        precondition(one.turns.count == 1 && one.text == one.excerpt(.manual, selected: [1]))
        precondition(one.text == one.excerpt(.recent))
        precondition(two.text.hasPrefix("用户 · ") && two.text.contains("\n…\n"))
        precondition(two.excerpt(.recent).hasSuffix("结尾") && !two.excerpt(.recent).hasPrefix("用户 · "))
        precondition(two.excerpt(.manual, selected: [1]) == two.excerpt(.balanced))

        // Early constraints, a middle decision and the latest correction must
        // all survive a non-contiguous, out-of-order manual selection.
        var timeline: Object = ["root": ["parent":NSNull()] as Object]
        var leaf = "root"
        for step in 1...9 {
            let user = "user-\(step)", reply = "answer-\(step)"
            let point = step == 1 ? "开头条件" : (step == 5 ? "中间决定" : "提问\(step)")
            let body = String(repeating: "日🌷", count: step == 9 ? 2_500 : 330)
            timeline[user] = node("user", point, leaf)
            timeline[reply] = node("assistant", body + "答复\(step)", user)
            leaf = reply
        }
        timeline["abandoned"] = node("assistant", "未选择的分支", "user-9")
        let example: Object = ["title":"长对话", "mapping":timeline, "current_node":leaf]
        let exampleFile = try ProjectContext.parse(JSONSerialization.data(withJSONObject: [example]))
        let history = exampleFile.items[0]
        precondition(history.turns.count == 9 && history.clipped)
        let both = history.excerpt(.balanced), recent = history.excerpt(.recent)
        precondition(both.contains("开头条件") && both.hasSuffix("答复9") && both.count <= 2_000)
        precondition(!recent.contains("开头条件") && recent.hasSuffix("答复9") && recent.count == 2_000)
        let selected = history.excerpt(.manual, selected: [9, 1, 5])
        precondition(selected.hasPrefix("用户 · 开头条件") && selected.hasSuffix("答复9"))
        precondition(selected.contains("中间决定") && selected.contains("答复5") && selected.contains("提问9"))
        precondition(!selected.contains("提问4") && !selected.contains("未选择的分支"))
        precondition(selected.count <= 2_000 && (try? ProjectContext.validate(selected)) == selected)
        precondition(history.excerpt(.manual, selected: [3, 4]) == history.turns[2].text + "\n" + history.turns[3].text)
        precondition(history.excerpt(.manual, selected: [1, 3]) == history.turns[0].text + "\n…\n" + history.turns[2].text)
        for picks: Set<Int> in [[], [0], [-1], [1, 10], [1, 2, 3, 4, 5, 6, 7]] {
            precondition(history.excerpt(.manual, selected: picks).isEmpty)
        }
        for bits in 1..<512 {
            let picks = Set((1...9).filter { bits & (1 << ($0 - 1)) != 0 })
            let text = history.excerpt(.manual, selected: picks)
            precondition(text.isEmpty == (picks.count > ProjectContext.Conversation.maximumPicks))
            precondition(text.count <= 2_000 && !text.contains("未选择的分支"))
            if !text.isEmpty {
                for i in 1...9 { precondition(text.contains("答复\(i)") == picks.contains(i)) }
            }
        }
        let fakeKey = "sk-" + String(repeating: "x", count: 40)
        let sensitive: Object = ["title":fakeKey, "current_node":"visible",
                                 "mapping":["root":["parent":NSNull()] as Object,
                                            "secret":node("user", fakeKey + " " + full, "root"),
                                            "visible":node("assistant", "继续对话", "secret")]]
        let masked = try ProjectContext.parse(JSONSerialization.data(withJSONObject: [sensitive])).items[0]
        precondition(masked.title == "未命名对话" && masked.text.contains("略去") && masked.text.hasSuffix("继续对话"))
        precondition(!masked.turns[0].text.contains("xxxx"))
        for bad in ["{}", "[]", "broken", "[1,2]", ""] {
            precondition((try? ProjectContext.parse(Data(bad.utf8))) == nil)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["conversations.json","conversations-001.json","conversations-0002.json"] {
            let path = folder.appendingPathComponent(name)
            try data.write(to: path)
            let archive = try ProjectContext.readFile(path)
            precondition(archive.items[0].text == one.text)
        }
        for name in ["user.json","conversations.zip","conversations-token.json"] {
            let path = folder.appendingPathComponent(name)
            try data.write(to: path)
            precondition((try? ProjectContext.readFile(path)) == nil)
        }
        let oversized = folder.appendingPathComponent("conversations-099.json")
        try data.write(to: oversized)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(ProjectContext.fileLimit + 1))
        try handle.close()
        precondition((try? ProjectContext.readFile(oversized)) == nil)
        let symlink = folder.appendingPathComponent("conversations-098.json")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: folder.appendingPathComponent("conversations.json"))
        precondition((try? ProjectContext.readFile(symlink)) == nil)
        print("通过 · ChatGPT 书签、项目凭据筛查、分卷大小、可见分支、首尾与最近摘录、511 种轮次选择及清空")
    }
}
