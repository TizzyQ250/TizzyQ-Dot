import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
#if DOT_HEALTH
import HealthKit
#endif

private struct DotHealthFile: Transferable {
    let report: HealthReport
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { (file: DotHealthFile) in try file.report.encoded() }
            .suggestedFileName("TizzyQ-Dot-Health.json")
    }
}

private struct HealthGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if opaque {
            content.background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

@MainActor
struct HealthPanel: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selected: Set<HealthField> = [.steps]
    @State private var entered: [HealthField: String] = [:]
    @State private var manual = false
    @State private var report: HealthReport?
    @State private var request: Task<Void, Never>?
    @State private var result = ""
    @State private var note = ""
    @State private var issue = ""
    #if DOT_HEALTH
    @State private var workouts = false
    @State private var trends = false
    @State private var inspection = ""
    @State private var inspecting = false
    @State private var showAccess = false
    #endif
    @State private var sharing = false
    @State private var reviewing = false
    @State private var reviewTarget = ""
    @FocusState private var focused: HealthField?

    private var canRead: Bool {
        #if DOT_HEALTH
        return HKHealthStore.isHealthDataAvailable()
        #else
        return false
        #endif
    }
    private var typing: Bool { manual || !canRead }
    private var agent: String { "OpenAI · \(bridge.model)" }
    private var available: Bool {
        bridge.hasKey && ModelCatalog.isChatModel(bridge.model)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Companion(mood: request == nil ? .wave : .focus, size: 68)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("今天动得怎么样？").font(.headline)
                            Text("先在本机看汇总。你可以分别决定是否交给 GPT 或发送到 Mac。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    #if DOT_HEALTH
                    if canRead {
                        healthLink("运动趋势与报告", detail: "查看 7 天或 30 天趋势，按需交给 GPT 解读",
                                   icon: "chart.xyaxis.line", color: .pink) { trends = true }
                            .sheet(isPresented: $trends) { ActivityReportView(bridge: bridge) }
                        healthLink("运动记录", detail: "查看近期训练，或补记已完成的运动",
                                   icon: "figure.run.circle.fill", color: .indigo) { workouts = true }
                            .sheet(isPresented: $workouts) { WorkoutLog() }
                    }
                    #endif
                    if let report {
                        snapshot(report)
                        analysis(report)
                        export(report)
                    } else {
                        controls
                    }
                    if request != nil {
                        HStack {
                            ProgressView()
                            #if DOT_HEALTH
                            Text(inspecting ? "正在检查健康读取条件…" : "正在处理…")
                            #else
                            Text("正在处理…")
                            #endif
                            Spacer()
                            Button("取消") { stop() }
                        }
                    }
                    if !issue.isEmpty {
                        Text(issue).font(.callout).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .privacySensitive()
                .opacity(phase == .active ? 1 : 0)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LinearGradient(colors: [.pink.opacity(0.12), .indigo.opacity(0.08), .cyan.opacity(0.08)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
            .navigationTitle("健康日记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { clear(); dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { focused = nil }
                }
            }
            .onChange(of: agent) { _, _ in
                stop()
                reviewing = false
                reviewTarget = ""
                result = ""
            }
            .onChange(of: phase) { _, next in
                if next == .background { clear() }
            }
            .onDisappear { clear() }
        }
    }

    #if DOT_HEALTH
    private func healthLink(_ title: String, detail: String, icon: String, color: Color,
                            action: @escaping () -> Void) -> some View {
        Button {
            focused = nil
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.largeTitle).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding().modifier(HealthGlass())
        }
        .buttonStyle(.plain)
        .disabled(request != nil)
    }
    #endif

    private var controls: some View {
        VStack(alignment: .leading, spacing: 15) {
            if canRead {
                Picker("数据来源", selection: $manual) {
                    Text("Apple 健康").tag(false)
                    Text("手动填写").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: manual) { _, _ in clear() }
            } else {
                #if DOT_HEALTH
                Text("此设备暂时无法访问 Apple 健康或补记运动，可以手动填写今日数据。")
                    .font(.callout)
                #else
                Text("本次安装仅支持手动填写汇总。要查看运动趋势或补记运动，请按安装指南启用 HealthKit 后重新安装。")
                    .font(.callout)
                #endif
            }
            #if DOT_HEALTH
            if !typing {
                DisclosureGroup(isExpanded: $showAccess) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("仅检查设备与下方所选项目的授权流程，不读取记录，也不会申请权限。")
                        Button("检查所选项目") { inspect() }
                            .buttonStyle(.bordered)
                            .disabled(selected.isEmpty || request != nil)
                        if !inspection.isEmpty { Text(inspection).fontWeight(.medium) }
                        Text(HealthAccessIssue.settings)
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout).padding(.top, 8)
                } label: {
                    Label("健康读取检查", systemImage: "checkmark.shield").font(.headline)
                }
                .padding().modifier(HealthGlass())
            }
            #endif
            Text("选择今天的项目").font(.headline)
            VStack(spacing: 13) {
                ForEach(HealthField.allCases) { field in
                    VStack(spacing: 8) {
                        Toggle(isOn: Binding(get: { selected.contains(field) }, set: { active in
                            issue = ""
                            #if DOT_HEALTH
                            inspection = ""
                            #endif
                            if active { selected.insert(field) }
                            else { selected.remove(field); entered.removeValue(forKey: field) }
                        })) {
                            Label(field.title, systemImage: field.icon)
                        }
                        if typing && selected.contains(field) {
                            HStack(spacing: 8) {
                                TextField("输入整数", text: Binding(get: { entered[field] ?? "" },
                                                              set: { entered[field] = String($0.prefix(12)); issue = "" }))
                                    .keyboardType(.numberPad)
                                    .textFieldStyle(.roundedBorder)
                                    .focused($focused, equals: field)
                                    .accessibilityLabel(field.title + "，" + field.unit)
                                Text(field.unit).font(.callout)
                            }
                        }
                    }
                }
            }
            .tint(.pink)
            .padding().modifier(HealthGlass())
            if !typing {
                Text("今日汇总仅读取所选项目，不写入健康数据。iPhone 按本地时间汇总午夜至今的所有可用来源，含已同步的 Apple Watch 记录。缺少权限或没有记录时会跳过该项。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button { prepare() } label: {
                Label(typing ? "预览我填写的汇总" : "读取并预览今日汇总", systemImage: "heart.text.square")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(.indigo)
            .disabled(selected.isEmpty)
        }
        .disabled(request != nil)
    }

    private func snapshot(_ data: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(data.dateLabel).font(.headline.monospacedDigit())
                Spacer()
                Button("重新选择") { clear() }
            }
            Text(typing ? "手动填写" : "Apple 健康 · 读取时的汇总").font(.caption).foregroundStyle(.secondary)
            ForEach(data.fields) { field in
                LabeledContent {
                    Text("\(data.values[field] ?? 0) \(field.unit)").font(.body.monospacedDigit().weight(.semibold))
                } label: { Label(field.title, systemImage: field.icon) }
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if !typing {
                Button("重新读取") { clear(); prepare() }
                    .buttonStyle(.bordered).disabled(request != nil)
            }
            Divider()
            Text("本机速览").font(.headline)
            Text(data.localInsight).font(.callout).lineSpacing(3)
        }
        .padding().modifier(HealthGlass())
    }

    private func analysis(_ data: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("和 TizzyQ 回顾", systemImage: "sparkles").font(.headline)
            Text(agent).font(.subheadline.weight(.medium))
            Text("确认后会将以上数字和固定问题发给 OpenAI，按 API 用量计费。服务商可能保留数据。不附带记录日期、不搜索网页、不加入普通对话。")
                .font(.footnote).foregroundStyle(.secondary)
            if available {
                Button("查看并确认提问") { reviewTarget = agent; reviewing = true }
                    .buttonStyle(.bordered)
                    .disabled(request != nil)
                    .confirmationDialog("交给 \(reviewTarget)？", isPresented: $reviewing, titleVisibility: .visible) {
                        Button("同意发送给 OpenAI 一次") {
                            analyze(data, target: reviewTarget)
                        }
                        Button("取消", role: .cancel) {}
                    } message: { Text(data.prompt) }
            } else {
                Text("要使用 GPT 回顾，请先设置 OpenAI API 密钥并选择 GPT 对话模型。").font(.callout)
            }
            if !result.isEmpty {
                Text(verbatim: result).font(.body).lineSpacing(4)
            }
            Text("AI 可能出错。仅供日常回顾，不能替代医疗建议。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().modifier(HealthGlass())
    }

    private func export(_ data: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("传到 Mac", systemImage: "macbook.and.iphone").font(.headline)
            Text("导出文件仅含日期、上方数字及格式版本。文件是明文，请在系统分享中选择隔空投送，并核对自己的 Mac。其他分享目标可能把文件存到云端。")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("允许分享这份汇总", isOn: $sharing)
            if sharing {
                ShareLink(item: DotHealthFile(report: data), preview: SharePreview("TizzyQ Dot 健康汇总")) {
                    Label("打开分享菜单", systemImage: "square.and.arrow.up")
                }.buttonStyle(.bordered)
                Text("在 Mac 的 TizzyQ Dot 健康窗口导入收到的 JSON 文件。用完后可删除该文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding().modifier(HealthGlass())
        .disabled(request != nil)
    }

    #if DOT_HEALTH
    private func inspect() {
        guard request == nil, phase == .active, !selected.isEmpty, !typing else { return }
        let fields = selected
        inspection = ""
        issue = ""
        inspecting = true
        request = Task { @MainActor in
            defer { if !Task.isCancelled { request = nil; inspecting = false } }
            do {
                let types = DotHealthReader.types(for: fields)
                guard types.count == fields.count else { throw HealthAccessIssue.unsupported }
                let result = try await HealthAccess.inspect(Set(types.values.map { $0 as HKObjectType }))
                guard !Task.isCancelled, phase != .background else { return }
                inspection = result
            } catch {
                guard !Task.isCancelled else { return }
                inspection = HealthAccessIssue.classify(error, requesting: true).text
            }
        }
    }
    #endif

    private func prepare() {
        guard phase == .active, request == nil, !selected.isEmpty else { return }
        focused = nil
        issue = ""
        let now = Date()
        let day = HealthReport.dayCode(now)
        if typing {
            var values: [HealthField: Int] = [:]
            for field in HealthField.allCases where selected.contains(field) {
                guard let n = field.integer(entered[field] ?? "") else {
                    issue = "请检查\(field.title)并输入有效整数，单位为\(field.unit)。"
                    return
                }
                values[field] = n
            }
            report = try? HealthReport(day: day, values: values)
            return
        }
        #if DOT_HEALTH
        let fields = selected
        inspection = ""
        note = ""
        request = Task { @MainActor in
            defer { if !Task.isCancelled { request = nil } }
            do {
                let result = try await DotHealthReader().load(fields, until: now)
                guard !Task.isCancelled, phase != .background else { return }
                if result.values.isEmpty {
                    issue = result.note.isEmpty ? HealthAccessIssue.noRecords.text : result.note
                } else {
                    report = try HealthReport(day: day, values: result.values)
                    note = result.note
                }
            } catch is HealthReport.Invalid {
                guard !Task.isCancelled else { return }
                issue = HealthAccessIssue.invalid.text
            } catch {
                guard !Task.isCancelled else { return }
                issue = HealthAccessIssue.classify(error).text
            }
        }
        #endif
    }

    private func analyze(_ data: HealthReport, target: String) {
        guard data == report, target == agent, available, request == nil else { return }
        issue = ""
        result = ""
        request = Task { @MainActor in
            do {
                guard !Task.isCancelled else { return }
                guard target == agent, available, data == report else { request = nil; return }
                let turn = try await bridge.askTurn(data.prompt, history: [], useProject: false)
                guard !Task.isCancelled else { return }
                result = turn.answer
            } catch {
                guard !Task.isCancelled else { return }
                issue = AssistantIssue.userMessage(error)
            }
            request = nil
        }
    }

    private func stop() {
        #if DOT_HEALTH
        inspecting = false
        #endif
        request?.cancel()
        request = nil
    }

    private func clear() {
        stop()
        sharing = false
        reviewing = false
        reviewTarget = ""
        note = ""
        issue = ""
        result = ""
        entered.removeAll()
        report = nil
        #if DOT_HEALTH
        inspection = ""
        #endif
    }
}

#if DOT_HEALTH
private extension HealthField {
    var identifier: HKQuantityTypeIdentifier {
        switch self {
        case .steps: return .stepCount
        case .metres: return .distanceWalkingRunning
        case .kilocalories: return .activeEnergyBurned
        case .exerciseMinutes: return .appleExerciseTime
        case .averageBPM: return .heartRate
        }
    }
    var hkUnit: HKUnit {
        switch self {
        case .steps: return .count()
        case .metres: return .meter()
        case .kilocalories: return .kilocalorie()
        case .exerciseMinutes: return .minute()
        case .averageBPM: return HKUnit.count().unitDivided(by: .minute())
        }
    }
}

@MainActor
private final class DotHealthReader {
    private let store = HKHealthStore()

    static func types(for fields: Set<HealthField>) -> [HealthField: HKQuantityType] {
        var types: [HealthField: HKQuantityType] = [:]
        for field in fields {
            types[field] = HKObjectType.quantityType(forIdentifier: field.identifier)
        }
        return types
    }

    func load(_ fields: Set<HealthField>, until end: Date) async throws -> (values: [HealthField: Int], note: String) {
        let types = Self.types(for: fields)
        let reads = Set(types.values.map { $0 as HKObjectType })
        let bounds = try await HealthAccess.authorize(reads, in: store)
        let midnight = Calendar.current.startOfDay(for: end)
        var results: [HealthField: Int] = [:]
        var notes = HealthReadNotes()
        for field in HealthField.allCases where fields.contains(field) {
            try HealthAccess.checkDevice()
            guard let type = types[field] else {
                notes.append(field.title, .unsupported)
                continue
            }
            let start = max(midnight, bounds[type] ?? midnight)
            if start > midnight { notes.append(field.title, .limited) }
            guard start < end else { continue }
            let filter = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate, .strictEndDate])
            do {
                let value: Double? = try await withCheckedThrowingContinuation { reply in
                    let mean = field == .averageBPM
                    let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: filter,
                                                  options: mean ? .discreteAverage : .cumulativeSum) { _, stats, error in
                        if let error { reply.resume(throwing: error); return }
                        let quantity = mean ? stats?.averageQuantity() : stats?.sumQuantity()
                        reply.resume(returning: quantity?.doubleValue(for: field.hkUnit))
                    }
                    store.execute(query)
                }
                guard let value else {
                    notes.append(field.title, .noRecords)
                    continue
                }
                if let n = field.rounded(value) { results[field] = n }
                else { notes.append(field.title, .invalid) }
            } catch {
                let cause = HealthAccessIssue.classify(error)
                if cause == .locked || cause == .cancelled { throw cause }
                notes.append(field.title, cause)
            }
        }
        try HealthAccess.checkDevice()
        return (results, notes.text)
    }
}
#endif
