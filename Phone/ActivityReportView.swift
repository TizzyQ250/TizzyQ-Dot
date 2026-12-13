#if DOT_HEALTH
import SwiftUI
import Charts
import HealthKit

private extension ActivityMetric {
    var quantity: HKQuantityTypeIdentifier {
        switch self {
        case .steps: return .stepCount
        case .distance: return .distanceWalkingRunning
        case .exercise: return .appleExerciseTime
        case .energy: return .activeEnergyBurned
        case .restingRate: return .restingHeartRate
        case .heartRate: return .heartRate
        }
    }
    var hkUnit: HKUnit {
        switch self {
        case .steps: return .count()
        case .distance: return .meter()
        case .exercise: return .minute()
        case .energy: return .kilocalorie()
        case .restingRate, .heartRate: return HKUnit.count().unitDivided(by: .minute())
        }
    }
    var icon: String {
        switch self {
        case .steps: return "figure.walk"
        case .distance: return "figure.run"
        case .exercise: return "timer"
        case .energy: return "flame.fill"
        case .restingRate: return "heart.fill"
        case .heartRate: return "waveform.path.ecg"
        }
    }
    var tint: Color {
        switch self {
        case .steps: return .indigo
        case .distance: return .blue
        case .exercise: return .teal
        case .energy: return .orange
        case .restingRate: return .pink
        case .heartRate: return .purple
        }
    }
}

@MainActor
private enum ActivityReader {
    static func read(_ selected: Set<ActivityMetric>, in window: ActivityWindow) async throws
        -> (report: ActivitySummary, note: String) {
        let store = HKHealthStore()
        var types: [ActivityMetric: HKQuantityType] = [:]
        for metric in selected {
            types[metric] = HKObjectType.quantityType(forIdentifier: metric.quantity)
        }
        let reads = Set(types.values.map { $0 as HKObjectType })
        let bounds = try await HealthAccess.authorize(reads, in: store)
        var daily: [ActivityMetric: [Date: Double]] = [:]
        var notes = HealthReadNotes()
        for metric in ActivityMetric.allCases where selected.contains(metric) {
            try HealthAccess.checkDevice()
            guard let type = types[metric] else {
                notes.append(metric.title, .unsupported)
                continue
            }
            var start = window.start
            if let first = bounds[type], first > start {
                notes.append(metric.title, .limited)
                guard let day = HealthAccessIssue.firstFullDay(from: first, calendar: window.calendar),
                      day < window.end else { continue }
                start = day
            }
            do {
                let data = try await buckets(store: store, metric: metric, type: type, window: window, start: start)
                daily[metric] = data
                if !data.contains(where: { $0.key >= window.currentStart && metric.accepts($0.value) }) {
                    notes.append(metric.title, .noRecords)
                }
            } catch {
                let cause = HealthAccessIssue.classify(error)
                if cause == .locked || cause == .cancelled { throw cause }
                notes.append(metric.title, cause)
            }
        }
        try HealthAccess.checkDevice()
        return (ActivitySummary(window: window, selected: selected, daily: daily), notes.text)
    }

    // One initial result per type. No source-specific sums, observation or
    // background subscriptions. The day at the exclusive end is never exported.
    private static func buckets(store: HKHealthStore, metric: ActivityMetric, type: HKQuantityType,
                                window: ActivityWindow, start: Date) async throws -> [Date: Double] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: window.end, options: [])
        let interval = DateComponents(calendar: window.calendar, timeZone: window.calendar.timeZone, day: 1)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                options: metric.pulse ? .discreteAverage : .cumulativeSum,
                anchorDate: start, intervalComponents: interval)
            query.initialResultsHandler = { _, collection, error in
                if let error { continuation.resume(throwing: error); return }
                guard let collection else { continuation.resume(returning: [:]); return }
                var days: [Date: Double] = [:]
                collection.enumerateStatistics(from: start, to: window.end) { stats, _ in
                    guard stats.startDate >= start, stats.startDate < window.end else { return }
                    let quantity = metric.pulse ? stats.averageQuantity() : stats.sumQuantity()
                    guard let value = quantity?.doubleValue(for: metric.hkUnit) else { return }
                    days[stats.startDate] = metric == .distance ? value / 1_000 : value
                }
                continuation.resume(returning: days)
            }
            store.execute(query)
        }
    }
}

@MainActor
struct ActivityReportView: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var span = ActivitySpan.week
    @State private var selected: Set<ActivityMetric> = [.steps]
    @State private var current = ActivityMetric.steps
    @State private var report: ActivitySummary?
    @State private var request: Task<Void, Never>?
    @State private var issue = ""
    @State private var readNote = ""
    @State private var answer = ""
    @State private var reviewing = false
    @State private var reviewTarget = ""

    private var available: Bool { bridge.hasKey && ModelCatalog.isChatModel(bridge.model) }
    private var all: Bool { selected.count == ActivityMetric.allCases.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let report {
                        overview(report)
                        if let trend = report.trends.first(where: { $0.metric == current }) {
                            ActivityChart(trend: trend).id(current)
                        }
                        export(report)
                        if let prompt = report.prompt { analysis(prompt) }
                    } else {
                        controls
                    }
                    if request != nil {
                        HStack {
                            ProgressView()
                            Text(report == nil ? "正在读取记录…" : "正在生成回顾…")
                            Spacer()
                            Button("取消") { stop() }
                        }
                    }
                    if !issue.isEmpty { Text(issue).font(.callout).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding().privacySensitive().opacity(phase == .active ? 1 : 0)
            }
            .background(DotSky())
            .navigationTitle("运动趋势与报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { clear(); dismiss() }
                }
            }
            .onChange(of: bridge.model) { _, _ in resetAnalysis() }
            .onChange(of: bridge.hasKey) { _, _ in resetAnalysis() }
            .onChange(of: phase) { _, next in
                if next == .background { clear() }
            }
            .onDisappear { clear() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Companion(mood: request == nil ? .wave : .focus, size: 66)
                VStack(alignment: .leading, spacing: 5) {
                    Text("回顾最近的活动").font(.headline)
                    Text("在 iPhone 本机生成报告，无需 API 密钥。先选时段与指标。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Picker("报告时段", selection: $span) {
                ForEach(ActivitySpan.allCases) { item in Text("近 \(item.rawValue) 天").tag(item) }
            }
            .pickerStyle(.segmented)
            Text("从昨天往前数 \(span.rawValue) 天，另读取此前 \(span.rawValue) 天用于比较。今天还没有结束，不计入报告。")
                .font(.footnote).foregroundStyle(.secondary)
            VStack(spacing: 14) {
                HStack {
                    Text("选择指标").font(.headline)
                    Spacer()
                    Button(all ? "取消全选" : "全选") {
                        selected = all ? [] : Set(ActivityMetric.allCases)
                        issue = ""
                    }
                }
                ForEach(ActivityMetric.allCases) { metric in
                    Toggle(isOn: Binding(get: { selected.contains(metric) }, set: { on in
                        if on { selected.insert(metric) } else { selected.remove(metric) }
                        issue = ""
                    })) {
                        Label { Text(metric.title) } icon: {
                            Image(systemName: metric.icon).foregroundStyle(metric.tint)
                        }
                    }
                    .tint(metric.tint)
                }
            }
            .padding(18).modifier(DotGlass(radius: 24))
            Text("仅读取勾选的 Apple 健康项目，包含已同步至 iPhone 的手表记录。若授权的日期范围有限，较早的记录会缺失。报告仅在本页暂存，退出或切到后台时清除。")
                .font(.footnote).foregroundStyle(.secondary)
            Button(action: load) {
                Label("读取并生成本机报告", systemImage: "chart.bar.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(selected.isEmpty)
        }
        .disabled(request != nil)
    }

    private func overview(_ data: ActivitySummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("近 \(data.window.span.rawValue) 天").font(.title2.bold())
                Spacer()
                Button("重新选择") { clear() }
            }
            Text(data.window.range).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            Text(data.insight).font(.callout).lineSpacing(3)
            if !readNote.isEmpty { Text(readNote).font(.footnote).foregroundStyle(.secondary) }
            Button("重新读取") { clear(); load() }.buttonStyle(.bordered)
            Text(data.method).font(.footnote).foregroundStyle(.secondary)
            if data.trends.count > 1 {
                Divider()
                Text("点选指标切换趋势图").font(.caption).foregroundStyle(.secondary)
                ForEach(data.trends) { trend in
                    let metric = trend.metric
                    Button { current = metric } label: {
                        HStack(spacing: 10) {
                            Image(systemName: metric.icon).frame(width: 24).foregroundStyle(metric.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(metric.title).font(.subheadline.bold())
                                Text(trend.coverage).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Text("日均 " + metric.amount(trend.mean)).font(.subheadline.monospacedDigit())
                            Image(systemName: current == metric ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(current == metric ? metric.tint : Color.secondary)
                        }
                        .multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(current == metric ? .isSelected : [])
                }
            }
        }
        .disabled(request != nil)
        .padding(18).modifier(DotGlass(radius: 24))
    }

    private func export(_ data: ActivitySummary) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: data.shareText).font(.callout).lineSpacing(3)
                Text("仅分享以上文字，含时段和汇总。可用隔空投送发送到自己的 Mac。其他分享目标可能保存或同步这些内容。")
                    .font(.footnote).foregroundStyle(.secondary)
                ShareLink(item: data.shareText) {
                    Label("选择分享目标", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 12)
        } label: {
            Label("预览并分享文字报告", systemImage: "doc.text").font(.headline)
        }
        .padding(18).modifier(DotGlass(radius: 24))
        .disabled(request != nil)
    }

    private func analysis(_ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("和 TizzyQ 回顾", systemImage: "sparkles").font(.headline)
            if available {
                Text("OpenAI · \(bridge.model)").font(.subheadline.bold())
                Text("确认后仅发送下列健康提问和应用通用说明（含设备当前时间）。不附记录日期、逐日明细、项目或聊天记录，不搜索网页。按 API 用量计费，服务商可能保留数据。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(verbatim: prompt).font(.callout).lineSpacing(3)
                    .padding(12).background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                Button("确认提问内容") {
                    reviewTarget = bridge.model
                    reviewing = true
                }
                .buttonStyle(.bordered)
                .disabled(request != nil)
                .confirmationDialog("将预览中的健康汇总发给 OpenAI？", isPresented: $reviewing, titleVisibility: .visible) {
                    Button("同意发送一次") { analyze(prompt, model: reviewTarget) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("模型 \(reviewTarget) · 按 API 用量计费，服务商可能保留数据。")
                }
            } else {
                Text("可以直接阅读和分享本机报告。如需 GPT 回顾，请先设置 OpenAI API 密钥并选择 GPT 对话模型。")
                    .font(.callout)
            }
            if !answer.isEmpty { Text(verbatim: answer).lineSpacing(4) }
            Text("AI 可能出错。仅供日常回顾，不能替代医疗建议。").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).modifier(DotGlass(radius: 24))
    }

    private func load() {
        guard phase == .active, request == nil, !selected.isEmpty else { return }
        guard let window = ActivityWindow(span: span, now: Date()) else {
            issue = "无法确定本地日期范围，请核对系统时间和时区。"
            return
        }
        let metrics = selected
        issue = ""
        request = Task { @MainActor in
            defer { if !Task.isCancelled { request = nil } }
            do {
                let (data, note) = try await ActivityReader.read(metrics, in: window)
                guard !Task.isCancelled, phase != .background else { return }
                guard let first = data.trends.first else {
                    issue = note.isEmpty ? HealthAccessIssue.noRecords.text : note
                    return
                }
                readNote = note
                current = first.metric
                report = data
            } catch {
                guard !Task.isCancelled else { return }
                issue = HealthAccessIssue.classify(error).text
            }
        }
    }

    private func analyze(_ prompt: String, model: String) {
        guard phase == .active, request == nil, available, model == bridge.model,
              report?.prompt == prompt else { return }
        reviewTarget = ""
        issue = ""
        answer = ""
        request = Task { @MainActor in
            defer { if !Task.isCancelled { request = nil } }
            guard !Task.isCancelled, phase == .active, available, model == bridge.model,
                  report?.prompt == prompt else { return }
            do {
                let turn = try await bridge.askTurn(prompt, history: [], useProject: false)
                guard !Task.isCancelled, phase == .active, model == bridge.model,
                      report?.prompt == prompt else { return }
                answer = turn.answer
            } catch {
                guard !Task.isCancelled else { return }
                issue = AssistantIssue.userMessage(error)
            }
        }
    }

    private func stop() {
        request?.cancel()
        request = nil
    }

    private func resetAnalysis() {
        if report != nil { stop() }
        answer = ""
        issue = ""
        reviewing = false
        reviewTarget = ""
    }

    private func clear() {
        stop()
        resetAnalysis()
        readNote = ""
        report = nil
    }
}

@MainActor
private struct ActivityChart: View {
    let trend: ActivityTrend
    private var metric: ActivityMetric { trend.metric }
    private var ticks: [String] {
        let stride = trend.days.count == 7 ? 2 : 7
        return trend.days.enumerated().compactMap { $0.offset.isMultiple(of: stride) ? $0.element.label : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(metric.title, systemImage: metric.icon).font(.headline).foregroundStyle(metric.tint)
            if let total = trend.total {
                Text("合计 " + metric.amount(total)).font(.title2.bold().monospacedDigit())
            }
            Text("日均 " + metric.amount(trend.mean) + " · " + trend.coverage)
                .font(.subheadline.weight(.medium))
            Chart(trend.days) { day in
                if let value = day.value {
                    if value > 0 {
                        BarMark(x: .value("日期", day.label), y: .value(metric.unit, value), width: .ratio(0.72))
                            .foregroundStyle(metric.tint.gradient)
                            .cornerRadius(4)
                    } else {
                        PointMark(x: .value("日期", day.label), y: .value(metric.unit, 0.0))
                            .foregroundStyle(metric.tint)
                    }
                }
            }
            .chartXScale(domain: trend.days.map(\.label))
            .chartXAxis { AxisMarks(values: ticks) { _ in AxisValueLabel() } }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 185)
            Text("空白表示未读到记录，圆点表示有记录且为零。")
                .font(.caption).foregroundStyle(.secondary)
            Text(trend.comparison).font(.callout)
            if let prior = trend.previousMean {
                Text("上期日均 " + metric.amount(prior)).font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            DisclosureGroup("逐日记录") {
                ForEach(Array(trend.days.reversed())) { day in
                    LabeledContent(day.label, value: day.value.map { metric.amount($0) } ?? "无记录")
                        .font(.subheadline.monospacedDigit())
                        .padding(.vertical, 4)
                }
            }
        }
        .padding(18).modifier(DotGlass(radius: 24))
    }
}
#endif
