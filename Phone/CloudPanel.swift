import SwiftUI

@MainActor
struct CloudEntry: View {
    @ObservedObject var relay: CodexRelay
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "icloud.fill")
                    .font(.title2).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text("云端与账号").font(.subheadline.bold())
                    Text(relay.ready ? "ChatGPT · 原生 Dot · Codex 中转已连接" : "登录 ChatGPT · 原生 Dot · Codex")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// Keep official login in the system browser or official app. The optional
// Watch relay uses only its own server credential and cannot borrow that login.
@MainActor
struct CloudPanel: View {
    let bridge: PhoneBridge
    @ObservedObject private var relay: CodexRelay
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var showWeb = false
    @State private var showDot = false
    @State private var opening = false
    @State private var failedToOpen = false
    @State private var configuring = false
    @State private var forget = false
    @State private var replace = false
    @State private var endpoint = ""
    @State private var token = ""
    @State private var issue = ""
    @State private var pending = false
    @FocusState private var editing: Field?
    private enum Field { case address, secret }

    init(bridge: PhoneBridge) {
        self.bridge = bridge
        self.relay = bridge.codex
    }

    private var busy: Bool { pending || relay.busy }
    private var changed: Bool { endpoint != relay.endpoint || !token.isEmpty }
    private var canSave: Bool {
        !busy && !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !token.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    official
                    watchRelay
                }
                .padding()
                .privacySensitive()
                .opacity(phase == .active ? 1 : 0)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DotSky())
            .navigationTitle("云端与账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                if editing != nil {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("收起键盘") { editing = nil }
                    }
                }
            }
            .sheet(isPresented: $showDot) { NativeDotSheet(bridge: bridge) }
            .alert("未能打开官方页面", isPresented: $failedToOpen) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请检查 iPhone 的浏览器和访问限制。")
            }
            .onChange(of: phase) { _, next in
                if next == .background { token = ""; editing = nil }
            }
            .onDisappear { token = "" }
        }
    }

    private var official: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Companion(mood: .wave, size: 60).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("ChatGPT").font(.title3.bold())
                    Text("官方 App 或浏览器会保留有效的登录状态。过期后请重新登录。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button { showWeb = true } label: {
                Label("ChatGPT 网页 · 登录与历史", systemImage: "safari")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .sheet(isPresented: $showWeb) { ChatGPTWebPanel() }
            HStack(spacing: 10) {
                Button { showDot = true } label: {
                    Label("原生 Dot", systemImage: "phone.bubble.fill")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                Button { launch("https://chatgpt.com/codex") } label: {
                    Label("Codex", systemImage: "chevron.left.forwardslash.chevron.right")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .font(.subheadline.weight(.semibold))
            Text("在 iPhone 的 ChatGPT App 里进入 Dot 或 Codex。Dot 网页版需用电脑打开 chatgpt.com/dots。")
                .font(.footnote)
            DisclosureGroup("用官方 App 远程连接 Mac") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("在 Mac 的 ChatGPT 中打开 Settings → Connections → Control this Mac or PC，选择 Set up 或 Add。")
                    Text("在 iPhone 的 ChatGPT 使用相同账号和工作区，扫描 Mac 上的二维码，然后进入 Codex。此方式无需自建服务器。")
                    Link("查看官方连接指南", destination: URL(string: "https://learn.chatgpt.com/docs/remote-connections")!)
                }
                .font(.footnote).padding(.top, 8)
            }
            .font(.subheadline.weight(.medium))
            Text("TizzyQ Dot 不读取登录凭证或自动同步官方对话。本应用内的 GPT 对话与实时语音使用单独计费的 OpenAI API。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .disabled(opening)
        .padding(18).modifier(DotGlass(radius: 26))
    }

    private var watchRelay: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("手表上的 Codex", systemImage: "applewatch").font(.headline)
                Spacer(minLength: 0)
                if busy { ProgressView().accessibilityLabel("正在连接服务器") }
            }
            Text("通过 iPhone 连接你自己的 HTTPS 中转服务，可在手表查看任务进度。服务器允许时，也能提交项目任务。")
                .font(.footnote).foregroundStyle(.secondary)
            if relay.configured {
                status
            }
            DisclosureGroup(isExpanded: $configuring) {
                settings.padding(.top, 10)
            } label: {
                Label(relay.configured ? "修改服务器" : "配置个人服务器", systemImage: "server.rack")
                    .font(.subheadline.bold())
            }
            .disabled(busy)
            .onChange(of: configuring) { _, expanded in
                editing = nil
                endpoint = expanded ? relay.endpoint : ""
                token = ""
                issue = ""
            }
            if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(.red) }
            DisclosureGroup("在个人服务器上授权 Codex CLI") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("仅在你亲自运行 codex login --device-auth 且自己的服务器显示设备码时继续。")
                    Text("只在 auth.openai.com 输入本人生成的码。切勿分享，也不要使用他人发来的码。授权过期后请重新操作。")
                    Button { launch("https://auth.openai.com/codex/device") } label: {
                        Label("已看到设备码，打开官方授权页", systemImage: "arrow.up.right.square")
                            .frame(minHeight: 44)
                    }
                    .disabled(opening)
                }
                .font(.footnote).padding(.top, 8)
            }
            .font(.subheadline.weight(.medium))
            if relay.configured {
                Button("断开并删除本机配置", role: .destructive) { forget = true }
                    .font(.subheadline).frame(minHeight: 44)
                    .disabled(busy)
                    .confirmationDialog("断开个人服务器？", isPresented: $forget, titleVisibility: .visible) {
                        Button("删除本机配置", role: .destructive) { disconnect() }
                    } message: {
                        Text("将移除本机保存的连接令牌和任务记录。已提交的任务会继续运行，ChatGPT 和服务器上的登录保持不变。")
                    }
            }
        }
        .padding(18).modifier(DotGlass(radius: 26))
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(relay.ready ? (relay.canSubmit ? "已连接 · 可提交任务" : "已连接 · 只读") : "已保存 · 待检查",
                  systemImage: relay.ready ? "checkmark.circle.fill" : "circle.dotted")
                .font(.subheadline.bold())
                .foregroundStyle(relay.ready ? Color.teal : Color.secondary)
            Text(relay.endpoint).font(.footnote).foregroundStyle(.secondary)
            if !relay.project.isEmpty {
                Label(relay.project, systemImage: "folder").font(.subheadline)
            }
            if !relay.taskId.isEmpty {
                Label("最近任务 · \(taskState)", systemImage: "checklist").font(.subheadline)
            }
            if !relay.message.isEmpty {
                Text(relay.message).font(.footnote)
            }
            HStack {
                Button("检查连接") { request(refresh: false) }
                if !relay.taskId.isEmpty {
                    Button("刷新任务") { request(refresh: true) }
                }
            }
            .font(.subheadline.bold())
            .buttonStyle(.bordered)
            .disabled(busy || (configuring && changed))
        }
    }

    private var taskState: String {
        switch relay.state {
        case "queued", "pending": return "排队中"
        case "running", "in_progress": return "进行中"
        case "completed", "done", "succeeded": return "已完成"
        case "failed": return "失败"
        case "cancelled", "canceled": return "已取消"
        case "unknown": return "进度未知"
        case "": return "待查询"
        default: return relay.state
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("仅填写你信任的服务器地址和该服务器生成的中转令牌。不要填写 ChatGPT 密码、API 密钥或设备码。")
                .font(.footnote)
            TextField("https://你的服务器", text: $endpoint)
                .keyboardType(.URL)
                .focused($editing, equals: .address)
                .submitLabel(.next).onSubmit { editing = .secret }
                .accessibilityLabel("服务器 HTTPS 地址")
            SecureField("中转令牌", text: $token)
                .focused($editing, equals: .secret)
                .submitLabel(.done).onSubmit { editing = nil }
            Text("地址可带端口，请去掉路径和参数。配置将存入本机钥匙串。检查连接时会把中转令牌发往上面的服务器。")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                if relay.configured { replace = true }
                else { save() }
            } label: {
                Label("保存并检查连接", systemImage: "lock.shield")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent).disabled(!canSave)
            .confirmationDialog("更新服务器配置？", isPresented: $replace, titleVisibility: .visible) {
                Button("更新并检查连接") { save() }
            } message: {
                Text("更换服务器或令牌后，本机将清除最近的任务记录。")
            }
        }
        .textFieldStyle(.roundedBorder)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private func launch(_ address: String) {
        guard phase == .active, !opening, let url = URL(string: address) else { return }
        editing = nil
        opening = true
        openURL(url) { accepted in
            opening = false
            failedToOpen = !accepted
        }
    }

    private func request(refresh: Bool) {
        guard phase == .active, !busy, relay.configured else { return }
        pending = true
        issue = ""
        Task { @MainActor in
            defer { pending = false }
            if refresh { await relay.refreshTask() }
            else { await relay.check() }
        }
    }

    private func save() {
        guard phase == .active, canSave else { return }
        editing = nil
        do {
            try relay.save(endpoint: endpoint, token: token)
            token = ""
            configuring = false
            request(refresh: false)
        } catch { issue = error.localizedDescription }
    }

    private func disconnect() {
        guard phase == .active, !busy else { return }
        editing = nil
        do {
            try relay.clear()
            endpoint = ""
            token = ""
            issue = ""
            configuring = false
        } catch { issue = error.localizedDescription }
    }
}
