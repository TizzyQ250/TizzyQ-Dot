import Foundation

// Only these integers may leave the device. Do not serialize HKObjects,
// identifiers, sample timestamps, arbitrary messages or credentials.
enum HealthField: String, CaseIterable, Identifiable {
    case steps, metres, kilocalories, exerciseMinutes, averageBPM
    var id: String { rawValue }
    var title: String {
        switch self {
        case .steps: return "步数"
        case .metres: return "步行和跑步距离"
        case .kilocalories: return "活动能量"
        case .exerciseMinutes: return "锻炼时长"
        case .averageBPM: return "采样平均心率"
        }
    }
    var icon: String {
        switch self {
        case .steps: return "figure.walk"
        case .metres: return "point.topleft.down.to.point.bottomright.curvepath"
        case .kilocalories: return "flame.fill"
        case .exerciseMinutes: return "timer"
        case .averageBPM: return "heart.fill"
        }
    }
    var unit: String {
        switch self {
        case .steps: return "步"
        case .metres: return "米"
        case .kilocalories: return "千卡"
        case .exerciseMinutes: return "分钟"
        case .averageBPM: return "次/分"
        }
    }
    // Broad import sanity bounds. These are not target or reference ranges.
    var allowed: ClosedRange<Int> {
        switch self {
        case .steps: return 0...500_000
        case .metres: return 0...500_000
        case .kilocalories: return 0...100_000
        case .exerciseMinutes: return 0...1_500
        case .averageBPM: return 1...500
        }
    }

    func integer(_ string: String) -> Int? {
        guard !string.isEmpty, string.utf8.count <= 6,
              string.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(string), allowed.contains(value) else { return nil }
        return value
    }

    func rounded(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value <= Double(allowed.upperBound) else { return nil }
        let n = Int(value.rounded())
        return allowed.contains(n) ? n : nil
    }
}

struct HealthReport: Equatable {
    let day: Int
    let values: [HealthField: Int]
    static let limit = 512
    enum Invalid: Error { case format }

    static func dayCode(_ date: Date, timeZone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    init(day: Int, values: [HealthField: Int]) throws {
        let calendar = Calendar(identifier: .gregorian)
        let parts = DateComponents(year: day / 10000, month: (day / 100) % 100, day: day % 100)
        guard (20000101...21001231).contains(day), parts.isValidDate(in: calendar),
              !values.isEmpty, values.allSatisfy({ $0.key.allowed.contains($0.value) }) else {
            throw Invalid.format
        }
        self.day = day
        self.values = values
    }

    var dateLabel: String { String(format: "%04d-%02d-%02d", day / 10000, (day / 100) % 100, day % 100) }
    var fields: [HealthField] { HealthField.allCases.filter { values[$0] != nil } }
    var measurements: String {
        fields.compactMap { field -> String? in
            guard let value = values[field] else { return nil }
            return "\(field.title) \(value) \(field.unit)"
        }.joined(separator: "、")
    }

    var localInsight: String {
        var lines: [String] = []
        if let steps = values[.steps], steps > 0, let metres = values[.metres], metres > 0 {
            let distance = Int((Double(metres) * 1000 / Double(steps)).rounded())
            lines.append("按两项总量折算，每千步约 \(distance) 米。两项的记录来源可能不同。")
        } else if let metres = values[.metres] {
            lines.append("步行和跑步距离合计约 " + String(format: "%.2f", Double(metres)/1000.0) + " 公里。")
        }
        if let minutes = values[.exerciseMinutes], minutes >= 60 {
            lines.append("记录到的锻炼合计 \(minutes / 60) 小时 \(minutes % 60) 分钟。")
        }
        if values[.averageBPM] != nil {
            lines.append("平均值受活动状态和采样频率影响，无法据此判断静息心率。")
        }
        if lines.isEmpty { lines.append("单日记录只能反映当天已记录的活动。可以结合近一周和自己的感受比较。") }
        return lines.joined(separator: "\n")
    }

    // Fixed question, no web prefix or user-supplied text. No record date.
    var prompt: String {
        "以下是我选中的单日汇总，记录可能不完整。\(measurements)。请用中文简要回顾活动，给一条温和的日常生活建议。不要推测缺失数据、诊断、开药或提供治疗方案。"
    }

    func encoded() throws -> Data {
        var obj = ["tizzyQHealth": 1, "day": day]
        for (field, value) in values { obj[field.rawValue] = value }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(obj)
    }

    static func read(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= limit,
              var obj = try? JSONDecoder().decode([String: Int].self, from: data),
              obj.removeValue(forKey: "tizzyQHealth") == 1, let day = obj.removeValue(forKey: "day") else {
            throw Invalid.format
        }
        var fields: [HealthField: Int] = [:]
        for (name, value) in obj {
            guard let field = HealthField(rawValue: name) else { throw Invalid.format }
            fields[field] = value
        }
        let result = try Self(day: day, values: fields)
        // Require the precise app-generated form. Reject duplicate keys and exotic numeric syntax.
        guard try result.encoded() == data else { throw Invalid.format }
        return result
    }

    static func readFile(_ url: URL) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw Invalid.format }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              (1...limit).contains(size) else { throw Invalid.format }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count == size else { throw Invalid.format }
        return try read(data)
    }
}
