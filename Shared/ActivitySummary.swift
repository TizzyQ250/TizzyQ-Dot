import Foundation

enum ActivitySpan: Int, CaseIterable, Identifiable, Sendable {
    case week = 7, month = 30
    var id: Int { rawValue }
}

enum ActivityMetric: String, CaseIterable, Identifiable, Sendable {
    case steps, distance, exercise, energy, restingRate, heartRate
    var id: String { rawValue }
    var pulse: Bool { self == .heartRate || self == .restingRate }

    var title: String {
        switch self {
        case .steps: return "步数"
        case .distance: return "步行和跑步距离"
        case .exercise: return "锻炼时长"
        case .energy: return "活动能量"
        case .restingRate: return "静息心率"
        case .heartRate: return "采样平均心率"
        }
    }

    var unit: String {
        switch self {
        case .steps: return "步"
        case .distance: return "公里"
        case .exercise: return "分钟"
        case .energy: return "千卡"
        case .restingRate, .heartRate: return "次/分"
        }
    }

    // Reject corrupt imports, not values outside a health target. For pulse,
    // no measurement and a measured zero must never be conflated.
    func accepts(_ n: Double) -> Bool {
        guard n.isFinite, n >= 0 else { return false }
        switch self {
        case .steps: return n <= 1_000_000
        case .distance: return n <= 1_000
        case .exercise: return n <= 1_560
        case .energy: return n <= 100_000
        case .restingRate, .heartRate: return (1...500).contains(n)
        }
    }

    func amount(_ n: Double) -> String {
        let digits = self == .distance ? 2 : (self == .steps ? 0 : 1)
        let scale = pow(10.0, Double(digits))
        let rounded = (abs(n) * scale).rounded() / scale
        let locale = Locale(identifier: "en_US_POSIX")
        let format = "%.\(digits)f"
        if n != 0 && rounded == 0 {
            return "不足 " + String(format: format, locale: locale, 1 / scale) + " " + unit
        }
        return String(format: format, locale: locale, rounded) + " " + unit
    }
}

// Freeze the local calendar at read time. Adding calendar days (not 86,400 s)
// keeps the cut between periods at local midnight through DST transitions.
struct ActivityWindow: Sendable, Equatable {
    let span: ActivitySpan
    let calendar: Calendar
    let days: [Date]
    let end: Date
    var start: Date { days[0] }
    var currentStart: Date { days[span.rawValue] }

    init?(span: ActivitySpan, now: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let end = calendar.startOfDay(for: now)
        let dates = (1...(2 * span.rawValue)).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: end).map { calendar.startOfDay(for: $0) }
        }
        guard dates.count == 2 * span.rawValue, Set(dates).count == dates.count,
              dates.last.map({ $0 < end }) == true else { return nil }
        self.span = span
        self.calendar = calendar
        self.end = end
        days = dates
    }

    func label(_ date: Date, year: Bool = false) -> String {
        let monthDay = "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
        return year ? "\(calendar.component(.year, from: date))/\(monthDay)" : monthDay
    }

    var range: String {
        label(currentStart, year: true) + " – " + label(days[days.count - 1], year: true)
    }
}

struct ActivityDay: Identifiable, Equatable, Sendable {
    let id: Date
    let label: String
    let value: Double?
}

struct ActivityTrend: Identifiable, Equatable, Sendable {
    let metric: ActivityMetric
    let days: [ActivityDay]
    let count: Int
    let total: Double?
    let mean: Double
    let previousCount: Int
    let previousMean: Double?
    var id: ActivityMetric { metric }

    init?(metric: ActivityMetric, window: ActivityWindow, values: [Date: Double]) {
        // Every bucket is the sum (activity) or the sample average (pulse)
        // for just one day. Heart-rate days receive equal weight.
        let buckets = window.days.map { date -> ActivityDay in
            let value = values[date].flatMap { metric.accepts($0) ? $0 : nil }
            return ActivityDay(id: date, label: window.label(date), value: value)
        }
        let n = window.span.rawValue
        let recent = buckets.suffix(n).compactMap(\.value)
        guard !recent.isEmpty else { return nil }
        self.metric = metric
        self.days = Array(buckets.suffix(n))
        count = recent.count
        let sum = recent.reduce(0, +)
        mean = sum / Double(count)
        total = metric.pulse ? nil : sum
        let before = buckets.prefix(n).compactMap(\.value)
        previousCount = before.count
        // Two equally long periods, each with a reading on every day.
        // Avoid dividing by a zero baseline or projecting missing days.
        previousMean = count == n && before.count == n ? before.reduce(0, +) / Double(n) : nil
    }

    var coverage: String { "\(count)/\(days.count) 天有记录" }
    var comparison: String {
        guard let previousMean else {
            return "上期有 \(previousCount)/\(days.count) 天记录。两期均每天有记录时才比较。"
        }
        let delta = mean - previousMean
        if abs(delta) < 0.0000001 { return "与上期日均持平。" }
        let change = delta > 0 ? "增加" : "减少"
        return "较上期日均\(change) \(metric.amount(abs(delta)))。"
    }

    var description: String {
        let sum = total.map { "合计 \(metric.amount($0))，" } ?? ""
        return "\(metric.title) · \(coverage)，\(sum)日均 \(metric.amount(mean))。\(comparison)"
    }

    var aggregate: String {
        let previous = previousMean.map { "，上期日均 \(metric.amount($0))" } ?? ""
        return "\(metric.title)记录 \(count) 天，日均 \(metric.amount(mean))\(previous)"
    }
}

struct ActivitySummary: Sendable, Equatable {
    let window: ActivityWindow
    let trends: [ActivityTrend]
    let missing: [ActivityMetric]

    init(window: ActivityWindow, selected: Set<ActivityMetric>, daily: [ActivityMetric: [Date: Double]]) {
        self.window = window
        let requested = ActivityMetric.allCases.filter { selected.contains($0) }
        let data = requested.compactMap { metric in
            ActivityTrend(metric: metric, window: window, values: daily[metric] ?? [:])
        }
        trends = data
        let included = Set(data.map(\.metric))
        missing = requested.filter { !included.contains($0) }
    }

    var method: String {
        var text = "统计截至昨天的 \(window.span.rawValue) 个完整日。日均仅按有记录的天数计算，缺失日不补零。有记录也可能只覆盖部分时段。"
        if trends.contains(where: { $0.metric.pulse }) {
            text += "心率先按天计算采样均值，再对有记录的各天取平均。"
        }
        return text
    }

    var insight: String {
        guard let lead = trends.first else { return "本期暂无可用记录。" }
        let low = lead.days.compactMap(\.value).min()
        let high = lead.days.compactMap(\.value).max()
        if !lead.metric.pulse, let low, let high, high > low,
           let peak = lead.days.first(where: { $0.value == high }) {
            return "\(peak.label) 的\(lead.metric.title)在记录中最高，为 \(lead.metric.amount(high))。\(lead.comparison)"
        }
        return "\(lead.metric.title)有 \(lead.count) 天记录，日均 \(lead.metric.amount(lead.mean))。\(lead.comparison)"
    }

    // The text export can include the period boundaries. The separate GPT
    // request below contains neither dates nor daily values, peaks or sources.
    var shareText: String {
        (["TizzyQ Dot · 活动报告", window.range] + trends.map(\.description) + [method]).joined(separator: "\n")
    }

    var prompt: String? {
        guard !trends.isEmpty else { return nil }
        let report = trends.map(\.aggregate).joined(separator: "。")
        return "这是我选中的 \(window.span.rawValue) 个完整日的健康汇总，仅按有记录的天数计算，记录可能不完整。上期为此前相同时长。\(report)。请简要回顾可比较的变化，给一条温和的日常建议。不推断缺失数据，不作诊断或治疗建议。"
    }
}
