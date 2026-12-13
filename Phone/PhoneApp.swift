import SwiftUI
import AVFoundation
import UIKit
import UniformTypeIdentifiers

@MainActor
private final class TizzyQAppDelegate: NSObject, UIApplicationDelegate {
    let bridge = PhoneBridge()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // A WatchConnectivity background launch may have no SwiftUI window.
        bridge.start()
        return true
    }
}

@main
@MainActor
struct TizzyQDotPhoneApp: App {
    @UIApplicationDelegateAdaptor(TizzyQAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            PhoneHome(bridge: appDelegate.bridge)
                .tint(.indigo)
        }
    }
}

private let actionColor = Color(red: 0.35, green: 0.24, blue: 0.72)

private func friendlyError(_ error: Error, fallback: String) -> String {
    if error is AssistantIssue || error is URLError { return AssistantIssue.userMessage(error) }
    return fallback
}

struct DotGlass: ViewModifier {
    var radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if opaque {
            content.background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8).allowsHitTesting(false))
        }
    }
}

struct DotSky: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if !opaque {
                LinearGradient(colors: [.purple.opacity(0.14), .clear, .indigo.opacity(0.11)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.mint.opacity(0.21), .clear], center: .topTrailing,
                               startRadius: 0, endRadius: 355)
            }
        }
        .ignoresSafeArea()
    }
}

@MainActor
private struct PhoneHome: View {
    private enum Panel: String, Identifiable {
        case settings, watch, health, picture, dictation, live, projects, nativeDot, cloud, xem, mac, chatGPTPage
        var id: String { rawValue }
    }
    @ObservedObject var bridge: PhoneBridge
    @StateObject private var speaker = PhoneSpeaker()
    // A search cannot carry earlier private chat messages across to a search tool.
    @State private var chatTurns: [ChatTurn] = []
    @State private var chatProject: String?
    @State private var webTurns: [ChatTurn] = []
    @State private var library = ConversationHistory()
    @State private var chatID = UUID()
    @State private var temporaryChat = false
    @State private var shelfOpen = false
    @State private var archiveWarning: String?
    @AppStorage("dotPhoneHistoryEnabled") private var saveLocally = true
    @AppStorage("dotPhoneHistoryNotice") private var historyNoticeRead = false
    @State private var web = false
    @State private var draft = ""
    @State private var otherDraft = ""
    @State private var pictureDraft = ""
    @State private var pending: String?
    @State private var request: Task<Void, Never>?
    @State private var error: String?
    @State private var panel: Panel?
    @State private var clearing = false
    @State private var dotIssue: String?
    @State private var pose = -1
    @State private var autoRead = false
    @State private var confirmReading = false
    @FocusState private var editing: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var turns: [ChatTurn] {
        if web { return webTurns }
        return chatProject == bridge.projectText ? chatTurns : []
    }
    private var canSaveSession: Bool {
        bridge.projectText.isEmpty && saveLocally && !temporaryChat && (library.item(chatID)?.isStored ?? true)
    }
    private var ready: Bool { bridge.hasKey }
    private var internet: Bool { ready && ModelCatalog.supportsWeb(bridge.model) }
    private var cloudSpeech: Bool { bridge.voice != "system" }
    private var speechLimit: Int { cloudSpeech && bridge.realtime ? RealtimeVoice.limit : 260 }
    private var question: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var needsSearch: Bool { web || PromptRules.isWeb(question) }
    private var outbound: String { web && !PromptRules.isWeb(question) ? "联网查：" + question : question }
    private let poses: [Companion.Mood] = [.giggle, .morning, .celebrate, .explore, .agree, .gratitude, .lullaby, .discover]
    private var mood: Companion.Mood {
        if pending != nil { return web ? .explore : .focus }
        if speaker.current != nil { return speaker.loading ? .focus : .speaking }
        if error != nil { return .sad }
        if editing { return .listening }
        if poses.indices.contains(pose) { return poses[pose] }
        if let last = turns.last {
            return web ? .discover : Companion.replyMood(user: last.question, reply: last.answer)
        }
        return ready ? .wave : .idle
    }
    private var canClear: Bool {
        !chatTurns.isEmpty || !webTurns.isEmpty || pending != nil || error != nil ||
        !draft.isEmpty || !otherDraft.isEmpty || !pictureDraft.isEmpty
    }

    var body: some View {
        NavigationStack {
            thread
                .background(DotSky())
                .safeAreaInset(edge: .top, spacing: 0) {
                    if bridge.anyWatchCall { watchRelay }
                    else if bridge.webInvitation { webInvitation }
                    else if !bridge.dotDraft.isEmpty { dotTaskNotice }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { composer }
                .navigationTitle(web ? "联网查" : (library.item(chatID)?.title ?? "TizzyQ Dot"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("对话历史", systemImage: "sidebar.left") { showShelf() }
                            .accessibilityHint("搜索、新建或继续此 iPhone 上的普通对话")
                            .disabled(pending != nil)
                        Button("新对话", systemImage: "square.and.pencil") {
                            selectConversation(nil)
                        }
                        .disabled(pending != nil || !bridge.projectText.isEmpty)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { present(.nativeDot) } label: {
                            Text("原生 Dot").font(.subheadline.weight(.semibold))
                        }
                        .accessibilityHint("查看 ChatGPT 官方 App 的通话入口和任务草稿，无需 API 密钥")
                        Button("模型和声音", systemImage: "slider.horizontal.3") { present(.settings) }
                            .disabled(pending != nil)
                    }
                }
                .confirmationDialog("清空当前对话、联网记录和草稿？", isPresented: $clearing, titleVisibility: .visible) {
                    Button("清空当前窗口", role: .destructive) { clearCurrentWindow() }
                } message: {
                    Text("当前普通对话的本机记录、联网记录和画图草稿也会清空。其他对话、原生 Dot 草稿、已生成的图片、手表记录和密钥会保留。")
                }
                .sheet(item: $panel) { item in
                    Group {
                        switch item {
                        case .settings: PhoneSettings(bridge: bridge) { keepDraft in
                            if !bridge.hasKey { library.clearTemporary() }
                            else if !keepDraft { _ = pauseCurrentChat() }
                            reset(keepDraft: keepDraft)
                        }
                        case .watch: WatchConnectionPanel(bridge: bridge)
                        case .mac: PhoneMacPanel()
                        case .chatGPTPage: ChatGPTWebPanel()
                        case .health: HealthPanel(bridge: bridge)
                        case .live: LiveView(bridge: bridge)
                        case .projects: ProjectPanel(bridge: bridge)
                        case .nativeDot: NativeDotSheet(bridge: bridge)
                        case .cloud: CloudPanel(bridge: bridge)
                        case .xem: XEMPanel(bridge: bridge)
                        case .picture: ImageStudio(bridge: bridge, prompt: $pictureDraft)
                        case .dictation:
                            if ready && !web && question.isEmpty {
                                DotDictation(text: $draft, cloudRead: cloudSpeech, sayOnce: sendVoiceTurn)
                            } else {
                                DotDictation(text: $draft)
                            }
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if bridge.anyWatchCall { watchRelay }
                    }
                }
                .alert("暂时无法朗读", isPresented: $speaker.showError) {
                    Button("好", role: .cancel) {}
                } message: { Text(speaker.errorMessage) }
                .alert("未能暂存 Dot 任务", isPresented: Binding(
                    get: { dotIssue != nil }, set: { if !$0 { dotIssue = nil } }
                )) {
                    if !bridge.dotDraft.isEmpty {
                        Button("查看已有草稿") { present(.nativeDot) }
                    }
                    Button("好", role: .cancel) {}
                } message: { Text(dotIssue ?? "") }
                .onChange(of: bridge.projectText) { _, _ in projectChanged() }
                .onAppear { readHistory() }
                .onChange(of: bridge.anyWatchCall) { _, relaying in
                    if relaying {
                        autoRead = false
                        speaker.stop()
                        if panel == .live || panel == .dictation || panel == .mac { panel = nil }
                    }
                }
                .onChange(of: phase) { _, next in
                    if next == .background { speaker.stop(); autoRead = false }
                    if next == .active { bridge.start(); readHistory() }
                }
        }
        .accessibilityHidden(shelfOpen)
        .allowsHitTesting(!shelfOpen)
        .overlay(alignment: .leading) {
            if shelfOpen { historyOverlay }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
    }

    private var historyOverlay: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.28).ignoresSafeArea()
                    .onTapGesture { closeShelf() }.accessibilityHidden(true)
                ConversationShelf(history: $library, saving: $saveLocally, activeID: chatID,
                                  model: bridge.model, projectActive: !bridge.projectText.isEmpty,
                                  canClear: canClear, open: selectConversation, deletedCurrent: forgetCurrentChat,
                                  clearWindow: { closeShelf(); clearing = true }, close: closeShelf)
                    .frame(width: min(382, proxy.size.width * 0.92))
                    .frame(maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                    .shadow(color: .black.opacity(0.12), radius: 16, x: 7)
            }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .leading))
    }

    private var dotTaskNotice: some View {
        Button { present(.nativeDot) } label: {
            HStack(spacing: 10) {
                Image(systemName: "envelope.open.fill").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("原生 Dot · 有一条待核对任务").font(.subheadline.weight(.semibold))
                    Text("草稿暂存在本机，点此查看或修改")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
            }
            .multilineTextAlignment(.leading)
            .padding(12).modifier(DotGlass(radius: 20))
        }
        .padding(.horizontal, 12)
    }

    private var webInvitation: some View {
        HStack(spacing: 10) {
            Image(systemName: "applewatch")
            Text("从手表接续").font(.subheadline)
            Spacer(minLength: 0)
            Button("ChatGPT 网页") {
                bridge.dismissWebInvitation()
                present(.chatGPTPage)
            }
            .buttonStyle(.borderedProminent)
            Button { bridge.dismissWebInvitation() } label: { Image(systemName: "xmark.circle") }
                .accessibilityLabel("忽略手表请求")
        }
        .padding(12)
        .modifier(DotGlass(radius: 20))
        .padding(.horizontal, 12)
    }

    private var watchRelay: some View {
        HStack(spacing: 10) {
            Image(systemName: "applewatch.radiowaves.left.and.right").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(bridge.xemWatchCalling ? "手表 · xem 语音助手" : "Apple Watch 实时通话中").font(.subheadline.bold())
                Text(bridge.xemWatchCalling ? "iPhone 本机识别 · 文字发往选定的第三方模型" : "iPhone 正在转发音频给 OpenAI · 按量计费")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("挂断", role: .destructive) {
                if bridge.xemWatchCalling { bridge.endXEMWatchCall() }
                else { bridge.endWatchCall() }
            }
                .buttonStyle(.bordered).fixedSize()
        }
        .padding(12)
        .modifier(DotGlass(radius: 20))
        .padding(.horizontal, 12)
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        if !historyNoticeRead { historyNotice }
                        if let archiveWarning {
                            Label(archiveWarning, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        welcome
                    }.id("top")
                    if !ready || (web && !internet) {
                        setup
                    } else if turns.isEmpty && pending == nil {
                        suggestions
                    }
                    ForEach(turns) { turn in
                        exchange(turn).id(turn.id)
                    }
                    if let pending {
                        userBubble(pending)
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(web ? "正在查找网页来源…" : "TizzyQ 正在想…").foregroundStyle(.secondary)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: pending) { _, question in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    if question == nil, error == nil, let id = turns.last?.id {
                        proxy.scrollTo(id, anchor: .top)
                    } else {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            .onChange(of: web) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: chatID) { _, _ in
                if let last = turns.last { proxy.scrollTo(last.id, anchor: .top) }
                else { proxy.scrollTo("top", anchor: .top) }
            }
        }
    }

    private var historyNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("在此 iPhone 保存", isOn: $saveLocally).font(.headline).tint(.indigo)
            Text("普通对话保存在本机，左上角可查看和删除。联网查、项目、通话、健康、xem API 与未发送的草稿不加入历史。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("知道了") { historyNoticeRead = true }
                .font(.subheadline.bold()).frame(minHeight: 40)
        }.padding(14).modifier(DotGlass(radius: 20))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Button {
                    editing = false
                    pose = (pose + 1) % poses.count
                } label: {
                    Companion(mood: mood, size: 88)
                        .background(Circle().fill(.purple.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(pending != nil || speaker.current != nil || error != nil)
                .accessibilityLabel("和 TizzyQ 互动")
                .accessibilityHint("轻点切换小龙动作")
                VStack(alignment: .leading, spacing: 7) {
                    Text(web ? "联网查" : "你好，我是 TizzyQ")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                    Button { present(.watch) } label: {
                        HStack(spacing: 4) {
                            Label(bridge.watchStatus, systemImage: "applewatch")
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .foregroundStyle(bridge.watchReady ? Color.teal : Color.secondary)
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint("打开手表安装与连接，检查当前手表")
                    Button { present(.settings) } label: {
                        HStack(spacing: 4) {
                            Text(bridge.model).multilineTextAlignment(.leading)
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .font(.footnote.weight(.medium))
                    }
                    .disabled(pending != nil)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Button { present(.mac) } label: {
                    Label("连接 Mac", systemImage: "laptopcomputer")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 34)
                }
                .buttonStyle(.bordered).disabled(bridge.anyWatchCall || pending != nil)
                Spacer()
                if !web {
                    Button { showShelf() } label: {
                        Label(canSaveSession ? "本机历史" : "临时对话",
                              systemImage: canSaveSession ? "clock.arrow.circlepath" : "eye.slash")
                            .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }
                    .disabled(pending != nil)
                }
            }
            CloudEntry(relay: bridge.codex) { present(.cloud) }
            Button { present(.xem) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.text.bubble.right.fill")
                    Text("xem API").font(.subheadline.bold())
                    Text("多模型对话 · 语音助手").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("配置第三方模型并使用语音助手，无需 OpenAI 密钥")
            Picker("窗口", selection: Binding(get: { web }, set: switchWindow)) {
                Text("对话").tag(false)
                Text("联网查").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(pending != nil)
            HStack(spacing: 8) {
                Button { present(.picture) } label: {
                    Label(bridge.imageBusy ? "画图中" : "画图", systemImage: "paintpalette.fill")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .tint(.indigo)
                Button { if pauseCurrentChat() { present(.projects) } } label: {
                    Label("项目", systemImage: bridge.projectText.isEmpty ? "folder.fill" : "folder.badge.checkmark")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .tint(.teal)
                Button { present(.health) } label: {
                    Label("健康", systemImage: "heart.fill")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .tint(.pink)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.76)
            .disabled(pending != nil)
            if !bridge.projectText.isEmpty {
                Label("已启用项目摘录 · 仅用于普通对话和实时通话", systemImage: "checkmark.circle.fill")
                    .font(.footnote).foregroundStyle(.teal)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .modifier(DotGlass(radius: 28))
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            if web {
                Text("联网查通过 iPhone 搜索网页。请在 OpenAI 中选择支持搜索的模型并设置个人 API 密钥。")
            } else {
                Text("当前窗口使用 OpenAI API，需添加个人密钥并按用量计费。使用第三方服务请打开上方的「xem API」。")
            }
            if !ready {
                Button { present(.nativeDot) } label: {
                    Label("原生 Dot · 无需 API 密钥", systemImage: "phone.bubble.fill")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered).tint(.indigo)
            }
            Button { present(.settings) } label: {
                Label("设置模型和声音", systemImage: "slider.horizontal.3")
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(actionColor)
        }
        .font(.callout)
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if web {
                Text("搜索会使用本窗口的历史记录。回答下方可打开引用网页。OpenAI 搜索可能额外收费。")
                    .font(.subheadline).foregroundStyle(.secondary)
                suggestion("这周有哪些值得留意的天文现象？", icon: "moon.stars")
                suggestion("帮我查 Apple 最近更新的健康功能。", icon: "newspaper")
            } else {
                Text("点「实时通话」可以连续聊。点「听写」或输入框可以先编辑文字，再确认发送。")
                    .font(.subheadline).foregroundStyle(.secondary)
                suggestion("陪我做两分钟的放松练习。", icon: "wind")
                suggestion("帮我挑出今天最重要的三件事。", icon: "list.number")
                if internet {
                    Button { switchWindow(true) } label: {
                        Label("去联网查找最新消息", systemImage: "globe").frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private func suggestion(_ text: String, icon: String) -> some View {
        Button {
            draft = text
            editing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.indigo)
                Text(text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.down.left").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private func exchange(_ turn: ChatTurn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            userBubble(turn.question)
            Text(turn.displayAnswer).lineSpacing(4).textSelection(.enabled)
            if !turn.sources.isEmpty {
                Label("网页来源 · \(turn.sources.count)", systemImage: "globe")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(turn.sources.enumerated()), id: \.offset) { index, source in
                    if let url = URL(string: source.url), url.scheme?.lowercased() == "https",
                       let host = url.host, !host.isEmpty, url.user == nil, url.password == nil {
                        Link(destination: url) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("[\(index + 1)] \(source.title.isEmpty ? host : source.title)")
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                    if !source.title.isEmpty && source.title != host {
                                        Text(host).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }
                            .font(.footnote).padding(12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
            }
            if !turn.spokenAnswer.isEmpty {
                SpeakerButton(speaker: speaker, bridge: bridge, id: turn.id,
                              text: turn.spokenAnswer, label: turn.answer.count > speechLimit ? "朗读前 \(speechLimit) 字" : "朗读")
                    .disabled(pending != nil || bridge.anyWatchCall)
            }
            if !web && !PromptRules.isWeb(turn.question) && turns.last?.id == turn.id {
                Button { prepareDotTask(turn) } label: {
                    Label("用这个问题起草 Dot 任务", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 32)
                }
                .buttonStyle(.bordered)
                .disabled(pending != nil)
                .accessibilityHint("只暂存你的问题。请在原生 Dot 页面核对，不会自动发送。")
            }
            DotCopyTurn(user: turn.question, reply: turn.answer)
        }
    }

    private func userBubble(_ text: String) -> some View {
        Text(text).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 10)
            .background(actionColor, in: RoundedRectangle(cornerRadius: 18))
            .padding(.leading, 36)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var composer: some View {
        VStack(spacing: 5) {
            HStack(spacing: 10) {
                Button { present(ready ? .live : .settings) } label: {
                    Label("实时通话", systemImage: "waveform")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(actionColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(pending != nil || bridge.anyWatchCall)
                .accessibilityHint(ready ? "使用 OpenAI API 语音，按用量计费。原生 Dot 的声音在 ChatGPT 官方 App 中。" : "先添加 OpenAI 密钥，或点上方原生 Dot 查看官方通话入口")
                Button { present(.dictation) } label: {
                    Label("听写", systemImage: "mic.fill").frame(minHeight: 44)
                }
                .accessibilityHint("先听写，然后编辑文字再发送")
                .disabled(pending != nil || bridge.anyWatchCall)
                Spacer(minLength: 0)
                readControl.disabled(bridge.anyWatchCall)
            }
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .padding(.top, 8)
            Text("\(bridge.liveModel) 按 API 用量计费。原生语音请用 ChatGPT。")
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityHint("如要听原生 Dot 的声音，请在 ChatGPT 官方 App 中通话。")
            HStack(alignment: .bottom, spacing: 8) {
                Button { switchWindow(!web) } label: {
                    Image(systemName: web ? "bubble.left.fill" : "globe").font(.title3)
                        .frame(width: 44, height: 44).background(.indigo.opacity(0.13), in: Circle())
                }
                .disabled(pending != nil)
                .accessibilityLabel(web ? "回对话" : "联网查")
                TextField(web ? "输入要查的内容…" : "打字问 TizzyQ…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($editing)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 21))
                    .disabled(pending != nil)
                if pending == nil {
                    Button(action: send) {
                        Image(systemName: needsSearch ? "magnifyingglass.circle.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 40)).frame(width: 44, height: 44)
                    }
                    .disabled(!ready || question.isEmpty || outbound.count > 600 || (needsSearch && !internet))
                    .accessibilityLabel(needsSearch ? "联网搜索" : "发送")
                } else {
                    Button(action: cancel) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 40)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("停止生成")
                }
            }
            if !ready || (needsSearch && !internet) {
                Button { present(.settings) } label: {
                    Label(ready ? "选择支持联网的 GPT 模型" : "添加 OpenAI 密钥后发送", systemImage: "gearshape")
                        .font(.footnote).padding(.vertical, 5)
                }
            } else {
                HStack(spacing: 8) {
                    Text("\(min(turns.count, bridge.memory))/\(bridge.memory) 轮")
                        .monospacedDigit()
                        .accessibilityLabel("本次上下文 \(min(turns.count, bridge.memory)) 轮，最多 \(bridge.memory) 轮")
                    if !needsSearch && !bridge.projectText.isEmpty {
                        Label("项目已开", systemImage: "folder.fill").foregroundStyle(.teal)
                    } else if !needsSearch && !canSaveSession {
                        Label("临时", systemImage: "lock").foregroundStyle(.indigo)
                    }
                    usageNote.multilineTextAlignment(.center)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
        .modifier(DotGlass(radius: 30)).padding(.horizontal, 10).padding(.bottom, 6)
        .confirmationDialog("自动朗读这次会话的新回答？", isPresented: $confirmReading, titleVisibility: .visible) {
            Button("开启自动朗读") { autoRead = true }
        } message: {
            Text(cloudSpeech ? "每次会把回答的前 \(speechLimit) 字发给 OpenAI 合成 AI 语音，单独计费。打开设置或进入后台后关闭。" :
                    "iPhone 会用系统语音朗读前 260 字。打开设置或进入后台后关闭。")
        }
    }

    private var readControl: some View {
        Button {
            if speaker.current != nil || autoRead {
                speaker.stop()
                autoRead = false
            } else { confirmReading = true }
        } label: {
            Label(speaker.current != nil ? "停读" : (autoRead ? "已开启" : "自动读"),
                  systemImage: speaker.current != nil ? "stop.circle" : (autoRead ? "speaker.wave.2.fill" : "speaker"))
                .frame(minHeight: 44)
        }
        .accessibilityHint(autoRead || speaker.current != nil ? "停止播放并关闭自动朗读" : "开启自动朗读")
    }

    @ViewBuilder private var usageNote: some View {
        if outbound.count > 500 {
            Text("\(outbound.count) / 600").foregroundStyle(outbound.count > 600 ? Color.red : Color.secondary)
        } else if needsSearch {
            Text(internet ? "OpenAI 联网查 · 仅使用搜索记录，可能额外收费" : "请先设置支持联网查的 OpenAI 模型")
        } else {
            Text(cloudSpeech ? "OpenAI 按量计费 · AI 语音另计费" : "OpenAI 按量计费 · 系统语音")
        }
    }

    private func readHistory() {
        guard phase == .active, !library.loaded else { return }
        do { try library.load(); archiveWarning = nil }
        catch { archiveWarning = error.localizedDescription }
    }

    /// Preserve each ordinary draft in memory. Never collect an active project,
    /// a search draft, a live transcript or any data from the other sheets.
    @discardableResult
    private func pauseCurrentChat() -> Bool {
        guard pending == nil else { return false }
        guard bridge.projectText.isEmpty else { return true }
        readHistory()
        let text = web ? otherDraft : draft
        library.draft(text, id: chatID, model: bridge.model, save: canSaveSession)
        if !text.isEmpty && library.item(chatID)?.draft != text {
            archiveWarning = "暂时无法保留草稿，先复制文字或清理历史后再试。"
            return false
        }
        return true
    }

    private func showShelf() {
        guard pending == nil, panel == nil else { return }
        speaker.stop()
        editing = false
        autoRead = false
        _ = pauseCurrentChat()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { shelfOpen = true }
    }

    private func closeShelf() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { shelfOpen = false }
    }

    private func selectConversation(_ item: ConversationRecord?) {
        guard pending == nil, bridge.projectText.isEmpty else { return }
        if item?.id != chatID, !pauseCurrentChat() { closeShelf(); return }
        speaker.stop()
        editing = false
        autoRead = false
        pose = -1
        error = nil
        if web { otherDraft = draft }
        web = false
        chatID = item?.id ?? UUID()
        temporaryChat = item?.isStored == false
        chatProject = ""
        chatTurns = item?.turns ?? []
        draft = item?.draft ?? ""
        closeShelf()
    }

    private func forgetCurrentChat() {
        guard bridge.projectText.isEmpty else { return }
        speaker.stop()
        autoRead = false
        if web { otherDraft = "" }
        else { draft = ""; error = nil; pose = -1 }
        chatID = UUID()
        temporaryChat = false
        chatProject = nil
        chatTurns = []
        archiveWarning = nil
    }

    private func clearCurrentWindow() {
        do {
            if library.item(chatID) != nil { try library.delete(chatID) }
            reset()
            archiveWarning = nil
        } catch { archiveWarning = error.localizedDescription }
    }

    private func remember(_ recent: [ChatTurn]) {
        let save = canSaveSession
        if !save { temporaryChat = true }
        do {
            let combined = recent.map { $0.question + "\n" + $0.answer }.joined(separator: "\n")
            guard try !PhoneBridge.containsOpenAIKey(combined), try !XEMService.containsKey(combined)
            else { throw ConversationHistory.Problem.restricted }
            // After opt-out, an explicit continuation forks to memory. The
            // existing file remains unchanged until the user deletes it.
            if !save, let old = library.item(chatID), old.isStored, !old.turns.isEmpty {
                library.draft("", id: chatID, model: bridge.model, save: false)
                chatID = UUID()
            }
            try library.record(id: chatID, model: bridge.model, turns: recent, save: save)
            archiveWarning = nil
        } catch {
            archiveWarning = (error as? ConversationHistory.Problem)?.errorDescription ?? "本轮未存入历史，请先检查手机解锁状态。"
        }
    }

    private func switchWindow(_ next: Bool) {
        guard next != web, pending == nil else { return }
        speaker.stop()
        editing = false
        let previous = draft
        draft = otherDraft
        otherDraft = previous
        error = nil
        pose = -1
        web = next
    }

    private func present(_ next: Panel) {
        guard !bridge.anyWatchCall || (next != .live && next != .dictation && next != .mac) else { return }
        speaker.stop()
        if next != .dictation { autoRead = false }
        editing = false
        panel = next
    }

    private func prepareDotTask(_ turn: ChatTurn) {
        // Only an explicit tap on the latest ordinary exchange can stage a task.
        // Never include the answer, previous messages, project excerpt or editor draft.
        guard !web, pending == nil, phase == .active, !PromptRules.isWeb(turn.question),
              let current = turns.last, current.id == turn.id else { return }
        do {
            _ = try bridge.prepareDotDraft(current.question)
            dotIssue = nil
            present(.nativeDot)
        } catch {
            dotIssue = friendlyError(error, fallback: "请检查问题内容，稍后再试。")
        }
    }

    private func send() { sendTurn(readOnce: false) }

    private func sendVoiceTurn(_ words: String) {
        guard ready, !web, !PromptRules.isWeb(words), pending == nil, question.isEmpty,
              phase == .active, (try? PromptRules.question(words)) != nil else { return }
        draft = words
        sendTurn(readOnce: true)
    }

    private func sendTurn(readOnce: Bool) {
        let text = outbound
        guard ready, pending == nil, !question.isEmpty, text.count <= 600, !needsSearch || internet else { return }
        speaker.stop()
        editing = false
        error = nil
        // Keep a previously unfinished search draft intact even with a manually entered web prefix.
        if !web && needsSearch {
            let previousSearch = otherDraft
            web = true
            otherDraft = ""
            draft = previousSearch
        } else { draft = "" }
        pose = -1
        pending = text
        let search = web
        let project = bridge.projectText
        let history = turns
        let originatingID = chatID
        request = Task { @MainActor in
            do {
                guard !Task.isCancelled else { return }
                guard search || bridge.projectText == project else { projectChanged(); return }
                let turn = try await bridge.askTurn(text, history: history)
                guard !Task.isCancelled else { return }
                guard search || bridge.projectText == project else { projectChanged(); return }
                guard search || originatingID == chatID else { return }
                if search { webTurns = Array((history + [turn]).suffix(bridge.memory)) }
                else {
                    let recent = Array((history + [turn]).suffix(project.isEmpty ? 32 : bridge.memory))
                    chatProject = project
                    chatTurns = recent
                    if project.isEmpty { remember(recent) }
                }
                if (autoRead || readOnce) && !bridge.anyWatchCall && panel != .nativeDot &&
                    phase == .active && !turn.spokenAnswer.isEmpty {
                    speaker.play(id: turn.id, text: turn.spokenAnswer, bridge: bridge)
                }
            } catch {
                guard !Task.isCancelled else { return }
                guard search || bridge.projectText == project else { projectChanged(); return }
                if draft.isEmpty { draft = text }
                self.error = friendlyError(error, fallback: "没有收到回答，请检查设置后重试。")
            }
            pending = nil
            request = nil
        }
    }

    private func cancel() {
        request?.cancel()
        request = nil
        if let pending, draft.isEmpty { draft = pending }
        pending = nil
    }

    private func projectChanged() {
        // Web search is isolated from projects. Cancel an ordinary pending
        // request and discard the prior ordinary transcript and draft.
        chatID = UUID()
        temporaryChat = false
        chatProject = nil
        chatTurns = []
        if web {
            otherDraft = ""
            return
        }
        cancel()
        speaker.stop()
        autoRead = false
        draft = ""
        pose = -1
        error = nil
    }

    private func reset(keepDraft: Bool = false) {
        chatID = UUID()
        temporaryChat = false
        cancel()
        speaker.stop()
        autoRead = false
        if !keepDraft {
            draft = ""
            otherDraft = ""
            pictureDraft = ""
            web = false
        }
        chatProject = nil
        chatTurns = []
        webTurns = []
        pose = -1
        error = nil
    }
}

@MainActor
private struct WatchConnectionPanel: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.dismiss) private var dismiss

    private var hint: String {
        switch bridge.watchState {
        case .checking, .switching: return "让两台设备靠近并保持解锁，等待系统连接。"
        case .failed, .unsupported: return "请确认 iPhone 支持 Apple Watch 配对，重新打开两端 App 再检查。"
        case .unpaired: return "先在 iPhone 的 Watch App 里配对手表。"
        case .missing: return "如果刚安装，请稍等片刻。仍未检测到时，按下方步骤在 Watch App 里安装。"
        case .installed: return "已检测到 App。请在当前手表上打开 TizzyQ Dot，再检查连接。"
        case .online: return "轻点下方自检，等待手表回执。不会录音、读取健康数据或调用模型。"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(bridge.watchStatus, systemImage: bridge.watchReady ? "checkmark.circle.fill" : "applewatch")
                        .font(.headline)
                        .foregroundStyle(bridge.watchReady ? Color.teal : Color.primary)
                    Text(hint).font(.subheadline)
                    Button { bridge.testWatch() } label: {
                        HStack {
                            Label("双向连接自检", systemImage: "arrow.left.arrow.right")
                            if bridge.linkTesting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(bridge.linkTesting)
                    if !bridge.linkReport.isEmpty {
                        Text(bridge.linkReport).font(.subheadline)
                    }
                    Button { bridge.start() } label: {
                        HStack {
                            Label("重新检查", systemImage: "arrow.clockwise")
                            Spacer()
                            if let time = bridge.watchCheckedAt {
                                Text(time, format: .dateTime.hour().minute().second())
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .accessibilityLabel("上次检查 \(time.formatted(date: .omitted, time: .standard))")
                            }
                        }
                    }
                } header: {
                    Text("当前活动手表")
                } footer: {
                    Text("iPhone 每次只连接一块手表。请在 Watch App 核对机型，分别检查 Series 6 和 Ultra 3。")
                }
                Section("切换和安装") {
                    Label("在 iPhone 打开 Watch App，轻点「所有手表」，选择要使用的手表。若已开启自动切换，请先戴好并解锁目标手表。", systemImage: "1.circle")
                    Label("回到「我的手表」，轻点「App」（部分版本直接下滑），在「可用 App」中找到 TizzyQ Dot，轻点「安装」。已安装可跳过这一步。", systemImage: "2.circle")
                    Label("等图标出现在手表上，打开两端的 TizzyQ Dot，回到这里点「重新检查」。换另一块表时重复以上步骤。", systemImage: "3.circle")
                }
                .font(.subheadline)
                Section("找不到 App 或一直在安装") {
                    Text("请检查蓝牙、Wi-Fi 和手表剩余空间。开发版还需要有效签名。请在 Mac 上运行安装助手，检查目标手表的开发者模式和签名。")
                    Text("双向自检需要两端都更新到 3.5 或更新版本。安装由 Watch App 或 Xcode 完成。切表会结束原手表的通话和等待中的请求，已提交的请求仍可能计费。")
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            .scrollContentBackground(.hidden)
            .background(DotSky())
            .navigationTitle("手表安装与连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { bridge.start() }
        }
    }
}

@MainActor
private struct PhoneSettings: View {
    @ObservedObject var bridge: PhoneBridge
    @StateObject private var speaker = PhoneSpeaker()
    let clear: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var openModel: String
    @State private var voice: String
    @State private var style: String
    @State private var speed: Double
    @State private var memory: Int
    @State private var realtime: Bool
    @State private var speechModels: VoiceModels
    @State private var voiceAccount: Set<String>?
    @State private var voiceLookup: Task<Void, Never>?
    @State private var probe: VoiceProbe?
    @State private var probeResult: String?
    @State private var customID: String
    @State private var newKey = ""
    @State private var checkWatch = false
    @State private var deleting = false
    @State private var error: String?
    @AppStorage("dot.live.openai.consent.v1") private var liveConsent = false
    @AppStorage("dot.silenceMS") private var silenceMS: Int = 650
    @State private var sampleID = UUID()
    @State private var catalogue = false
    @State private var account: [String]?
    @State private var lookup: Task<Void, Never>?

    init(bridge: PhoneBridge, clear: @escaping (Bool) -> Void) {
        self.bridge = bridge
        self.clear = clear
        _openModel = State(initialValue: bridge.model)
        _style = State(initialValue: bridge.style)
        _speed = State(initialValue: bridge.speed)
        _memory = State(initialValue: bridge.memory)
        _realtime = State(initialValue: bridge.realtime)
        _speechModels = State(initialValue: bridge.speechModels)
        let personal = PromptRules.isCustomVoice(bridge.voice)
        _voice = State(initialValue: personal ? "custom" : bridge.voice)
        _customID = State(initialValue: personal ? bridge.voice : "")
    }

    private var savedKey: Bool { bridge.hasKey }
    private var key: String { newKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var wrongKey: Bool { key.lowercased().hasPrefix("sk-ant-") }
    private var modelID: String { openModel.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedVoice: String {
        voice == "custom" ? customID.trimmingCharacters(in: .whitespacesAndNewlines) : voice
    }
    private var wantsRealtime: Bool { voice != "system" && realtime }
    private var realtimeCompatible: Bool {
        RealtimeVoice.voices.contains(voice) || PromptRules.isCustomVoice(selectedVoice)
    }
    private var invalidate: Bool {
        memory != bridge.memory || modelID != bridge.model || !key.isEmpty
    }
    private var changed: Bool {
        invalidate || speechModels != bridge.speechModels || selectedVoice != bridge.voice || speed != bridge.speed ||
            style != bridge.style || wantsRealtime != bridge.realtime
    }
    private var canSave: Bool {
        return ModelCatalog.isChatModel(modelID) &&
            (savedKey || !key.isEmpty) && !wrongKey && PromptRules.acceptsVoice(selectedVoice) &&
            speechModels.valid && (voice == "system" ||
                (wantsRealtime ? realtimeCompatible : speechModels.permitsTTS(selectedVoice)))
    }
    private var sample: String {
        switch style {
        case "温柔": return "忙了一天，辛苦啦。我们慢慢来，一步就好。"
        case "沉静": return "闭上眼睛，慢慢吸一口气，再轻轻呼出来。"
        case "元气": return "准备好了吗？三、二、一，我们出发！"
        case "讲故事": return "很久以前，有一条小龙，把整片星空藏在了翅膀里。"
        case "播报": return "现在是你的专注时间。下一次休息在二十五分钟后。"
        default: return "嗨，我是 TizzyQ。今天有什么开心的事吗？"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                memorySection
                voiceCheck
                callSettings
                voiceSection
                connectionSection
            }
            .scrollContentBackground(.hidden)
            .background(DotSky())
            .navigationTitle("模型和声音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(changed ? "取消" : "完成") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(!changed || !canSave)
                }
            }
            .sheet(isPresented: $catalogue) {
                ModelBrowser(selected: $openModel, account: account)
            }
            .sheet(isPresented: $checkWatch) {
                WatchConnectionPanel(bridge: bridge)
            }
            .onChange(of: newKey) { _, _ in cancelLookup() }
            .onChange(of: changed) { _, _ in speaker.stop(); stopProbe() }
            .onChange(of: silenceMS) { _, _ in stopProbe() }
            .onChange(of: bridge.anyWatchCall) { _, active in if active { stopProbe() } }
            .onChange(of: phase) { _, next in
                if next != .active { stopProbe() }
                if next == .background { speaker.stop(); cancelLookup() }
            }
            .onDisappear {
                speaker.stop()
                stopProbe()
                if !catalogue { cancelLookup() }
            }
            .confirmationDialog("删除本机的 OpenAI 密钥？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除密钥", role: .destructive) { forget() }
            } message: { Text("手机和手表将停用这枚密钥。草稿和临时图片会清空，已保存的本地对话仍保留，可在「对话历史」删除。OpenAI 账户中的密钥仍然有效。") }
            .alert("设置未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
            .alert("暂时无法试听", isPresented: $speaker.showError) {
                Button("好", role: .cancel) {}
            } message: { Text(speaker.errorMessage) }
        }
    }

    private var modelSection: some View {
        Section {
            credentials
            modelSelection
        } header: {
            Text("OpenAI · GPT")
        } footer: {
            if invalidate && savedKey { Text("更改对话模型、密钥或记忆长度会重置当前上下文和草稿。更换密钥还会清除临时图片。已保存的本地对话仍保留，可在「对话历史」删除。") }
        }
    }

    private var memorySection: some View {
        Section {
            Picker("临时记忆上限", selection: $memory) {
                ForEach(PromptRules.windows, id: \.self) { count in Text("\(count) 轮").tag(count) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("临时记忆上限")
        } footer: {
            Text("一问一答为一轮。此设置限制每次发给模型的最近对话轮数，不会删除已保存的本地对话。实际轮数还受字数和设备限制。上下文越长，费用可能越高。")
        }
    }

    @ViewBuilder private var credentials: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(savedKey ? "OpenAI 密钥已保存" : "OpenAI 个人 API 密钥",
                  systemImage: savedKey ? "checkmark.shield" : "key")
                .font(.subheadline)
            SecureField(savedKey ? "留空保留原密钥" : "粘贴 OpenAI API Key", text: $newKey)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .font(.system(.body, design: .monospaced))
            if wrongKey {
                Text("请填写你在 OpenAI 创建的密钥。").font(.footnote).foregroundStyle(.red)
            }
            Text("仅用于个人构建。密钥保存在这台 iPhone 的钥匙串里，手表不会接收密钥。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Link("管理 OpenAI 密钥", destination: URL(string: "https://platform.openai.com/api-keys")!)
    }

    @ViewBuilder private var modelSelection: some View {
        Button { catalogue = true } label: {
            HStack {
                Label("选择模型", systemImage: "square.stack.3d.up")
                Spacer()
                Text(account.map { "项目 \($0.count) 个" } ?? "预设 \(ModelCatalog.presets.count) 个")
                    .foregroundStyle(.secondary).font(.footnote)
                Image(systemName: "chevron.right").font(.footnote)
            }
        }
        Button(action: refresh) {
            HStack {
                Label(lookup == nil ? "从 OpenAI 刷新项目模型" : "正在获取项目模型…", systemImage: "arrow.clockwise")
                if lookup != nil { Spacer(); ProgressView() }
            }
        }
        .disabled(lookup != nil || wrongKey || (!savedKey && key.isEmpty))
        VStack(alignment: .leading, spacing: 8) {
            Text("当前模型 · 可填写自定义 ID").font(.caption).foregroundStyle(.secondary)
            TextField(PromptRules.standardModel, text: $openModel)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .font(.system(.subheadline, design: .monospaced))
            if modelID.lowercased().hasPrefix("sk-") {
                Text("密钥请填在上方的密钥栏中。").font(.footnote).foregroundStyle(.red)
            } else if !modelID.isEmpty && !ModelCatalog.isChatModel(modelID) {
                Text("请填写 GPT 对话模型 ID。图像模型请在「画图」中选择。").font(.footnote).foregroundStyle(.red)
            } else if !modelID.isEmpty {
                Text(ModelCatalog.usesChatCompletions(modelID) ? "Chat Completions · 仅对话" :
                     (ModelCatalog.supportsWeb(modelID) ? "Responses · 可尝试联网查" : "Responses · 仅对话"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        Text("API 按项目额度和实际用量计费。联网搜索和画图可能额外收费。模型和工具权限以项目实际响应为准。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var liveVoice: String {
        if PromptRules.isCustomVoice(selectedVoice) { return "已授权的自定义声音" }
        return RealtimeVoice.voices.contains(selectedVoice) ? selectedVoice.capitalized : "Marin"
    }

    private var selectedAudioModels: [String] {
        var ids = [speechModels.live]
        if speechModels.captions { ids.append(VoiceModels.transcriber) }
        if voice != "system" && !wantsRealtime { ids.append(speechModels.tts) }
        return ids
    }

    private var voiceCheck: some View {
        Section {
            NavigationLink(destination: VoiceCheck(bridge: bridge)) {
                Label("语音自检", systemImage: "stethoscope")
            }
            Button(action: verifyModels) {
                HStack {
                    Label("核对语音模型", systemImage: "checklist")
                    if voiceLookup != nil { Spacer(); ProgressView() }
                }
            }
            .disabled(voiceLookup != nil || wrongKey || (!savedKey && key.isEmpty))
            if let voiceAccount {
                ForEach(selectedAudioModels, id: \.self) { id in
                    LabeledContent(id, value: voiceAccount.contains(id) ? "项目可见" : "未列出")
                        .font(.footnote)
                }
            }
            Button(action: toggleProbe) {
                HStack {
                    Label(probe == nil ? "测试通话连接" : "停止连接测试", systemImage: "network")
                    if probe != nil { Spacer(); ProgressView() }
                }
            }
            .disabled(!savedKey || changed || bridge.anyWatchCall)
            if let probeResult {
                Text(probeResult).font(.footnote)
            }
        } header: {
            Text("语音与连接")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("「核对语音模型」用当前密钥查询 OpenAI 模型目录。列出模型不能保证有调用权限或余额。")
                Text("保存后可测试通话连接。测试用已保存的密钥和声音设置连接 OpenAI，最长 20 秒。不打开麦克风，不发对话或项目摘录，不请求生成语音。")
            }
        }
    }

    private var callSettings: some View {
        Section {
            Picker("通话模型", selection: $speechModels.live) {
                ForEach(VoiceModels.liveOptions, id: \.self) { id in Text(id).tag(id) }
            }
            LabeledContent("通话音色", value: liveVoice)
            Toggle("我的实时字幕", isOn: $speechModels.captions)
            Picker("停顿多久开始回应", selection: $silenceMS) {
                Text("快速").tag(420)
                Text("自然").tag(650)
                Text("耐心").tag(1000)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("实时通话 · 回应节奏")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("保存后，手机和手表下次通话使用此模型。我的字幕用 gpt-transcribe 转写，可能单独计费。关闭后仍会发送通话音频，保留对方字幕。")
                Text("停顿约 \(silenceMS) 毫秒后，系统判断这句话已说完。此项点选即保存，下次在 iPhone 或 Apple Watch 通话时生效。")
                Text("通话使用 OpenAI API，按用量单独计费。系统音色或不支持实时语音的音色会改用 Marin。若想听原生 Dot 的声音，请在 ChatGPT 官方 App 中通话。")
            }
        }
    }

    private var voiceSection: some View {
        Section {
            Picker("朗读声音", selection: $voice) {
                Text("系统中文").tag("system")
                ForEach(PromptRules.voices.dropFirst(), id: \.self) { name in
                    Text(realtime && !RealtimeVoice.voices.contains(name) ? "\(name.capitalized) · 仅 TTS" : "OpenAI · \(name.capitalized)").tag(name)
                }
                Text("已授权的自定义声音").tag("custom")
            }
            if voice == "custom" {
                TextField("voice_…", text: $customID)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled().privacySensitive()
                Text("只填本 API 项目已获授权的 OpenAI 自定义音色 ID。ChatGPT 内的语音名无法直接导入。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if voice != "system" { voiceControls }
            Text("“\(sample)”").font(.callout).foregroundStyle(.secondary)
            SpeakerButton(speaker: speaker, bridge: bridge, id: sampleID, text: sample, label: "试听")
                .disabled(changed || (voice != "system" && !bridge.hasKey))
        } header: {
            Text("声音")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if changed { Text("先点右上角「保存」，再试听。") }
                if voice != "system" {
                    Text("OpenAI 声音由 AI 生成。试听和朗读都会将文字发给 OpenAI 并单独计费。")
                } else {
                    Text("系统朗读在设备上合成，实际声音因设备而异。")
                }
            }
        }
    }

    @ViewBuilder private var voiceControls: some View {
        Toggle("使用 Realtime 生成语音", isOn: $realtime)
        if realtime {
            if !realtimeCompatible {
                Text("请改选 Marin、Cedar 等支持 Realtime 的音色，填写有效的授权音色 ID，或关闭 Realtime。")
                    .font(.footnote).foregroundStyle(.red)
            }
            Text("使用通话模型 \(speechModels.live)，手机最多读前 110 字。Realtime 可能改变措辞，请以原文为准。中断也可能计费。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Picker("朗读模型", selection: $speechModels.tts) {
                ForEach(VoiceModels.ttsOptions, id: \.self) { id in Text(id).tag(id) }
            }
            if !speechModels.permitsTTS(selectedVoice) {
                Text("所选朗读模型不支持此声音。请改用 Coral 等兼容音色，或更换朗读模型。")
                    .font(.footnote).foregroundStyle(.red)
            }
            if !speechModels.supportsInstructions {
                Text("此模型使用固定语气，下方风格只影响实时通话。").font(.footnote).foregroundStyle(.secondary)
            }
            Text("标准朗读最多 260 字。OpenAI 计划于 2027 年 1 月 6 日停用这些 TTS 模型，可改用 Realtime 或系统中文。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Picker("表达风格", selection: $style) {
            ForEach(PromptRules.styles, id: \.self) { name in Text(name).tag(name) }
        }
        VStack(alignment: .leading) {
            HStack {
                Text("语速")
                Spacer()
                Text(String(format: "%.2f×", speed)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $speed, in: 0.75...1.5, step: 0.05)
                .accessibilityLabel("语速")
                .accessibilityValue(String(format: "%.2f 倍", speed))
        }
    }

    private var connectionSection: some View {
        Section("连接和隐私") {
            Button { checkWatch = true } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label("手表安装与连接", systemImage: "applewatch").font(.body)
                    Text(bridge.watchStatus).foregroundStyle(.secondary)
                }
            }
            Text("手表通过配对的 iPhone 访问模型。若连接失败，请把设备放在一起，打开两端的 App 后重试。")
            #if DOT_HEALTH
            Text("Apple Watch 的健康数据由系统同步至 iPhone。在「健康」中选择数据并授权，再决定是否交给模型或通过隔空投送发给 Mac。")
            #else
            Text("这个版本支持手动填写健康汇总。要读取 Apple Watch 同步到 iPhone 的健康数据，请按安装指南启用 HealthKit。")
            #endif
            Text("对话会向 OpenAI 发送本次问题及最多 \(memory) 轮上下文。听写优先在本机进行，必要时会使用 Apple 在线语音识别。只有点发送或确认画图后，输入的文字才会提交给 OpenAI。")
            Text("「实时通话」会在前台通话时持续将未静音的麦克风音频发送到 OpenAI，按 API 用量单独计费。启用项目摘录后，普通对话和实时通话也会发送摘录。")
            if liveConsent {
                Button("下次实时通话前重新确认") { liveConsent = false }
            }
            if savedKey {
                Button("删除已保存的 OpenAI 密钥", role: .destructive) { deleting = true }
            }
        }
        .font(.footnote)
    }

    // Exercise the same session.created / session.updated handshake as a call, without
    // creating a LiveRelay, microphone capture, project seed or response request.
    private func toggleProbe() {
        guard probe == nil else { stopProbe(); return }
        guard savedKey, !changed, !bridge.anyWatchCall, phase == .active else { return }
        let test = VoiceProbe(LiveSocket())
        probe = test
        probeResult = nil
        do {
            try test.run(key: bridge.liveKey(), voice: bridge.voice, style: bridge.style,
                         speed: bridge.speed, silenceMS: bridge.silenceMS, options: bridge.speechModels) { [weak test] note in
                guard let test, probe === test else { return }
                stopProbe(note)
            }
        } catch {
            stopProbe(friendlyError(error, fallback: "无法打开实时连接，请检查 OpenAI 密钥和网络。"))
        }
    }

    private func stopProbe(_ result: String? = nil) {
        probe?.stop()
        probe = nil
        probeResult = result
    }

    private func verifyModels() {
        guard !wrongKey, voiceLookup == nil, savedKey || !key.isEmpty else { return }
        let candidate = key
        voiceAccount = nil
        voiceLookup = Task { @MainActor in
            do {
                let available = try await bridge.checkVoiceModels(newKey: candidate)
                guard !Task.isCancelled, key == candidate else { return }
                voiceAccount = available
            } catch {
                guard !Task.isCancelled else { return }
                self.error = friendlyError(error, fallback: "无法查询模型目录，请检查网络和密钥的模型读取权限。")
            }
            voiceLookup = nil
        }
    }

    private func cancelLookup() {
        stopProbe()
        voiceLookup?.cancel()
        voiceLookup = nil
        voiceAccount = nil
        lookup?.cancel()
        lookup = nil
        account = nil
    }

    private func refresh() {
        guard !wrongKey, lookup == nil, savedKey || !key.isEmpty else { return }
        let candidate = key
        lookup = Task { @MainActor in
            do {
                let result = try await bridge.listModels(newKey: candidate)
                guard !Task.isCancelled, key == candidate else { return }
                account = result
                catalogue = true
            } catch {
                guard !Task.isCancelled else { return }
                self.error = friendlyError(error, fallback: "获取项目模型失败，请检查密钥权限。")
            }
            lookup = nil
        }
    }

    private func save() {
        let clearAfterSave = invalidate
        let firstSetup = !savedKey
        speaker.stop()
        cancelLookup()
        do {
            try bridge.save(model: modelID, voice: selectedVoice, newKey: key,
                            style: style, speed: speed, memory: memory, realtime: wantsRealtime,
                            speechModels: speechModels)
            if !key.isEmpty { liveConsent = false }
            newKey = ""
            if clearAfterSave { clear(firstSetup) }
        } catch {
            self.error = friendlyError(error, fallback: "无法保存设置，请检查密钥和模型名称。")
        }
    }

    private func forget() {
        speaker.stop()
        cancelLookup()
        do {
            try bridge.forgetKey()
            liveConsent = false
            newKey = ""
            clear(false)
            dismiss()
        } catch {
            self.error = friendlyError(error, fallback: "未能删除钥匙串中的密钥。")
        }
    }
}

@MainActor
private struct ModelBrowser: View {
    @Binding var selected: String
    let account: [String]?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var presetsOnly = false

    private var groups: [ModelCatalog.Group] {
        let models = presetsOnly ? ModelCatalog.presets : (account ?? ModelCatalog.presets)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelCatalog.groups(models.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if account != nil {
                        Picker("范围", selection: $presetsOnly) {
                            Text("当前项目").tag(false)
                            Text("全部预设").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    Text(account != nil && !presetsOnly ?
                         "来自当前 OpenAI 项目的候选模型。账户可见性不保证支持每种接口或工具。" :
                         "预设仅供选择。返回设置后可刷新项目模型，查看密钥实际可见的候选列表。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if groups.isEmpty {
                    Text("未找到匹配的对话模型。可以查看预设，或返回设置手动填写模型 ID。")
                }
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.models, id: \.self) { model in
                            Button {
                                selected = model
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(model).foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                        Text(ModelCatalog.supportsWeb(model) ? "可尝试联网查" : "仅对话")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if model == selected { Image(systemName: "checkmark.circle.fill") }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "按模型 ID 查找")
            .navigationTitle("OpenAI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
            }
        }
    }
}

@MainActor
private struct SpeakerButton: View {
    @ObservedObject var speaker: PhoneSpeaker
    let bridge: PhoneBridge
    let id: UUID
    let text: String
    let label: String

    var body: some View {
        let active = speaker.current == id
        let title = active ? (speaker.loading ? "取消生成" : "停止播放") : label
        Button {
            if active { speaker.stop() }
            else { speaker.play(id: id, text: String(text.prefix(260)), bridge: bridge) }
        } label: {
            Label(title, systemImage: active ? "stop.circle" : "speaker.wave.2")
        }
        .buttonStyle(.borderless)
    }
}

// Paid audio requires a tap or an explicit opt-in for this foreground session.
@MainActor
final class PhoneSpeaker: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private static weak var source: PhoneSpeaker?
    static var hasActiveOutput: Bool { source?.current != nil }
    @Published private(set) var current: UUID?
    @Published private(set) var loading = false
    @Published var showError = false
    private(set) var errorMessage = ""
    private let speech = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var request: Task<Void, Never>?
    private var active = false

    override init() {
        super.init()
        speech.delegate = self
    }

    func play(id: UUID, text: String, bridge: PhoneBridge, localTest: Bool = false) {
        guard !LiveAudio.occupied, !bridge.anyWatchCall, Self.source == nil || Self.source === self else { return }
        stop()
        Self.source = self
        current = id
        loading = true
        request = Task { @MainActor in
            do {
                let data: Data?
                if localTest { data = nil }
                else { data = try await bridge.audio(for: String(text.prefix(bridge.realtime ? RealtimeVoice.limit : 260))) }
                guard !Task.isCancelled else { return }
                guard !bridge.anyWatchCall, !LiveAudio.occupied else { stop(); return }
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
                try session.setActive(true)
                active = true
                guard session.outputVolume > 0 else { fail("当前音量为零。请调高媒体音量后再试。"); return }
                loading = false
                if let data {
                    let audio = try AVAudioPlayer(data: data)
                    audio.delegate = self
                    player = audio
                    if !audio.prepareToPlay() || !audio.play() { fail("音频无法播放，请检查输出设备。") }
                } else {
                    let line = AVSpeechUtterance(string: text)
                    line.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                    utterance = line
                    speech.speak(line)
                }
            } catch {
                guard !Task.isCancelled else { return }
                fail(friendlyError(error, fallback: "无法播放声音，请检查网络和音频设置。"))
            }
            request = nil
        }
    }

    func stop() {
        if Self.source === self { Self.source = nil }
        request?.cancel()
        request = nil
        current = nil
        loading = false
        utterance = nil
        if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
        player?.stop()
        player = nil
        if active {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }

    private func fail(_ message: String) {
        stop()
        errorMessage = message
        showError = true
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let token = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == token else { return }
            if flag { self.stop() } else { self.fail("音频播放中断，请重试。") }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let token = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.utterance, ObjectIdentifier(current) == token else { return }
            self.stop()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        speechSynthesizer(synthesizer, didFinish: utterance)
    }
}

// Keep Apple speech recognition separate from GPT submission. Cancelling
// this sheet leaves the original draft untouched.
@MainActor
struct DotDictation: View {
    @Binding var text: String
    var cloudRead = false
    var sayOnce: ((String) -> Void)? = nil
    @State private var submitted = false
    @StateObject private var input = VoiceInput()
    @State private var review = ""
    @State private var tried = false
    @State private var allowNetwork = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @FocusState private var editing: Bool

    private var words: String { review.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: String {
        switch input.stage {
        case .preparing: return "取消准备"
        case .capturing: return "停止听写"
        case .finishing: return "正在整理"
        case .idle: return words.isEmpty ? "开始说话" : "再说一段"
        }
    }
    private var status: String {
        switch input.stage {
        case .preparing: return "正在准备听写…"
        case .capturing: return "我在听…"
        case .finishing: return "整理最后一句…"
        case .idle: return "说完后，先检查文字"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Companion(mood: input.recording ? .listening : (words.isEmpty ? .wave : .agree), size: 104)
                    Text(status)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("允许联网识别", isOn: $allowNetwork).disabled(input.recording)
                        Text(allowNetwork ? "每段最多 50 秒。系统可将语音发送给 Apple 识别普通话。"
                             : "每段最多 50 秒。仅在本机识别普通话。若缺少离线资源，可开启联网识别再说一次。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(action: toggle) {
                        Label(title, systemImage: input.recording ? "stop.circle.fill" : "mic.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .disabled(input.stage == .finishing)
                    .tint(input.recording ? Color.red : Color.indigo)
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    if input.recording {
                        Text(input.transcript.isEmpty ? "等待语音…" : input.transcript)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding().modifier(DotGlass(radius: 20))
                    } else if tried {
                        if let issue = input.issue {
                            Text(issue).font(.footnote).foregroundStyle(.red)
                            if input.needsSettings {
                                Button("打开系统设置") {
                                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                        TextField("可以在这里修改或直接打字", text: $review, axis: .vertical)
                            .lineLimit(3...9).focused($editing)
                            .padding().modifier(DotGlass(radius: 20))
                        if let sayOnce, !PromptRules.isWeb(words), !words.isEmpty {
                            Button {
                                guard !submitted, phase == .active, !input.recording,
                                      (try? PromptRules.question(words)) != nil else { return }
                                submitted = true
                                sayOnce(words)
                                dismiss()
                            } label: {
                                Label("发送并朗读", systemImage: "waveform.circle.fill")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .disabled(submitted || (try? PromptRules.question(words)) == nil)
                            Text(cloudRead ? "把这段文字发给 GPT，并用已选的 OpenAI 音色朗读一次。模型和语音单独计费。" :
                                 "把这段文字发给 GPT，按 API 用量计费。手机将用系统声音朗读这一次的回复。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Text("点「放入输入框」会把文字追加到草稿。确认无误后再发送。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(22)
            }
            .background(DotSky())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("语音输入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { input.cancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("放入输入框") {
                        guard !input.recording, !words.isEmpty else { return }
                        text += (text.isEmpty ? "" : " ") + words
                        dismiss()
                    }
                    .disabled(input.recording || words.isEmpty)
                }
            }
            .onChange(of: input.recording) { _, active in
                guard !active else { return }
                let captured = input.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !captured.isEmpty {
                    review += (review.isEmpty ? "" : " ") + captured
                }
            }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .background { input.cancel() }
            }
            .onDisappear { input.cancel() }
        }
    }

    private func toggle() {
        editing = false
        if input.recording { input.finish() }
        else {
            tried = true
            input.start(allowNetwork: allowNetwork)
        }
    }
}

/// This button only writes to the local pasteboard on an explicit tap.
/// It does not open a URL, send a message or access ChatGPT conversations.
@MainActor
struct DotCopyTurn: View {
    let user: String
    let reply: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                let body = "我：\(user)\nTizzyQ：\(reply)"
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: body]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = true
            } label: {
                Label(copied ? "已复制到本机 · 2 分钟有效" : "复制本轮给原生 Dot",
                      systemImage: copied ? "checkmark.circle" : "doc.on.doc")
                    .font(.footnote).frame(minHeight: 36)
            }
            .buttonStyle(.borderless)
            if copied {
                Text("请打开 iPhone 的 ChatGPT 官方 App，在「Dot」或侧边栏「Dots」进入你的 Dot 对话，粘贴后自行发送。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(nanoseconds: 12_000_000_000) }
            catch { return }
            copied = false
        }
    }
}
