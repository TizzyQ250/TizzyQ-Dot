import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import WatchKit

// WatchKit supplies the actual dictation/keyboard picker. A completion may
// update a draft, never initiate a chat, speech or image-generation request.
@MainActor
private func collectWatchText(_ draft: Binding<String>, suggestions: [String]? = nil,
                              error: Binding<String?>) {
    error.wrappedValue = nil
    guard let host = WKApplication.shared().visibleInterfaceController else {
        error.wrappedValue = "未能打开系统输入，请轻点文字框。"
        return
    }
    host.presentTextInputController(withSuggestions: suggestions, allowedInputMode: .plain) { result in
        guard let value = result?.first as? String else { return }
        let addition = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty else { return }
        Task { @MainActor in
            let current = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.wrappedValue = current.isEmpty ? addition : current + " " + addition
        }
    }
}

@MainActor
struct WatchPromptField: View {
    let label: String
    @Binding var draft: String
    @Binding var error: String?

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, text: $draft)
                .frame(maxWidth: .infinity, minHeight: 40)
                .accessibilityHint("轻点后选择手写、听写或在 iPhone 输入")
            Button {
                collectWatchText($draft, error: $error)
            } label: {
                Image(systemName: "mic.fill")
            }
            .buttonStyle(PadButtonStyle())
            .frame(width: 40)
            .accessibilityLabel(draft.isEmpty ? "语音输入" : "追加听写")
        }
        if let error {
            Text(verbatim: error).font(.footnote).foregroundStyle(.orange)
        }
    }
}

private struct WatchInputHint: View {
    var body: some View {
        Text("轻点文字框编辑，点麦克风后选听写。没有全键盘时可试试手写，或在配对 iPhone 上点输入通知。输入方式随机型和语言而异。")
            .font(.footnote).foregroundStyle(Style.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private enum QueryKind: String {
    case ask = "问 TizzyQ"
    case translate = "中英互译"
    case steps = "拆成三步"
    case web = "联网查"

    var prefix: String {
        switch self {
        case .ask: return ""
        case .translate: return "请把以下中文译成英文，英文译成中文，只给译文："
        case .steps: return "请把这件事拆成三步，每步一句，第一步现在就能做："
        case .web: return "联网查："
        }
    }

    var suggestions: [String]? {
        switch self {
        case .ask: return ["给我一个今天能完成的小挑战", "帮我安排十分钟的休息"]
        case .translate: return ["请问去车站怎么走？", "Could we reschedule?"]
        case .steps: return ["整理今天的待办事项", "准备一次三分钟的分享"]
        case .web: return nil
        }
    }

    static func display(_ question: String) -> String {
        for kind in [QueryKind.translate, .steps] where question.hasPrefix(kind.prefix) {
            return kind.rawValue + " · " + String(question.dropFirst(kind.prefix.count))
        }
        return question
    }

}

@MainActor
struct AssistantView: View {
    @ObservedObject var model: AssistantModel
    let openRemote: () -> Void
    private enum Screen { case home, tools, input, chat, clear, breathe, gallery, web, sound, health, art, nativeDot, liveCheck, cloud, xem }
    @StateObject private var cloud = WatchCloudSession()
    @StateObject private var xem = WatchXEMSession()
    @ObservedObject private var dot: WatchDotSession
    @State private var webInvite: Task<Void, Never>?
    @State private var webAdvice = ""
    @State private var checkOrigin: Screen = .tools
    @State private var dotOrigin: Screen = .home
    @State private var confirmReplacement = false
    @State private var live = false
    @State private var screen: Screen = .home
    @State private var origin: Screen = .home
    @State private var kind: QueryKind = .ask
    @State private var draft = ""
    @State private var inputError: String?
    @State private var artDraft = ""
    @State private var greetingIndex = 0
    @State private var greetingVisible = false
    @State private var showHistory = false
    @State private var openResult: UUID?
    @State private var webOrigin: Screen = .home
    @State private var voiceOrigin: Screen = .tools
    @Environment(\.isLuminanceReduced) private var dimmed

    init(model: AssistantModel, dot: WatchDotSession, openRemote: @escaping () -> Void) {
        self.model = model
        self.openRemote = openRemote
        self.dot = dot
    }

    private let greetings: [(Companion.Mood, String)] = [
        (.wave, "嗨，我在这里！"), (.happy, "今天也很有精神！"),
        (.lookLeft, "左边有什么？"), (.lookRight, "右边也看看。"),
        (.discover, "找到了，一颗小星星。"), (.giggle, "被你逗笑啦！"),
        (.morning, "伸个懒腰吧。"), (.agree, "嗯嗯，我在听。"),
        (.gratitude, "谢谢你来找我。"), (.celebrate, "击个掌！"),
        (.explore, "去哪里探险？"), (.lullaby, "今天也辛苦啦。")
    ]

    private var layout: WatchLayout { WatchLayout.current }
    private var hasChat: Bool { !model.turns.isEmpty || model.state != .idle }
    private var canSend: Bool { model.isOnline && model.state != .sending && !model.drawing }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var question: String {
        kind == .web && PromptRules.isWeb(trimmed) ? trimmed : kind.prefix + trimmed
    }
    private var searchTurns: [ChatTurn] { model.turns.filter { PromptRules.isWeb($0.question) } }

    var body: some View {
        Group {
            if dimmed && (screen == .input || screen == .chat || screen == .web || screen == .art || screen == .nativeDot || screen == .cloud || screen == .xem) {
                Companion(mood: .sleep, size: 62)
            } else {
                switch screen {
                case .home: home
                case .tools: tools
                case .input: composer.privacySensitive()
                case .chat: chat.privacySensitive()
                case .clear: clearConfirmation
                case .breathe: BreathingView { screen = .tools }
                case .gallery: ExpressionGallery { screen = .tools }
                case .web: webWindow.privacySensitive()
                case .sound: WatchSoundPanel(model: model) { screen = voiceOrigin }
                case .health: healthGuide
                case .nativeDot:
                    DotTaskView(model: model, session: dot) { screen = dotOrigin }.privacySensitive()
                case .xem:
                    WatchXEMView(session: xem) { screen = .tools }.privacySensitive()
                case .cloud:
                    WatchCloudView(session: cloud) { screen = .tools }.privacySensitive()
                case .liveCheck:
                    LiveCheckPanel(model: model) { screen = checkOrigin }.privacySensitive()
                case .art:
                    WatchArtPanel(model: model, draft: $artDraft) { screen = .home }
                        .privacySensitive()
                }
            }
        }
        .sheet(isPresented: $live) { LiveView(model: model) }
        .onChange(of: model.state) { _, state in
            if state == .speaking && screen != .chat { model.stopSpeaking() }
        }
    }

    private var connection: some View {
        Button {
            checkOrigin = screen
            screen = .liveCheck
        } label: {
            HStack(spacing: 5) {
                Circle().fill(model.isOnline ? Style.mint : Color.orange)
                    .frame(width: 6, height: 6)
                Text(model.isOnline ? "iPhone 已连接" : "检查 iPhone")
                    .foregroundStyle(Style.secondary)
                    .font(.system(size: layout.short ? 12 : 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("轻点检查与 iPhone 的连接，不录音")
    }

    private func openDot() {
        model.stopSpeaking()
        dotOrigin = screen
        screen = .nativeDot
    }

    private var dotShortcut: some View {
        Button(action: openDot) {
            HStack(spacing: 4) {
                Image(systemName: dot.state.icon).foregroundStyle(Style.lavender)
                Text("原生 Dot")
            }
        }
        .buttonStyle(PadButtonStyle())
        .accessibilityLabel("原生 Dot")
        .accessibilityValue(dot.state.status)
        .accessibilityHint("编辑任务，核对后传给配对的 iPhone")
    }

    private func greet() {
        greetingIndex += 1
        greetingVisible = true
        WKInterfaceDevice.current().play(.click)
    }

    private var header: some View {
        let reply = greetings[max(0, greetingIndex - 1) % greetings.count]
        return VStack(spacing: 1) {
            HStack(spacing: 5) {
                Button(action: greet) {
                    ZStack {
                        Circle().fill(Style.lavender.opacity(0.10))
                            .overlay(Circle().stroke(Style.lavender.opacity(0.26), lineWidth: 0.8))
                        Companion(mood: greetingVisible ? reply.0 : .idle, size: layout.portrait)
                        Image(systemName: "sparkle").foregroundStyle(Style.mint)
                            .font(.caption2).offset(x: -0.4 * layout.portrait, y: -11)
                    }
                    .frame(width: layout.portrait, height: layout.portrait)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("和 TizzyQ 打招呼")
                .task(id: greetingIndex) {
                    guard greetingVisible else { return }
                    let seconds = max(2.4, reply.0.delay * Double(reply.0.frames.count))
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if !Task.isCancelled { greetingVisible = false }
                }
                VStack(spacing: 3) {
                    if layout.short && greetingVisible {
                        Text(reply.1)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Style.lavender)
                            .lineLimit(1).minimumScaleFactor(0.72)
                    } else {
                        connection
                    }
                    dotShortcut
                }
            }
            if !layout.short {
                Text(greetingVisible ? reply.1 : "TizzyQ Dot · 点我")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Style.lavender)
                    .onTapGesture(perform: greet)
            }
        }
    }

    private var home: some View {
        Page {
            header
            HStack(spacing: 4) {
                Button {
                    model.stopSpeaking()
                    live = true
                } label: {
                    HStack(spacing: 3) {
                        if !layout.compact { Image(systemName: "waveform") }
                        Text("通话")
                    }
                }
                .accessibilityLabel("实时语音通话")
                .accessibilityHint("通过 iPhone 连接 OpenAI，按用量计费")
                .buttonStyle(PadButtonStyle(primary: true))
                .disabled(model.state == .sending || model.drawing)
                Button { begin(.ask, voice: true) } label: {
                    Image(systemName: "mic.fill")
                }
                .accessibilityLabel("听写提问")
                .accessibilityHint("在系统输入中选择听写，核对文字后发送")
                .buttonStyle(PadButtonStyle())
                .frame(width: 40)
                .disabled(model.state == .sending || model.drawing)
                Button {
                    if hasChat { screen = .chat } else { begin(.ask) }
                } label: {
                    if layout.compact {
                        Text(hasChat ? "继续" : "打字")
                    } else {
                        Text(hasChat ? "继续聊" : "打字问")
                    }
                }
                .buttonStyle(PadButtonStyle())
                .accessibilityLabel(hasChat ? "继续对话" : "打字问 TizzyQ")
            }
            // Four controls side-by-side would shrink to 30–36 pt on a
            // Series 6. Keep two columns and let Page scroll with the Crown.
            if layout.compact {
                HStack(spacing: 5) {
                    webShortcut
                    artShortcut
                }
                HStack(spacing: 5) {
                    toolsShortcut
                    remoteShortcut
                }
            } else {
                HStack(spacing: 4) {
                    webShortcut
                    artShortcut
                    toolsShortcut
                    remoteShortcut
                }
            }
        }
    }

    private var webShortcut: some View {
        Button(action: openWeb) {
            HStack(spacing: 3) {
                Image(systemName: "globe")
                if layout.compact { Text("联网") }
            }
        }
        .buttonStyle(PadButtonStyle())
        .accessibilityLabel("联网查")
    }

    private var artShortcut: some View {
        Button {
            model.stopSpeaking()
            screen = .art
        } label: {
            HStack(spacing: 3) {
                if layout.compact { Image(systemName: model.drawing ? "hourglass" : "paintpalette") }
                Text(model.drawing && !layout.compact ? "画图中" : "画图")
            }
        }
        .buttonStyle(PadButtonStyle())
        .accessibilityLabel(model.drawing ? "查看画图进度" : "画图")
    }

    private var toolsShortcut: some View {
        Button { screen = .tools } label: {
            HStack(spacing: 3) {
                if layout.compact { Image(systemName: "square.grid.2x2") }
                Text("工具")
            }
        }
        .buttonStyle(PadButtonStyle())
        .accessibilityLabel("工具")
    }

    private var remoteShortcut: some View {
        Button {
            if model.state == .speaking { model.stopSpeaking() }
            openRemote()
        } label: {
            HStack(spacing: 3) {
                if layout.compact { Image(systemName: "laptopcomputer") }
                Text("遥控")
            }
        }
        .buttonStyle(PadButtonStyle())
        .accessibilityLabel("Mac 遥控")
    }

    private var tools: some View {
        ScrollView {
            VStack(spacing: 6) {
                Button("返回首页") { screen = .home }
                    .buttonStyle(PadButtonStyle())
                dotShortcut
                Button {
                    guard webInvite == nil else { return }
                    webAdvice = ""
                    webInvite = Task { @MainActor in
                        let message: String
                        do { message = try await model.inviteChatGPTPage() }
                        catch { message = AssistantIssue.userMessage(error) }
                        guard !Task.isCancelled else { return }
                        webAdvice = message
                        webInvite = nil
                    }
                } label: {
                    Label(webInvite == nil ? "手机接续 GPT" : "通知手机…", systemImage: "safari")
                }
                .buttonStyle(PadButtonStyle())
                .disabled(webInvite != nil)
                .accessibilityHint("仅提示手机打开 ChatGPT 网页，不传聊天内容")
                .onDisappear { webInvite?.cancel(); webInvite = nil }
                if !webAdvice.isEmpty {
                    Text(webAdvice).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    model.stopSpeaking()
                    screen = .cloud
                } label: {
                    Label("Codex 云端", systemImage: "cloud")
                }
                .buttonStyle(PadButtonStyle())
                .accessibilityHint("查看配对手机的项目，核对后再提交任务")
                Button {
                    model.stopSpeaking()
                    screen = .xem
                } label: {
                    Label("xem API", systemImage: "bubble.left.and.text.bubble.right")
                }
                .buttonStyle(PadButtonStyle())
                .accessibilityHint("通过 iPhone 向第三方发送独立的文字提问")
                Button { checkOrigin = .tools; screen = .liveCheck } label: {
                    Label("通话自检", systemImage: "checkmark.shield")
                }
                .buttonStyle(PadButtonStyle())
                .accessibilityHint("检查 iPhone 连接和配置，不录音，不计费")
                Button(action: openWeb) { Label("联网查", systemImage: "globe") }
                    .buttonStyle(PadButtonStyle(primary: true))
                ForEach([QueryKind.translate, .steps], id: \.self) { item in
                    Button(item.rawValue) { begin(item) }
                        .buttonStyle(PadButtonStyle())
                        .disabled(model.state == .sending)
                }
                soundButton
                Button("动作图鉴") { screen = .gallery }.buttonStyle(PadButtonStyle())
                Button("呼吸练习 · 30 秒") { screen = .breathe }.buttonStyle(PadButtonStyle())
                Button("健康同步") { screen = .health }.buttonStyle(PadButtonStyle())
                connection
                reconnect
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 8)
        }
    }

    private var soundButton: some View {
        Button {
            model.stopSpeaking()
            voiceOrigin = screen
            screen = .sound
        } label: {
            Label("语音设置", systemImage: model.autoSpeak ? "speaker.wave.2.fill" : "speaker.fill")
        }
        .buttonStyle(PadButtonStyle())
        .disabled(model.state == .sending)
    }

    private var healthGuide: some View {
        Page {
            Label("健康同步", systemImage: "heart.fill").font(.headline).foregroundStyle(Style.stop)
            Text("手表记录会同步到配对 iPhone 的「健康」。在手机的 TizzyQ Dot 打开「健康」，授权后选择要查看或分析的指标。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Button("返回工具") { screen = .tools }.buttonStyle(PadButtonStyle())
        }
    }

    private func openWeb() {
        model.stopSpeaking()
        webOrigin = screen
        openResult = nil
        screen = .web
    }

    private var webWindow: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                HStack(spacing: 5) {
                    Button { screen = webOrigin } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(PadButtonStyle())
                        .frame(width: 40)
                        .accessibilityLabel("返回")
                    Label("联网查", systemImage: "globe")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                HStack(spacing: 4) {
                    Companion(mood: .discover, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        connection
                        Text("通过手机搜索网页").font(.caption2).foregroundStyle(Style.lavender)
                    }
                }
                if model.state == .sending {
                    Button("查看进行中的提问") { screen = .chat }.buttonStyle(PadButtonStyle())
                } else {
                    HStack(spacing: 5) {
                        Button("打字搜索") { begin(.web) }
                            .buttonStyle(PadButtonStyle(primary: true))
                        Button { begin(.web, voice: true) } label: { Image(systemName: "mic.fill") }
                            .buttonStyle(PadButtonStyle())
                            .frame(width: 40).accessibilityLabel("语音搜索")
                    }
                }
                if !model.isOnline { reconnect }
                if !searchTurns.isEmpty {
                    Text("本次检索 · \(searchTurns.count)").font(.footnote).foregroundStyle(Style.mint)
                    ForEach(Array(searchTurns.reversed())) { turn in
                        Button {
                            openResult = openResult == turn.id ? nil : turn.id
                        } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: String(turn.question.dropFirst(QueryKind.web.prefix.count)))
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: openResult == turn.id ? "chevron.up" : "chevron.down")
                            }
                            .font(.footnote)
                            .padding(9)
                            .background(Style.graphite, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        if openResult == turn.id { replyText(turn) }
                    }
                }
                Text("在 iPhone 选择支持搜索的 OpenAI 模型。搜索只沿用先前的联网提问。")
                    .font(.footnote).foregroundStyle(Style.secondary)
                ForEach(["今天有哪些值得看的天象？", "这周有哪些科技新闻？"], id: \.self) { idea in
                    Button(idea) {
                        kind = .web
                        origin = .web
                        draft = idea
                        inputError = nil
                        screen = .input
                    }
                    .buttonStyle(PadButtonStyle())
                    .disabled(model.state == .sending)
                }
                costNotice
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
    }

    private var reconnect: some View {
        VStack(spacing: 5) {
            Text(verbatim: model.connectionHint)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Style.secondary)
            Button("重连 iPhone") { model.reconnect() }
                .buttonStyle(PadButtonStyle())
        }
        .multilineTextAlignment(.center)
    }

    private func begin(_ choice: QueryKind, voice: Bool = false) {
        if model.state == .speaking { model.stopSpeaking() }
        origin = screen == .clear ? .home : screen
        kind = choice
        draft = ""
        inputError = nil
        screen = .input
        if voice { collectWatchText($draft, suggestions: choice.suggestions, error: $inputError) }
    }

    private var costNotice: some View {
        Text("联网查会把问题发给 OpenAI，模型与搜索工具可能分别计费。")
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.orange)
    }

    private var composer: some View {
        ScrollView {
            VStack(spacing: 6) {
                HStack(spacing: 3) {
                    Companion(mood: .listening, size: 32)
                    Text(kind.rawValue).font(.headline)
                }
                WatchPromptField(label: "点此打字", draft: $draft, error: $inputError)
                if !trimmed.isEmpty {
                    Text(verbatim: trimmed)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if PromptRules.isWeb(question) { costNotice }
                if question.count > 600 {
                    Text("请再精简 \(question.count - 600) 个字。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if model.drawing {
                    Text("请等待画图完成，或到首页「画图」取消。").font(.footnote).foregroundStyle(.orange)
                } else if !model.isOnline {
                    connection
                    reconnect
                }
                HStack(spacing: 5) {
                    Button("返回") { screen = origin }
                        .buttonStyle(PadButtonStyle())
                    Button("发送") {
                        guard canSend && !trimmed.isEmpty && question.count <= 600 else { return }
                        showHistory = false
                        screen = .chat
                        model.send(question)
                    }
                    .buttonStyle(PadButtonStyle(primary: true))
                    .disabled(!canSend || trimmed.isEmpty || question.count > 600)
                    .opacity(!canSend || trimmed.isEmpty || question.count > 600 ? 0.4 : 1)
                }
                WatchInputHint()
                Toggle("自动朗读", isOn: $model.autoSpeak)
                    .font(.footnote)
                Text("OpenAI 音色会把回答发送给 OpenAI 合成语音，另行计费。")
                    .font(.footnote).foregroundStyle(Style.secondary)
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 6)
        }
    }

    private var chat: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Button {
                    if model.state == .speaking { model.stopSpeaking() }
                    screen = .home
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(PadButtonStyle())
                .frame(width: 40)
                .accessibilityLabel("返回首页")
                connection.frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    switch model.state {
                    case .sending: waiting
                    case .failed(let reason): failure(reason)
                    case .speaking, .idle: answer
                    }
                    if model.state != .sending {
                        if !model.isOnline && (model.state == .idle || model.state == .speaking) {
                            reconnect
                        }
                        history
                        soundButton
                        Button("新对话") {
                            if model.state == .speaking { model.stopSpeaking() }
                            screen = .clear
                        }
                        .buttonStyle(PadButtonStyle())
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 8)
            }
            .id(model.turns.last?.id)
        }
    }

    private var waiting: some View {
        let web = PromptRules.isWeb(model.pendingQuestion)
        return VStack(spacing: 6) {
            Companion(mood: web ? .explore : .focus, size: 48)
            if model.notice == "连接短暂中断，正在恢复…" {
                Text("正在恢复连接…").font(.headline)
            } else {
                Text(web ? "正在请求网页搜索…" : "正在思考…").font(.headline)
            }
            Button("取消") { model.cancel() }
                .buttonStyle(PadButtonStyle())
            questionText(model.pendingQuestion)
        }
    }

    private func failure(_ reason: String) -> some View {
        VStack(spacing: 6) {
            Companion(mood: .sad, size: 40)
            Text(verbatim: reason).font(.footnote).fixedSize(horizontal: false, vertical: true)
            if !model.isOnline { reconnect }
            if PromptRules.isWeb(model.pendingQuestion) { costNotice }
            HStack(spacing: 5) {
                Button("改写") {
                    let old = model.pendingQuestion
                    origin = .chat
                    kind = PromptRules.isWeb(old) ? .web : .ask
                    draft = String(old.dropFirst(kind.prefix.count))
                    inputError = nil
                    screen = .input
                }
                .buttonStyle(PadButtonStyle())
                Button("重试") { model.retry() }
                    .buttonStyle(PadButtonStyle(primary: true))
                    .disabled(!canSend)
                    .opacity(canSend ? 1 : 0.4)
            }
            questionText(model.pendingQuestion)
        }
    }

    // Let the character acknowledge the kind of question without asking the
    // model to produce emotion tags or forwarding text to another service.
    private func expression(for turn: ChatTurn) -> Companion.Mood {
        if model.state == .speaking { return .speaking }
        if PromptRules.isWeb(turn.question) { return .discover }
        let question = turn.question
        if question.hasPrefix(QueryKind.translate.prefix) { return .agree }
        if question.hasPrefix(QueryKind.steps.prefix) { return .focus }
        return Companion.replyMood(user: question, reply: turn.answer)
    }

    @ViewBuilder private var answer: some View {
        if let turn = model.turns.last {
            let web = PromptRules.isWeb(turn.question)
            HStack(spacing: 4) {
                Companion(mood: expression(for: turn), size: 38)
                Button(model.state == .speaking ? "停止" : "朗读") {
                    if model.state == .speaking { model.stopSpeaking() } else { model.replay() }
                }
                .buttonStyle(PadButtonStyle())
                .disabled(model.drawing)
                .opacity(model.drawing ? 0.45 : 1)
                Button { begin(web ? .web : .ask) } label: {
                    if layout.compact {
                        Text(web ? "再查" : "追问")
                    } else {
                        Text(web ? "打字再查" : "打字追问")
                    }
                }
                .accessibilityLabel(web ? "打字再查" : "打字追问")
                .buttonStyle(PadButtonStyle(primary: true))
            }
            Button { begin(web ? .web : .ask, voice: true) } label: {
                Label(web ? "语音再查" : "语音追问", systemImage: "mic.fill")
            }
            .buttonStyle(PadButtonStyle())
            .disabled(model.drawing)
            if model.state == .speaking {
                Label("合成语音", systemImage: "waveform").font(.footnote).foregroundStyle(Style.secondary)
            }
            if let notice = model.notice {
                Text(verbatim: notice).font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if web {
                Label("已检索 · \(turn.sources.count) 个来源", systemImage: "globe")
                    .font(.footnote).foregroundStyle(Style.mint)
            }
            replyText(turn)
            questionText(turn.question)
            if !web, DotDraft.task(from: turn.question) != nil {
                Button {
                    guard model.turns.last?.id == turn.id, !dot.state.sending else { return }
                    if dot.state.seed(turn.question) { openDot() }
                    else { confirmReplacement = true }
                } label: {
                    Label("用提问写 Dot 任务", systemImage: "envelope")
                }
                .buttonStyle(PadButtonStyle())
                .disabled(dot.state.sending)
                .accessibilityHint("只复制我的问题，保留在手表编辑，暂不传送")
                .confirmationDialog("替换手表上的 Dot 草稿？", isPresented: $confirmReplacement, titleVisibility: .visible) {
                    Button("用这条提问替换", role: .destructive) {
                        guard model.turns.last?.id == turn.id, dot.state.seed(turn.question, replace: true) else { return }
                        openDot()
                    }
                    Button("保留原草稿", role: .cancel) {}
                } message: {
                    Text("只取这一轮的提问，不带回答。")
                }
            }
            Button {
                begin(web ? .ask : .web)
            } label: {
                Label(web ? "回到普通对话" : "改用联网查", systemImage: web ? "bubble.left" : "globe")
            }
            .buttonStyle(PadButtonStyle())
        } else {
            Button("问 TizzyQ") { begin(.ask) }
                .buttonStyle(PadButtonStyle(primary: true))
        }
    }

    private func questionText(_ question: String) -> some View {
        Text(verbatim: QueryKind.display(question))
            .font(.footnote)
            .foregroundStyle(Style.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Style.graphite, in: RoundedRectangle(cornerRadius: 10))
    }

    private func replyText(_ turn: ChatTurn) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            // displayAnswer makes only verified annotation URLs clickable.
            Text(turn.displayAnswer)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(turn.sources.indices, id: \.self) { index in
                let source = turn.sources[index]
                if let url = URL(string: source.url), url.scheme?.lowercased() == "https",
                   let host = url.host, !host.isEmpty, url.user == nil, url.password == nil {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "\(index + 1) · \(source.title)")
                                .lineLimit(2)
                                .font(.footnote.bold())
                            Text(verbatim: host).font(.footnote).foregroundStyle(Style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Style.graphite, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Style.mint)
                }
            }
        }
    }

    @ViewBuilder private var history: some View {
        let previous = model.state == .idle || model.state == .speaking
            ? Array(model.turns.dropLast()) : model.turns
        if !previous.isEmpty {
            Button(showHistory ? "收起历史" : "较早的对话 · \(previous.count)") { showHistory.toggle() }
                .buttonStyle(PadButtonStyle())
            if showHistory {
                ForEach(Array(previous.reversed())) { turn in
                    questionText(turn.question)
                    replyText(turn)
                }
            }
        }
    }

    private var clearConfirmation: some View {
        Page {
            Companion(mood: .listening, size: 42)
            Text("清空对话和检索记录？").font(.headline)
            Button("清空并提问") {
                model.newConversation()
                showHistory = false
                begin(.ask)
            }
            .buttonStyle(PadButtonStyle(primary: true))
            Button("取消") { screen = .chat }
                .buttonStyle(PadButtonStyle())
        }
    }
}

@MainActor
private struct WatchArtPanel: View {
    @ObservedObject var model: AssistantModel
    @Binding var draft: String
    let close: () -> Void
    @State private var reviewed: String?
    @State private var inputError: String?
    @Environment(\.scenePhase) private var phase

    private var prompt: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { prompt.count > 600 || prompt.utf8.count > 4500 }
    private var permitted: Bool {
        model.isOnline && !model.drawing && model.state != .sending && model.state != .speaking
            && model.art == nil && !prompt.isEmpty && !tooLong && phase == .active
    }
    private var stage: String {
        if model.drawing { return "drawing" }
        if model.art != nil { return "preview" }
        if reviewed != nil { return "review" }
        return "compose"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Button(action: close) { Image(systemName: "chevron.left") }
                        .buttonStyle(PadButtonStyle())
                        .frame(width: 40)
                        .accessibilityLabel("返回首页")
                    Label("画图", systemImage: "paintpalette.fill")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                if model.drawing {
                    progress
                } else if let data = model.art {
                    preview(data)
                } else if let reviewed {
                    confirmation(reviewed)
                } else {
                    editor
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
        .id(stage)
        .onChange(of: phase) { _, next in
            if next == .background { reviewed = nil }
        }
        .onChange(of: model.isOnline) { _, online in
            if !online { reviewed = nil }
        }
        .onChange(of: model.drawing) { _, drawing in
            if !drawing && model.art != nil { WKInterfaceDevice.current().play(.success) }
        }
    }

    @ViewBuilder private var editor: some View {
        if !model.artNote.isEmpty {
            Text(verbatim: model.artNote).foregroundStyle(.orange).font(.footnote)
            Text("重试前先看 iPhone「画图」，避免为同一幅图再次付费。")
                .font(.footnote).foregroundStyle(Style.secondary)
        }
        WatchPromptField(label: "描述画面", draft: $draft, error: $inputError)
        if prompt.isEmpty {
            Button("试试星空下的小龙") { draft = "银白长发的小龙坐在星空下，浅紫色翅膀，柔和的水彩插画。" }
                .buttonStyle(PadButtonStyle())
        } else {
            Text(verbatim: prompt).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(tooLong ? "文字较长，请精简。" : "\(prompt.count) / 600")
                .font(.footnote).foregroundStyle(tooLong ? Color.orange : Style.secondary)
        }
        if !model.isOnline {
            Text("打开配对 iPhone 上的 TizzyQ Dot 后重连。").font(.footnote)
            Button("重连 iPhone") { model.reconnect() }.buttonStyle(PadButtonStyle())
        } else if model.state == .sending || model.state == .speaking {
            Text("请先结束当前对话请求或朗读。").font(.footnote)
        }
        Button("下一步") {
            guard permitted else { return }
            reviewed = prompt
        }
        .buttonStyle(PadButtonStyle(primary: true))
        .disabled(!permitted)
        .opacity(permitted ? 1 : 0.45)
        Text("画图单独收费。下一步可查看参数并确认生成。")
            .font(.footnote).foregroundStyle(Style.lavender)
        WatchInputHint()
    }

    private func confirmation(_ text: String) -> some View {
        VStack(spacing: 8) {
            Text("生成一张图片？").font(.headline)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8).background(Style.graphite, in: RoundedRectangle(cornerRadius: 14))
            Text("gpt-image-2.6-flare").font(.footnote.bold()).foregroundStyle(Style.mint)
            Text("1024 × 1024 · 低质量 · 1 张").font(.footnote)
            Text("iPhone 会把这段描述发给 OpenAI，按 API 用量额外计费。请将手机端保持在前台。")
                .font(.footnote).foregroundStyle(.orange)
            Button("返回修改") { reviewed = nil }
                .buttonStyle(PadButtonStyle())
            Button("确认付费生成") {
                // Consume this exact draft before starting the paid operation.
                // No appearance callback, reactivation or reconnection can submit it.
                guard reviewed == text, prompt == text, permitted else { return }
                reviewed = nil
                model.draw(text)
            }
            .buttonStyle(PadButtonStyle(primary: true))
            .disabled(!permitted || prompt != text)
        }
    }

    private var progress: some View {
        VStack(spacing: 8) {
            HStack {
                Companion(mood: .focus, size: 42)
                ProgressView().accessibilityLabel("正在画图")
            }
            Text(verbatim: model.artNote.isEmpty ? "正在画图…" : model.artNote).font(.footnote)
            Button("取消画图") { model.cancelDrawing() }
                .buttonStyle(PadButtonStyle())
            Text("可能需要 3 分钟。请让手机和手表应用保持在前台。取消后，已提交的请求仍可能计费。")
                .font(.footnote).foregroundStyle(Style.secondary)
        }
    }

    @ViewBuilder private func preview(_ data: Data) -> some View {
        if let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 185)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("AI 生成图片预览")
        } else {
            Text("手表无法显示预览，请在 iPhone 上查看。").font(.footnote)
        }
        if !model.artNote.isEmpty { Text(verbatim: model.artNote).font(.footnote) }
        Text("iPhone「画图」只在内存中保留最近一幅原图，请及时保存。")
            .font(.footnote).foregroundStyle(Style.secondary)
        Button("移除手表预览") {
            draft = ""
            inputError = nil
            reviewed = nil
            model.clearArt()
        }
        .buttonStyle(PadButtonStyle())
    }
}

@MainActor
private struct WatchSoundPanel: View {
    @ObservedObject var model: AssistantModel
    let close: () -> Void
    @StateObject private var sample = Speaker()
    @AppStorage("dot.live.openai.consent.v1") private var liveConsent = false
    @AppStorage("localPronunciation") private var pronunciation = WatchPronunciation.automatic
    @AppStorage("localTempo") private var tempo = 0
    @AppStorage("localPitch") private var pitch = 0
    @Environment(\.scenePhase) private var phase

    private var line: String {
        switch pronunciation {
        case .automatic, .mandarin: return "嗨，我在这里。我们一起去看星星吧。"
        case .cantonese: return "你好呀，我哋一齐去睇星星啦。"
        case .english: return "Hello. Let's go stargazing tonight."
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Button("返回", action: close).buttonStyle(PadButtonStyle())
                Toggle("自动朗读", isOn: $model.autoSpeak)
                    .font(.footnote)
                Text("如已选择 OpenAI 音色，自动朗读会将回答发到 OpenAI 合成语音，按量计费。")
                    .font(.footnote)
                    .foregroundStyle(Style.secondary)
                if liveConsent {
                    Button("下次通话前重新确认") { liveConsent = false }
                        .buttonStyle(PadButtonStyle())
                }
                Divider()
                HStack {
                    Companion(mood: sample.speaking ? .speaking : .listening, size: 36)
                    Text("系统声音").font(.headline)
                }
                Button("发音 · \(pronunciation.rawValue)") {
                    sample.stop()
                    let modes = WatchPronunciation.allCases
                    let index = modes.firstIndex(of: pronunciation) ?? 0
                    pronunciation = modes[(index + 1) % modes.count]
                }
                .buttonStyle(PadButtonStyle())
                adjustment("语速", selection: $tempo, names: ["轻缓", "自然", "明快"])
                adjustment("音调", selection: $pitch, names: ["低", "中", "高"])
                Button(sample.speaking ? "停止试听" : "试听系统声音") {
                    if sample.speaking { sample.stop() } else { sample.speak(line) }
                }
                .buttonStyle(PadButtonStyle(primary: true))
                if let error = sample.errorText {
                    Text(verbatim: error).foregroundStyle(.orange).font(.footnote)
                }
                Text("在此调整本地朗读和离线备用声音。OpenAI 音色请在 iPhone 设置。Realtime 最多朗读 110 字，其余模式最多 260 字。")
                    .foregroundStyle(Style.secondary).font(.footnote)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
        .onDisappear { sample.stop() }
        .onChange(of: phase) { _, next in if next != .active { sample.stop() } }
    }

    private func adjustment(_ label: String, selection: Binding<Int>, names: [String]) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(Style.secondary)
            HStack(spacing: 4) {
                ForEach(names.indices, id: \.self) { i in
                    Button(names[i]) {
                        sample.stop()
                        selection.wrappedValue = i - 1
                    }
                    .buttonStyle(PadButtonStyle(primary: i - 1 == selection.wrappedValue))
                    .accessibilityAddTraits(i - 1 == selection.wrappedValue ? .isSelected : [])
                }
            }
        }
    }
}

// This exercise has no network, HealthKit, background session or sensor dependency.
private struct BreathingView: View {
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var elapsed = 0
    @State private var running = true

    private var complete: Bool { elapsed == 30 }
    private var second: Int { elapsed % 10 }
    private var inhale: Bool { second < 4 }
    private var left: Int { (inhale ? 4 : 10) - second }
    private var expansion: CGFloat {
        inhale ? CGFloat(second) / 4 : CGFloat(10 - second) / 6
    }

    var body: some View {
        Page {
            Text(complete ? "练习完成" : "第 \(elapsed / 10 + 1) 轮 · 共 3 轮")
                .font(.footnote)
                .foregroundStyle(Style.secondary)
            ZStack {
                Circle().stroke(Style.lavender.opacity(0.22), lineWidth: 2)
                Circle().stroke(inhale ? Style.mint : Style.lavender, lineWidth: 2)
                    .scaleEffect(reduceMotion || complete ? 1 : 0.74 + expansion * 0.26)
                    .animation(reduceMotion || !running ? nil : .linear(duration: 1), value: second)
                Companion(mood: complete ? .wave : (inhale ? .idle : .sleep), size: 48)
            }
            .frame(width: 74, height: 74)
            Text(complete ? "30 秒" : (running ? "\(inhale ? "吸气" : "呼气") · \(left)" : "已暂停"))
                .monospacedDigit()
                .font(.headline)
            HStack(spacing: 5) {
                Button("返回", action: close).buttonStyle(PadButtonStyle())
                Button(complete ? "再来" : (running ? "暂停" : "继续")) {
                    if complete { elapsed = 0 }
                    running.toggle()
                }
                .buttonStyle(PadButtonStyle(primary: true))
            }
        }
        .task(id: running) {
            guard running else { return }
            while !Task.isCancelled && elapsed < 30 {
                if second == 0 || second == 4 {
                    WKInterfaceDevice.current().play(inhale ? .directionUp : .directionDown)
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                guard !Task.isCancelled, running else { return }
                elapsed += 1
            }
            if complete {
                WKInterfaceDevice.current().play(.success)
                running = false
            }
        }
        .onChange(of: phase) { _, newValue in
            if newValue != .active { running = false }
        }
        .onChange(of: dimmed) { _, newValue in
            if newValue { running = false }
        }
    }
}

private struct ExpressionGallery: View {
    let done: () -> Void
    @State private var selected = 0
    private let entries: [(Companion.Mood, String)] = [
        (.wave, "来打个招呼"), (.idle, "在这里等你"), (.lookLeft, "左边有动静"),
        (.lookRight, "去右边看看"), (.happy, "好耶！"), (.focus, "认真想一想"),
        (.listening, "我在听"), (.speaking, "轮到我啦"), (.runLeft, "追上风"),
        (.search, "出发！"), (.sad, "抱一抱"), (.sleep, "打个小盹"),
        (.discover, "抬头看星星"), (.celebrate, "击掌庆祝"), (.giggle, "偷笑一下"),
        (.agree, "点点头"), (.explore, "四处探险"), (.gratitude, "谢谢你"),
        (.morning, "睡醒啦"), (.lullaby, "晚安小曲")
    ]
    var body: some View {
        Page {
            Button {
                step(1)
            } label: {
                VStack(spacing: 3) {
                    Companion(mood: entries[selected].0, size: WatchLayout.current.gallery)
                    Text(entries[selected].1).font(.headline)
                    Text("\(selected + 1) / \(entries.count)").font(.footnote).foregroundStyle(Style.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entries[selected].1)
            .accessibilityHint("轻点查看下一个动作")
            .accessibilityAdjustableAction { direction in
                step(direction == .increment ? 1 : -1)
            }
            HStack(spacing: 4) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("上一个动作").frame(width: 40)
                Button("返回", action: done)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("下一个动作").frame(width: 40)
            }
            .buttonStyle(PadButtonStyle())
        }
    }
    private func step(_ offset: Int) {
        selected = (selected + offset + entries.count) % entries.count
        WKInterfaceDevice.current().play(.click)
    }
}

// Only the user's question can seed a draft. Generated answers, search terms
// and prior turns are not included.
private struct DotDraft {
    struct Transfer {
        let id = UUID()
        let text: String
    }

    private(set) var text = ""
    private(set) var revision = UUID()
    private(set) var inFlight: UUID?
    private(set) var receipt: String?
    private(set) var issue: String?

    var taskText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var sending: Bool { inFlight != nil }
    var withinLimit: Bool { taskText.count <= 600 && taskText.utf8.count <= 4_500 }
    var canSend: Bool { !sending && receipt == nil && !taskText.isEmpty && withinLimit }
    var icon: String {
        if sending { return "clock.fill" }
        if receipt != nil { return "checkmark.circle.fill" }
        return taskText.isEmpty ? "envelope.fill" : "square.and.pencil"
    }
    var status: String {
        if sending { return "传送中" }
        if receipt != nil { return "iPhone 已收到草稿" }
        return taskText.isEmpty ? "写任务" : "有待核对的草稿"
    }

    static func task(from question: String) -> String? {
        var value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        for kind in [QueryKind.translate, .steps] where value.hasPrefix(kind.prefix) {
            value = String(value.dropFirst(kind.prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        guard !value.isEmpty, !PromptRules.isWeb(value) else { return nil }
        return value
    }

    mutating func seed(_ question: String, replace: Bool = false) -> Bool {
        guard !sending, let prompt = Self.task(from: question),
              replace || taskText.isEmpty || taskText == prompt else { return false }
        self = DotDraft()
        text = prompt
        return true
    }

    mutating func edit(_ value: String, revision: UUID) {
        guard !sending, receipt == nil, revision == self.revision else { return }
        if value != text { issue = nil }
        text = value
    }

    mutating func clear() {
        guard !sending else { return }
        self = DotDraft()
    }

    // Claim synchronously before creating a Task. Old input-controller bindings
    // and late replies are invalidated, even after leaving and reopening the UI.
    mutating func begin() -> Transfer? {
        guard canSend else { return nil }
        let request = Transfer(text: taskText)
        revision = UUID()
        inFlight = request.id
        issue = nil
        return request
    }

    mutating func received(_ message: String, id: UUID) {
        guard inFlight == id else { return }
        self = DotDraft()
        receipt = message
    }

    mutating func failed(_ message: String, id: UUID) {
        guard inFlight == id else { return }
        inFlight = nil
        revision = UUID()
        issue = message
    }
}

// Owned by WatchHome so switching to the remote does not discard an edit.
// The task disappears when this app session ends.
@MainActor
final class WatchDotSession: ObservableObject {
    @Published fileprivate var state = DotDraft()

    func send(using model: AssistantModel) {
        guard model.isOnline, let request = state.begin() else { return }
        // The transfer belongs to this session, not the transient view. A
        // wrist-down or Back must neither resubmit nor lose its acknowledgement.
        Task { @MainActor in
            do {
                let note = try await model.handoffToDot(request.text)
                state.received(note, id: request.id)
            } catch {
                state.failed(AssistantIssue.userMessage(error), id: request.id)
            }
        }
    }
}

@MainActor
private struct DotTaskView: View {
    @ObservedObject var model: AssistantModel
    @ObservedObject var session: WatchDotSession
    let close: () -> Void
    @State private var inputError: String?
    @State private var clearDraft = false
    @State private var retry = false

    private var draft: DotDraft { session.state }
    private var editorBinding: Binding<String> {
        let version = draft.revision
        return Binding(get: { session.state.text },
                       set: { session.state.edit($0, revision: version) })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 7) {
                HStack(spacing: 4) {
                    Button(action: close) { Image(systemName: "chevron.left") }
                        .buttonStyle(PadButtonStyle())
                        .frame(width: 40)
                        .accessibilityLabel("返回")
                    Text("原生 Dot").font(.headline)
                        .frame(maxWidth: .infinity)
                    if !WatchLayout.current.short {
                        Companion(mood: draft.sending ? .focus : (draft.receipt == nil ? .wave : .agree), size: 36)
                    }
                }
                if let receipt = draft.receipt {
                    Label("手机已收草稿", systemImage: "checkmark.circle.fill")
                        .font(.footnote.bold()).foregroundStyle(Style.mint)
                    Text("尚未发给 Dot").font(.headline)
                    Text(verbatim: receipt).font(.footnote)
                    Button("写新任务") { session.state.clear() }
                        .buttonStyle(PadButtonStyle())
                    Text("写新任务不会清除手机草稿。").font(.caption2).foregroundStyle(Style.secondary)
                } else if draft.sending {
                    ProgressView().accessibilityLabel("等待 iPhone 确认")
                    Text("等待 iPhone 确认…").font(.footnote)
                    Text("可以返回，稍后在这里查看回执。").font(.footnote).foregroundStyle(Style.secondary)
                } else {
                    editor
                }
                Text("原生声音在 iPhone 的 ChatGPT 中。打开 Dot 对话，点电话图标。")
                    .font(.footnote).foregroundStyle(Style.secondary)
                Text("可从手机「云端与账号」打开 ChatGPT。登录状态由官方应用或浏览器保存。")
                    .font(.footnote).foregroundStyle(Style.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
        .id(draft.revision)
    }

    @ViewBuilder private var editor: some View {
        if let issue = draft.issue {
            Text(verbatim: issue).font(.footnote).foregroundStyle(.orange)
            Text("手表已保留草稿。重传前请查看手机「原生 Dot」。")
                .font(.footnote).foregroundStyle(Style.secondary)
        }
        WatchPromptField(label: "写任务", draft: editorBinding, error: $inputError)
        if !draft.taskText.isEmpty {
            Text(verbatim: draft.taskText)
                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(draft.withinLimit ? "\(draft.taskText.count) / 600" : "内容太长，请精简。")
                .font(.caption2).foregroundStyle(draft.withinLimit ? Style.secondary : Color.orange)
        }
        Text("仅传这段文字。请在 iPhone「原生 Dot」核对后自行发送。")
            .font(.footnote).foregroundStyle(Style.secondary)
        if !model.isOnline {
            Text("请打开配对 iPhone 上的 TizzyQ Dot。").font(.footnote).foregroundStyle(.orange)
            Button("重连 iPhone") { model.reconnect() }.buttonStyle(PadButtonStyle())
        }
        Button(draft.issue == nil ? "传到 iPhone" : "重传到 iPhone") {
            guard draft.canSend, model.isOnline else { return }
            if draft.issue != nil { retry = true }
            else { session.send(using: model) }
        }
        .buttonStyle(PadButtonStyle(primary: true))
        .disabled(!draft.canSend || !model.isOnline)
        .opacity(draft.canSend && model.isOnline ? 1 : 0.45)
        .confirmationDialog("手机里还没有这份草稿？", isPresented: $retry, titleVisibility: .visible) {
            Button("确认重传") { session.send(using: model) }
            Button("取消", role: .cancel) {}
        }
        if !draft.text.isEmpty {
            Button("清除手表草稿") { clearDraft = true }
                .buttonStyle(PadButtonStyle())
                .confirmationDialog("清除手表上的草稿？", isPresented: $clearDraft, titleVisibility: .visible) {
                    Button("清除", role: .destructive) {
                        session.state.clear()
                        inputError = nil
                    }
                    Button("取消", role: .cancel) {}
                }
        }
    }
}

@MainActor
private struct LiveCheckPanel: View {
    @ObservedObject var model: AssistantModel
    let close: () -> Void
    @State private var checkID = UUID()
    @State private var result: String?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Button(action: close) { Image(systemName: "chevron.left") }
                        .buttonStyle(PadButtonStyle())
                        .frame(width: 40)
                        .accessibilityLabel("返回")
                    Text("通话自检").font(.headline).frame(maxWidth: .infinity)
                }
                if let result {
                    Label(failed ? "未完成检查" : "检查结果",
                          systemImage: failed ? "exclamationmark.circle" : "list.bullet")
                        .font(.footnote.bold()).foregroundStyle(failed ? Color.orange : Style.mint)
                    Text(verbatim: result)
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重新检查") {
                        self.result = nil
                        checkID = UUID()
                    }
                    .buttonStyle(PadButtonStyle())
                } else {
                    ProgressView().accessibilityLabel("检查手表与手机连接")
                    Text("正在检查 iPhone…").font(.footnote)
                }
                Text("不录音，不计费。自检不验证网络或密钥有效性。麦克风在通话时授权。")
                    .font(.footnote).foregroundStyle(Style.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
        .task(id: checkID) {
            let token = checkID
            guard result == nil else { return }
            do {
                let note = try await model.liveCheck()
                guard !Task.isCancelled, token == checkID else { return }
                failed = false
                result = note
            } catch {
                guard !Task.isCancelled, token == checkID else { return }
                failed = true
                result = AssistantIssue.userMessage(error)
            }
        }
    }
}
