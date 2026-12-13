import Foundation

@main enum WorkoutTests {
    static func main() throws {
        // A DST boundary doesn't change elapsed minutes.
        let start = ISO8601DateFormatter().date(from: "2026-03-08T01:50:00-08:00")!
        let now = ISO8601DateFormatter().date(from: "2026-03-08T03:10:00-07:00")!
        let entry = try WorkoutEntry(kind: .run, start: start.addingTimeInterval(59), duration: " 20 ", now: now)
        precondition(entry.start == start && entry.end == now && entry.minutes == 20)
        let retry = try WorkoutEntry(kind: .run, start: start, duration: "0020", now: now)
        precondition(entry == retry && entry.id == retry.id)
        precondition(entry.overlaps(start: start, end: now))
        precondition(entry.overlaps(start: now.addingTimeInterval(-1), end: now.addingTimeInterval(1)))
        precondition(!entry.overlaps(start: now, end: now.addingTimeInterval(1)))
        precondition(!entry.overlaps(start: start.addingTimeInterval(-1), end: start))
        precondition(!entry.overlaps(start: start, end: start))
        let ids = try WorkoutKind.allCases.map { type in
            try WorkoutEntry(kind: type, start: start, duration: "20", now: now).id
        }
        precondition(Set(ids).count == WorkoutKind.allCases.count)
        for text in ["", "-1", "+2", "0", "1441", "2.1", "2e1", "18分钟", "９", "1 2", String(repeating: "3", count: 80)] {
            do {
                _ = try WorkoutEntry(kind: .walk, start: start, duration: text, now: Date.distantFuture)
                preconditionFailure("Invalid duration accepted")
            } catch WorkoutEntry.Invalid.duration {}
        }
        for bad in [Double.nan, Double.infinity, -Double.infinity, Double.greatestFiniteMagnitude] {
            do {
                _ = try WorkoutEntry(kind: .yoga, start: Date(timeIntervalSince1970: bad), duration: "1", now: now)
                preconditionFailure("Invalid date accepted")
            } catch WorkoutEntry.Invalid.date {}
        }
        do {
            _ = try WorkoutEntry(kind: .run, start: start, duration: "21", now: now)
            preconditionFailure("Future end accepted")
        } catch WorkoutEntry.Invalid.unfinished {}
        let long = try WorkoutEntry(kind: .hike, start: start, duration: "1440", now: start.addingTimeInterval(86400))
        precondition(long.end.timeIntervalSince(long.start) == 86400)
        var gate = WorkoutWriteGate()
        precondition(gate.begin(entry))
        precondition(!gate.begin(retry))
        gate.finish(entry, saved: false)
        precondition(gate.begin(retry))
        gate.finish(retry, saved: true)
        precondition(!gate.begin(entry))
        precondition(gate.begin(long))
        print("WorkoutTests passed: validation, time boundaries, overlap, stable sync identifiers, duplicate and retry guards")
    }
}
