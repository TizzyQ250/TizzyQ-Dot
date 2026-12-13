import Foundation

@main
struct DotMailTests {
    static func main() {
        let personal = "alex@dotmail.com"
        let thirty = String(repeating: "z", count: 30)
        let slug = String(repeating: "b", count: 63)
        let accepted = [
            personal, "a@dotmail.com", "0@dotmail.com", "alex.42@acme.dotmail.com",
            "alex@acme-0042.dotmail.com", "a-b.c-d@org1.dotmail.com",
            thirty + "@dotmail.com", thirty + "@" + slug + ".dotmail.com"
        ]
        for value in accepted { precondition(DotMail.address(value) == value, "Rejected \(value)") }
        precondition(DotMail.address("a@ACME.DOTMAIL.COM") == "a@acme.dotmail.com")
        let rejected = [
            "", "dotmail.com", "@dotmail.com", "foo@", "a@@dotmail.com", "a@.dotmail.com",
            ".a@dotmail.com", "a.@dotmail.com", "a..b@dotmail.com", "A@dotmail.com",
            "a_1@dotmail.com", "a+b@dotmail.com", "a@org..dotmail.com", "a@a.b.dotmail.com",
            "a@-org.dotmail.com", "a@org-.dotmail.com", "a@org_1.dotmail.com",
            thirty + "z@dotmail.com", "x@" + slug + "1.dotmail.com", "a@dotmail.com.",
            "a@fake-dotmail.com", "a@dotmail.com.example", "a@example.com",
            "x@dоtmail.com", "a＠dotmail.com", "a@dotmail。com", "a@dotmail.com\u{202E}",
            "mailto:" + personal, personal + "?cc=b@dotmail.com", personal + "\r\nBcc:other@example.com",
            personal + ",b@dotmail.com", personal + ";b@dotmail.com", "a%0d%0a@dotmail.com",
            "Alex <\(personal)>", personal + "\u{0}", personal + "\n", " " + personal
        ]
        for value in rejected { precondition(DotMail.address(value) == nil, "Accepted \(value)") }
        precondition(DotMail.task("整理一份 👩‍🚀 主题清单") != nil)
        let full = String(repeating: "龙", count: 600)
        precondition(DotMail.task(full) == full)
        precondition(DotMail.task(full + "!") == nil)
        precondition(DotMail.task(" \t\r\n") == nil)
        precondition(DotMail.task("a\u{0}b") == nil)
        precondition(DotMail.task("a" + String(repeating: "\u{0301}", count: 2250)) == nil)
        precondition(DotMail.Draft(recipient: personal, task: "  帮我整理\n一份报告  ")?.body == "帮我整理\n一份报告")
        precondition(DotMail.Draft(recipient: personal, task: " ") == nil)
        precondition(DotMail.Draft(recipient: "a@example.com", task: "报告") == nil)
        print("通过 · \(accepted.count + 1) 个合法地址、\(rejected.count) 个无效地址、任务文本与单收件人草稿边界")
    }
}
