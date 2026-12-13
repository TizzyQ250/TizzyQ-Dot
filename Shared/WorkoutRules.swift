import Foundation

// A manual entry describes one completed exercise. Distances, energy and step
// counts are not inferred from duration. Only the HealthKit layer sees sync IDs.
enum WorkoutKind: String, CaseIterable, Identifiable {
    case walk, run, cycling, swim, hike, strength, yoga, pilates, intervals, dance, rowing, other

    var id: String { rawValue }
    var title: String {
        switch self {
        case .walk: return "步行"
        case .run: return "跑步"
        case .cycling: return "骑行"
        case .swim: return "游泳"
        case .hike: return "徒步"
        case .strength: return "传统力量训练"
        case .yoga: return "瑜伽"
        case .pilates: return "普拉提"
        case .intervals: return "高强度间歇训练"
        case .dance: return "舞蹈"
        case .rowing: return "划船"
        case .other: return "其他运动"
        }
    }
}

struct WorkoutEntry: Identifiable, Equatable {
    enum Invalid: Error, Equatable { case duration, date, unfinished }
    let kind: WorkoutKind
    let start: Date
    let end: Date
    let minutes: Int

    // Stable per minute, including across app restarts and time-zone changes.
    // Never use a random UUID on retry or increment the HealthKit sync version.
    var id: String {
        "TizzyQ.manual.v1.\(kind.rawValue).\(Int64(start.timeIntervalSince1970 / 60)).\(minutes)"
    }

    init(kind: WorkoutKind, start: Date, duration: String, now: Date = Date()) throws {
        let raw = duration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 4, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let minutes = Int(raw), (1...1440).contains(minutes) else { throw Invalid.duration }
        // DatePicker displays minutes. Don't accidentally save seconds inherited
        // from Date() that were never visible at review time.
        guard start.timeIntervalSince1970.isFinite, now.timeIntervalSince1970.isFinite,
              start >= Date.distantPast, start <= Date.distantFuture else { throw Invalid.date }
        let rounded = Date(timeIntervalSince1970: floor(start.timeIntervalSince1970 / 60) * 60)
        let end = rounded.addingTimeInterval(TimeInterval(minutes * 60))
        guard end <= now else { throw Invalid.unfinished }
        self.kind = kind
        self.start = rounded
        self.end = end
        self.minutes = minutes
    }

    func overlaps(start otherStart: Date, end otherEnd: Date) -> Bool {
        otherStart < otherEnd && start < otherEnd && end > otherStart
    }
}

// A process-local second guard for double taps and multiple windows. Keep only
// the keys in memory. The stable HealthKit sync ID handles cross-launch retries.
struct WorkoutWriteGate {
    private var pending: Set<String> = []
    private var saved: Set<String> = []

    mutating func begin(_ entry: WorkoutEntry) -> Bool {
        !saved.contains(entry.id) && pending.insert(entry.id).inserted
    }

    mutating func finish(_ entry: WorkoutEntry, saved success: Bool) {
        guard pending.remove(entry.id) != nil else { return }
        if success { saved.insert(entry.id) }
    }
}
