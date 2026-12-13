#if DOT_HEALTH
import Foundation
import HealthKit
import SwiftUI
import UIKit

private extension WorkoutKind {
    var activity: HKWorkoutActivityType {
        switch self {
        case .walk: return .walking
        case .run: return .running
        case .cycling: return .cycling
        case .swim: return .swimming
        case .hike: return .hiking
        case .strength: return .traditionalStrengthTraining
        case .yoga: return .yoga
        case .pilates: return .pilates
        case .intervals: return .highIntensityIntervalTraining
        case .dance: return .dance
        case .rowing: return .rowing
        case .other: return .other
        }
    }

    static func label(for type: HKWorkoutActivityType) -> String {
        if let known = allCases.first(where: { $0.activity == type }) { return known.title }
        switch type {
        case .functionalStrengthTraining: return "功能性力量训练"
        case .coreTraining: return "核心训练"
        case .elliptical: return "椭圆机"
        case .basketball: return "篮球"
        case .badminton: return "羽毛球"
        case .soccer: return "足球"
        case .tennis: return "网球"
        case .tableTennis: return "乒乓球"
        case .jumpRope: return "跳绳"
        case .mindAndBody: return "身心训练"
        case .stairClimbing: return "爬楼梯"
        case .taiChi: return "太极"
        case .cooldown: return "整理放松"
        default: return "其他训练（类型 \(type.rawValue)）"
        }
    }
}

// Never export workout samples, metadata or times to the assistant or Mac.
private struct WorkoutRow: Identifiable {
    let id: UUID
    let type: HKWorkoutActivityType
    let start: Date
    let end: Date
    let detail: String

    init(_ workout: HKWorkout) {
        id = workout.uuid
        type = workout.workoutActivityType
        start = workout.startDate
        end = workout.endDate
        let duration = workout.duration / 60
        let length = duration < 1 ? "不足 1 分钟" : duration.formatted(.number.precision(.fractionLength(0...1))) + " 分钟"
        if let distance = workout.totalDistance?.doubleValue(for: .meter()), distance > 0, distance.isFinite {
            let text = distance >= 1000
                ? (distance / 1000).formatted(.number.precision(.fractionLength(0...2))) + " 公里"
                : distance.formatted(.number.precision(.fractionLength(0))) + " 米"
            detail = length + " · " + text
        } else {
            detail = length
        }
    }
}

@MainActor
private final class WorkoutStore {
    enum Issue: Error { case locked, unavailable, writeDenied, duplicate, saveUncertain }
    static let shared = WorkoutStore()
    private let health = HKHealthStore()
    private var gate = WorkoutWriteGate()

    private func checkAccess() throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Issue.unavailable }
        guard UIApplication.shared.isProtectedDataAvailable else { throw Issue.locked }
    }

    func recent() async throws -> (rows: [WorkoutRow], limited: Bool) {
        // Authorization completion says nothing about whether the user granted
        // read access. Never use authorizationStatus(for:) to guess that.
        let type = HKObjectType.workoutType()
        let bounds = try await HealthAccess.authorize([type], in: health)
        let now = Date()
        guard let month = Calendar.current.date(byAdding: .day, value: -30, to: now) else {
            throw HealthAccessIssue.invalid
        }
        let start = max(bounds[type] ?? month, month)
        guard start < now else { throw HealthAccessIssue.limited }
        let range = HKQuery.predicateForSamples(withStart: start, end: now, options: [.strictStartDate, .strictEndDate])
        let query = HKSampleQueryDescriptor<HKWorkout>(
            predicates: [.workout(range)],
            sortDescriptors: [SortDescriptor(\HKWorkout.startDate, order: .reverse)],
            limit: 50
        )
        let rows = try await query.result(for: health)
        try HealthAccess.checkDevice()
        return (rows.map(WorkoutRow.init), start > month)
    }

    // The caller must present and confirm the immutable entry before requesting
    // write permission. No data is collected in the background.
    func saveConfirmed(_ entry: WorkoutEntry) async throws -> Bool {
        try checkAccess()
        guard gate.begin(entry) else { throw Issue.duplicate }
        var saved = false
        defer { gate.finish(entry, saved: saved) }
        let type = HKObjectType.workoutType()
        try await health.requestAuthorization(toShare: [type], read: [])
        guard health.authorizationStatus(for: type) == .sharingAuthorized else { throw Issue.writeDenied }
        try checkAccess()
        guard entry.end <= Date() else { throw WorkoutEntry.Invalid.unfinished }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = entry.kind.activity
        configuration.locationType = .unknown
        let builder = HKWorkoutBuilder(healthStore: health, configuration: configuration, device: nil)
        do {
            try await builder.beginCollection(at: entry.start)
            try await builder.addMetadata([
                HKMetadataKeyWasUserEntered: NSNumber(value: true),
                HKMetadataKeySyncIdentifier: entry.id,
                HKMetadataKeySyncVersion: NSNumber(value: 1)
            ])
            try await builder.endCollection(at: entry.end)
            try checkAccess()
        } catch {
            builder.discardWorkout()
            throw error
        }
        do {
            // Per Apple, a nil workout without an error means the save succeeded
            // but the device locked before HealthKit could return the object.
            let result = try await builder.finishWorkout()
            saved = true
            return result != nil
        } catch {
            throw Issue.saveUncertain
        }
    }
}

@MainActor
struct WorkoutLog: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var kind: WorkoutKind = .walk
    @State private var start = Date().addingTimeInterval(-3600)
    @State private var minutes = ""
    @State private var review: WorkoutEntry?
    @State private var confirming = false
    @State private var rows: [WorkoutRow] = []
    @State private var readTask: Task<Void, Never>?
    @State private var saving = false
    @State private var readNote = ""
    @State private var writeNote = ""
    @FocusState private var editing: Bool
    private var busy: Bool { saving || readTask != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(action: read) {
                        Label(readTask == nil ? "读取最近 30 天" : "正在读取…", systemImage: "calendar")
                    }
                    if !readNote.isEmpty { Text(readNote).font(.footnote) }
                } header: {
                    Text("Apple 健康")
                } footer: {
                    Text("只在你点读取后请求体能训练读取权限，显示最近 50 条。记录仅供本机查看，不会分享给 GPT 或 Mac。")
                }

                Section {
                    Picker("运动类型", selection: $kind) {
                        ForEach(WorkoutKind.allCases) { item in Text(item.title).tag(item) }
                    }
                    DatePicker("开始时间", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    HStack {
                        Text("时长")
                        TextField("输入整数", text: $minutes)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("运动时长，分钟")
                            .focused($editing)
                        Text("分钟")
                    }
                    Button(action: prepare) {
                        Label(saving ? "正在写入…" : "核对这次运动", systemImage: "checkmark.circle")
                    }
                    .disabled(minutes.isEmpty)
                    if !writeNote.isEmpty { Text(writeNote).font(.callout) }
                } header: {
                    Text("补记一次运动")
                } footer: {
                    Text("只补记已完成且没有重复记录的运动。先检查手表是否已同步。确认后只写入训练类型和时间，不估算步数、热量或距离。")
                }

                if !rows.isEmpty {
                    Section("最近运动") {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(WorkoutKind.label(for: row.type)).font(.headline)
                                Text(row.start.formatted(date: .abbreviated, time: .shortened))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Text(row.detail).font(.subheadline.monospacedDigit())
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .disabled(busy)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("运动记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(saving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { editing = false }
                }
            }
            .alert("核对这次运动", isPresented: $confirming, presenting: review) { entry in
                Button("取消", role: .cancel) { review = nil }
                Button("确认写入 Apple 健康") { save(entry) }
            } message: { entry in
                Text(reviewText(entry))
            }
            .onDisappear { clearReads() }
            .onChange(of: phase) { _, next in
                if next == .background {
                    clearReads()
                    confirming = false
                    review = nil
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
    }

    private func clearReads() {
        readTask?.cancel()
        readTask = nil
        rows = []
        readNote = ""
    }

    private func read() {
        guard phase == .active, !busy else { return }
        editing = false
        clearReads()
        readTask = Task { @MainActor in
            defer { if !Task.isCancelled { readTask = nil } }
            do {
                let (items, limited) = try await WorkoutStore.shared.recent()
                guard !Task.isCancelled, phase != .background else { return }
                rows = items
                readNote = rows.isEmpty
                    ? HealthAccessIssue.noRecords.text
                    : "已读取 \(rows.count) 条，见下方近期运动。"
                if limited { readNote += " " + HealthAccessIssue.limited.text }
            } catch {
                guard !Task.isCancelled else { return }
                readNote = HealthAccessIssue.classify(error).text
            }
        }
    }

    private func prepare() {
        guard !busy else { return }
        editing = false
        writeNote = ""
        do {
            let entry = try WorkoutEntry(kind: kind, start: start, duration: minutes)
            guard !rows.contains(where: {
                $0.type == entry.kind.activity && abs($0.start.timeIntervalSince(entry.start)) < 60 &&
                abs($0.end.timeIntervalSince(entry.end)) < 60
            }) else {
                writeNote = "已有相同时间和类型的运动，请先在「健康」中核对。"
                return
            }
            review = entry
            confirming = true
        } catch WorkoutEntry.Invalid.unfinished {
            writeNote = "结束时间晚于现在。请检查日期和时长。"
        } catch {
            writeNote = "请填写有效时间和 1 至 1440 的整数分钟。"
        }
    }

    private func reviewText(_ entry: WorkoutEntry) -> String {
        let first = entry.start.formatted(date: .abbreviated, time: .shortened)
        let last = entry.end.formatted(date: .abbreviated, time: .shortened)
        let warning = rows.contains { entry.overlaps(start: $0.start, end: $0.end) }
            ? "与已读取的运动时间重叠，请先核实。" : "请确认手表没有记录过这次运动。"
        return "\(entry.kind.title) · \(entry.minutes) 分钟\n从 \(first) 到 \(last)\n\(warning)\n确认后请求单独的体能训练写入权限，保存一条手动记录。"
    }

    private func save(_ entry: WorkoutEntry) {
        guard !busy, review == entry else { return }
        review = nil
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let returnedSample = try await WorkoutStore.shared.saveConfirmed(entry)
                clearReads()
                minutes = ""
                writeNote = returnedSample
                    ? "已写入 Apple 健康。点「读取最近 30 天」可刷新列表。"
                    : "Apple 健康已保存记录。解锁后再查看，请勿重复写入。"
            } catch WorkoutStore.Issue.locked {
                writeNote = HealthAccessIssue.locked.text
            } catch WorkoutStore.Issue.unavailable {
                writeNote = HealthAccessIssue.unavailable.text
            } catch WorkoutStore.Issue.duplicate {
                writeNote = "这次运动已提交过，请先在「健康」中核对。"
            } catch WorkoutStore.Issue.writeDenied {
                writeNote = "没有体能训练写入权限。可在「健康」的头像 → App 与服务中检查 TizzyQ Dot。"
            } catch WorkoutStore.Issue.saveUncertain {
                writeNote = "未能确认写入结果。请先在「健康」中核对，避免重复补记。"
            } catch {
                writeNote = "未写入。请解锁 iPhone，检查时间、健康权限和应用签名。"
            }
        }
    }
}
#endif
