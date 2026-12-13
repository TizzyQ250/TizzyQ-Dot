import Foundation

@main
enum HealthAccessTests {
    static func main() {
        let sensitive = "private-test-marker"
        let denied = NSError(domain: "demo", code: 4, userInfo: [
            NSLocalizedDescriptionKey: sensitive + " Missing com.apple.developer.healthkit entitlement"
        ])
        let nested = NSError(domain: "xpc", code: 123, userInfo: [NSUnderlyingErrorKey: denied])
        precondition(HealthAccessIssue.classify(nested) == .signature)
        let badPlist = NSError(domain: "test", code: 1, userInfo: [
            NSDebugDescriptionErrorKey: "Missing NSHealthShareUsageDescription " + sensitive
        ])
        precondition(HealthAccessIssue.classify(badPlist) == .usage)
        let other = NSError(domain: "test", code: 6, userInfo: [NSLocalizedDescriptionKey: sensitive])
        precondition(HealthAccessIssue.classify(other) == .query(nil))
        precondition(HealthAccessIssue.classify(other, requesting: true) == .request(nil))
        precondition(HealthAccessIssue.classify(CancellationError()) == .cancelled)
        precondition(HealthAccessIssue.classify(HealthAccessIssue.locked) == .locked)
        precondition(HealthAccessIssue.query(12).text.contains("HK 12"))
        var notes = HealthReadNotes()
        precondition(notes.text.isEmpty)
        notes.append("步数", .noRecords)
        notes.append("心率", .noRecords)
        notes.append("步数", .noRecords)
        notes.append("时长", HealthAccessIssue.classify(other))
        precondition(notes.text.contains("步数、心率") && !notes.text.contains(sensitive))
        precondition(notes.text.split(separator: "\n").count == 2)
        precondition(!HealthAccessIssue.noRecords.text.contains("签名"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        for (m, d, hours) in [(3, 8, 23), (11, 1, 25), (12, 13, 24)] {
            let midnight = calendar.date(from: DateComponents(year: 2026, month: m, day: d))!
            let noon = midnight.addingTimeInterval(12 * 3600)
            precondition(HealthAccessIssue.firstFullDay(from: midnight, calendar: calendar) == midnight)
            let next = HealthAccessIssue.firstFullDay(from: noon, calendar: calendar)!
            precondition(next.timeIntervalSince(midnight) == Double(hours * 3600))
        }
        print("通过 · 健康错误归类、脱敏、部分指标可用提示、授权窗口和夏令时")
    }
}
