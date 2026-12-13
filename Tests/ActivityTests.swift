import Foundation

@main enum ActivityTests {
    static func main() {
        let iso = ISO8601DateFormatter()
        let now = iso.date(from: "2025-03-12T17:00:00Z")!
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        let week = ActivityWindow(span: .week, now: now, timeZone: pacific)!
        precondition(week.range == "2025/3/5 – 2025/3/11")
        precondition(week.end.timeIntervalSince(week.currentStart) == 167 * 3600)
        let fall = ActivityWindow(span: .week, now: iso.date(from: "2025-11-04T12:00:00Z")!, timeZone: pacific)!
        precondition(fall.end.timeIntervalSince(fall.currentStart) == 169 * 3600)
        let leap = ActivityWindow(span: .month, now: iso.date(from: "2024-02-29T18:00:00Z")!,
                                  timeZone: TimeZone(secondsFromGMT: 28800)!)!
        precondition(leap.days.count == 60 && leap.range == "2024/1/31 – 2024/2/29")

        let empty = ActivitySummary(window: week, selected: [.steps], daily: [.steps: [week.end: 999, week.start: 99]])
        precondition(empty.trends.isEmpty && empty.prompt == nil && empty.missing == [.steps])
        let partial = ActivitySummary(window: week, selected: [.steps, .distance, .restingRate], daily: [
            .steps: [week.days[7]: 0, week.days[9]: 3200, week.days[10]: 500, week.days[13]: .nan,
                     week.days[11]: -50, week.end: 123456],
            .energy: [week.days[8]: 5555],
            .restingRate: [week.days[11]: 60, week.days[12]: 0, week.days[13]: 63]
        ])
        let steps = partial.trends[0], pulse = partial.trends[1]
        precondition(steps.count == 3 && steps.total == 3700 && steps.mean == 3700.0 / 3.0)
        precondition(steps.days[0].value == 0 && steps.days[1].value == nil && steps.previousMean == nil)
        precondition(pulse.total == nil && pulse.mean == 61.5 && pulse.count == 2)
        precondition(partial.missing == [.distance] && partial.insight.contains("3/7"))
        precondition(partial.shareText.contains(week.range) && partial.shareText.contains("3700 步"))
        for forbidden in ["2025", "3/7", "5555", "123456", "3200", "联网查", "步行和跑步距离", "活动能量"] {
            precondition(!partial.prompt!.contains(forbidden))
        }

        var full = [Date: Double]()
        for date in week.days { full[date] = date < week.currentStart ? 0 : 50 }
        let trend = ActivityTrend(metric: .exercise, window: week, values: full)!
        precondition(trend.previousMean == 0 && trend.comparison.contains("增加") && !trend.comparison.contains("%"))
        full.removeValue(forKey: week.days[0])
        precondition(ActivityTrend(metric: .exercise, window: week, values: full)?.previousMean == nil)
        full[week.days[0]] = 0
        full.removeValue(forKey: week.days[9])
        precondition(ActivityTrend(metric: .exercise, window: week, values: full)?.previousMean == nil)

        for window in [week, leap] {
            var daily: [ActivityMetric: [Date: Double]] = [:]
            let metrics = ActivityMetric.allCases
            for metric in metrics {
                precondition(!metric.accepts(.nan) && !metric.accepts(.infinity) && !metric.accepts(-0.1))
                daily[metric] = Dictionary(uniqueKeysWithValues: window.days.map { ($0, 250.75) })
            }
            for bits in 1..<(1 << metrics.count) {
                let selected = Set(metrics.enumerated().compactMap { bits & (1 << $0.offset) != 0 ? $0.element : nil })
                let report = ActivitySummary(window: window, selected: selected, daily: daily)
                precondition(report.trends.count == selected.count && report.missing.isEmpty)
                precondition(report.trends.allSatisfy { $0.mean == 250.75 && $0.previousMean == 250.75 })
                let prompt = report.prompt!
                precondition(prompt.count <= 600 && prompt.utf8.count <= 4500 && !prompt.contains("联网查"))
                for metric in metrics { precondition(prompt.contains(metric.title) == selected.contains(metric)) }
            }
        }
        print("Activity report tests passed · 126 selections, DST, leap day, missing/zero, pulse, comparison, export and AI privacy")
    }
}
