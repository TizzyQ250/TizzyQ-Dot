import Foundation
#if DOT_HEALTH
import HealthKit
import UIKit
#endif

/// Only fixed actionable messages are shown. Never display an underlying
/// description, source identifier, sample, or another app's error text.
enum HealthAccessIssue: Error, Equatable {
    case unavailable, locked, background, restricted, usage, signature
    case authorization, pending, cancelled, unsupported, noRecords, limited
    case invalid, request(Int?), query(Int?)

    static let settings = "在 iPhone 的「健康」App 点头像 → App 与服务 → TizzyQ Dot，核对所选项目的读取权限和允许访问的日期范围。"

    var text: String {
        switch self {
        case .unavailable: return "这台设备当前无法使用 Apple 健康。请在配对的 iPhone 上检查。"
        case .locked: return "健康数据库处于锁定状态。请用密码解锁 iPhone，保持亮屏后重试。"
        case .background: return "请回到 TizzyQ Dot 前台后重试。"
        case .restricted: return "系统限制了 Apple 健康访问。请检查设备管理或使用限制。"
        case .usage: return "安装包缺少健康数据用途说明。请更新 iPhone 应用后重试。"
        case .signature: return "系统提示 HealthKit 签名授权异常。请在 Mac 检查 iPhone 目标的 HealthKit 能力和开发描述文件，用原团队重新签名安装。"
        case .authorization: return "系统未允许这次访问。\(Self.settings)"
        case .pending: return "授权流程尚未完成。请在前台点读取，并完成系统授权。"
        case .cancelled: return "已取消健康授权。需要时可以重新点读取。"
        case .unsupported: return "此系统无法使用这项指标，请先取消勾选再试。"
        case .noRecords: return "没有读到记录。可能没有数据、手表尚未同步或未开放读取。\(Self.settings)"
        case .limited: return "系统仅开放了部分日期。只能统计可读取的时段，请按需在「健康」里检查允许的日期范围。"
        case .invalid: return "读数或日期超出可用范围，未计入汇总。请核对「健康」中的记录。"
        case .request(let code):
            return "健康授权请求未完成\(Self.codeLabel(code))。请先只勾选步数重试，若仍失败请在 Mac 检查 HealthKit 签名。"
        case .query(let code):
            return "查询健康记录失败\(Self.codeLabel(code))。请检查「健康」中是否有对应时段的数据，稍后重新读取。"
        }
    }

    private static func codeLabel(_ code: Int?) -> String {
        guard let code else { return "" }
        return "（HK \(code)）"
    }

    static func classify(_ error: Error, requesting: Bool = false) -> Self {
        if let known = error as? Self { return known }
        if error is CancellationError { return .cancelled }
        var current = error as NSError
        var healthCode: Int?
        // Signing errors may be wrapped in an XPC or authorization error.
        // Look for an explicit entitlement clue, never infer one from no data.
        for _ in 0..<4 {
            let details = [NSLocalizedDescriptionKey, NSLocalizedFailureReasonErrorKey, NSDebugDescriptionErrorKey]
                .compactMap { current.userInfo[$0] as? String }.joined(separator: " ").lowercased()
            if details.contains("com.apple.developer.healthkit") || details.contains("healthkit entitlement") {
                return .signature
            }
            if details.contains("nshealthshareusagedescription") || details.contains("nshealthupdateusagedescription") {
                return .usage
            }
            #if DOT_HEALTH
            if current.domain == HKErrorDomain { healthCode = current.code }
            #endif
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        #if DOT_HEALTH
        if let code = healthCode {
            switch HKError.Code(rawValue: code) {
            case .errorHealthDataUnavailable: return .unavailable
            case .errorHealthDataRestricted: return .restricted
            case .errorDatabaseInaccessible: return .locked
            case .errorAuthorizationDenied: return .authorization
            case .errorAuthorizationNotDetermined: return .pending
            case .errorUserCanceled: return .cancelled
            case .errorNoData: return .noRecords
            default: break
            }
        }
        #endif
        return requesting ? .request(healthCode) : .query(healthCode)
    }

    /// For trend comparisons drop an incomplete leading day instead of
    /// treating a short window as a full day, even across a DST transition.
    static func firstFullDay(from first: Date, calendar: Calendar) -> Date? {
        let start = calendar.startOfDay(for: first)
        return first == start ? start : calendar.date(byAdding: .day, value: 1, to: start)
    }
}

/// Keep available values when another metric has no samples or fails.
struct HealthReadNotes {
    private var groups: [(HealthAccessIssue, [String])] = []
    mutating func append(_ item: String, _ issue: HealthAccessIssue) {
        if let index = groups.firstIndex(where: { $0.0 == issue }) {
            if !groups[index].1.contains(item) { groups[index].1.append(item) }
        } else {
            groups.append((issue, [item]))
        }
    }
    var text: String {
        groups.map { $0.1.joined(separator: "、") + " · " + $0.0.text }.joined(separator: "\n")
    }
}

#if DOT_HEALTH
@MainActor
enum HealthAccess {
    static func checkDevice() throws {
        try Task.checkCancellation()
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthAccessIssue.unavailable }
        guard UIApplication.shared.isProtectedDataAvailable else { throw HealthAccessIssue.locked }
        guard UIApplication.shared.applicationState != .background else { throw HealthAccessIssue.background }
        let usage = Bundle.main.object(forInfoDictionaryKey: "NSHealthShareUsageDescription") as? String
        guard usage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw HealthAccessIssue.usage
        }
    }

    /// An authorization request status describes whether a sheet is needed.
    /// It is not a read grant. This check never reads a sample or opens a sheet.
    static func inspect(_ types: Set<HKObjectType>) async throws -> String {
        try checkDevice()
        guard !types.isEmpty else { throw HealthAccessIssue.unsupported }
        let status = try await HKHealthStore().statusForAuthorizationRequest(toShare: [], read: types)
        try checkDevice()
        switch status {
        case .shouldRequest: return "还需系统确认。点「读取并预览今日汇总」时，按需允许你选择的项目。"
        case .unnecessary: return "已处理授权选择。系统不会说明哪些项目已允许读取。没有数据时请在「健康」里核对。"
        default: return "系统尚未确定是否需要授权。请在本页点读取，按系统提示操作。"
        }
    }

    /// Read only the exact types selected by the user. After a prior decision
    /// avoid invoking authorization again. A status lookup is advisory.
    static func authorize(_ types: Set<HKObjectType>, in store: HKHealthStore) async throws -> [HKObjectType: Date] {
        try checkDevice()
        guard !types.isEmpty else { throw HealthAccessIssue.unsupported }
        let status = try? await store.statusForAuthorizationRequest(toShare: [], read: types)
        try checkDevice()
        if status != .unnecessary {
            do {
                try await store.requestAuthorization(toShare: [], read: types)
            } catch {
                throw HealthAccessIssue.classify(error, requesting: true)
            }
            try checkDevice()
        }
        // iOS 27+ can disclose a limited date range. A missing entry cannot
        // distinguish full access from a denial. Xcode 26 keeps the normal path.
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let bounds = try? await store.earliestAuthorizedSampleDate(for: types)
            try checkDevice()
            return bounds ?? [:]
        }
        #endif
        return [:]
    }
}
#endif
