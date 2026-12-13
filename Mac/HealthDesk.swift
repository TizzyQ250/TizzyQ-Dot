import SwiftUI
import UniformTypeIdentifiers
import AppKit
import Combine

private struct DeskGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if opaque {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

@MainActor
struct HealthDesk: View {
    @State private var report: HealthReport?
    @State private var opening = false
    @State private var reviewing = false
    @State private var reviewedModel = ""
    @State private var key = ""
    @State private var model = PromptRules.standardModel
    @State private var request: Task<Void, Never>?
    @State private var answer = ""
    @State private var issue = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Companion(mood: request == nil ? .wave : .focus, size: 70)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("健康日记").font(.title2.bold())
                        Text("从 iPhone 带回一天的记录").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if report != nil {
                        Button("清空本窗口") { clear() }
                    }
                }
                if let report {
                    summary(report)
                    cloud(report)
                } else {
                    instructions
                }
                if !issue.isEmpty {
                    Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 440, idealWidth: 540, minHeight: 420, idealHeight: 640)
        .background(LinearGradient(colors: [.pink.opacity(0.1), .indigo.opacity(0.07), .cyan.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
        .fileImporter(isPresented: $opening, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            clear()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { report = try HealthReport.readFile(url) }
            catch { issue = "读取失败。请重新选择 TizzyQ Dot 从 iPhone 发来的原始 JSON 文件，大小不超过 512 字节。" }
        }
        .privacySensitive()
        .onDisappear { clear() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in clear() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in clear() }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("在 iPhone 的 TizzyQ Dot 打开「健康日记」，选择要汇总的项目。", systemImage: "iphone")
            Label("检查数字并允许分享，使用隔空投送将 JSON 文件发送到这台 Mac。", systemImage: "square.and.arrow.up")
            Label("导入后先在本机查看。使用 AI 前需要单独确认。", systemImage: "lock.shield")
            Button { opening = true; issue = "" } label: {
                Label("导入健康汇总…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(.indigo)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DeskGlass())
    }

    private func summary(_ data: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(data.dateLabel).font(.headline.monospacedDigit())
            ForEach(data.fields) { field in
                HStack {
                    Label(field.title, systemImage: field.icon)
                    Spacer()
                    Text("\(data.values[field] ?? 0) \(field.unit)").font(.body.monospacedDigit().weight(.semibold))
                }
            }
            Divider()
            Text("本机速览").font(.headline)
            Text(data.localInsight).lineSpacing(3)
            Text("请与手机核对数字和日期。导入文件可能包含手动输入，无法核实来源。清空窗口不会删除原文件，用完后请自行移除。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .modifier(DeskGlass())
    }

    private func cloud(_ data: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("让 TizzyQ 回顾这一天", systemImage: "sparkles").font(.headline)
            Text("确认后由这台 Mac 通过 OpenAI API 发送所选数字和固定问题。不会附带记录日期、原文件或聊天记录，不搜索网页。按用量计费，服务商可能保留数据。")
                .font(.callout).foregroundStyle(.secondary)
            if request == nil {
                HStack {
                    Text("GPT 对话模型")
                    TextField(PromptRules.standardModel, text: $model)
                        .textFieldStyle(.roundedBorder)
                        .disableAutocorrection(true)
                        .privacySensitive()
                }
                if selectedModel == nil {
                    Text("请输入支持对话的 GPT 模型名称。")
                        .font(.caption).foregroundStyle(.red)
                }
                SecureField("输入本次使用的 OpenAI API 密钥", text: $key)
                    .textFieldStyle(.roundedBorder).privacySensitive()
                if !key.isEmpty && !validKey {
                    Text("请检查 OpenAI 个人 API 密钥。")
                        .font(.caption).foregroundStyle(.red)
                }
                Text("Mac 需独立输入密钥，只用于这一次请求，不写入磁盘。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("查看并确认发送…") {
                    guard let selectedModel, validKey else { return }
                    reviewedModel = selectedModel
                    reviewing = true
                }
                    .disabled(!validKey || selectedModel == nil)
                    .confirmationDialog("使用 OpenAI · \(reviewedModel) 分析？", isPresented: $reviewing, titleVisibility: .visible) {
                        Button("同意发送给 OpenAI 一次") { send(data) }
                        Button("取消", role: .cancel) {}
                    } message: { Text(data.prompt) }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在等待回答…")
                    Spacer()
                    Button("取消") { stop() }
                }
            }
            if !answer.isEmpty {
                Divider()
                Text(verbatim: answer).lineSpacing(4)
            }
            Text("AI 可能出错。仅供日常回顾，不能替代医疗建议。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .modifier(DeskGlass())
    }

    private var credential: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedModel: String? {
        guard let id = try? PromptRules.model(model), ModelCatalog.isChatModel(id) else { return nil }
        return id
    }
    private var validKey: Bool {
        credential.hasPrefix("sk-") && !credential.lowercased().hasPrefix("sk-ant-") &&
        (16...1024).contains(credential.utf8.count) && credential.utf8.allSatisfy { (33...126).contains(Int($0)) }
    }

    private func send(_ data: HealthReport) {
        guard data == report, request == nil, validKey, let chosen = selectedModel, chosen == reviewedModel else { return }
        let service = PhoneCloud(key: credential, model: chosen)
        key = ""
        answer = ""
        issue = ""
        request = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let turn = try await service.ask(data.prompt, history: [])
                guard !Task.isCancelled else { return }
                answer = turn.answer
            } catch {
                guard !Task.isCancelled else { return }
                issue = "未能完成分析。请检查 Mac 网络、API 密钥、余额和模型权限。"
            }
            request = nil
        }
    }

    private func stop() {
        request?.cancel()
        request = nil
    }

    private func clear() {
        stop()
        report = nil
        reviewing = false
        reviewedModel = ""
        issue = ""
        key = ""
        model = PromptRules.standardModel
        answer = ""
    }
}
