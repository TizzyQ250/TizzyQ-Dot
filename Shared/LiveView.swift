import Foundation
import SwiftUI
#if os(watchOS)
import WatchKit
#endif

/// Installed separately on the phone and watch. Consent applies only to future
/// explicit taps of this device's live call button. It never resumes a call.
@MainActor
struct LiveView: View {
    @StateObject private var call: LiveCall
    @AppStorage("dot.live.openai.consent.v1") private var accepted = false
    @State private var appeared = false
    @State private var started = false
    @State private var suspended = false
    @State private var review = false
    @State private var taskText = ""
    @State private var taskIssue = ""
    @State private var staging = false
    @State private var staged = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isLuminanceReduced) private var dimmed

    #if os(watchOS)
    private let model: AssistantModel
    init(model: AssistantModel) {
        self.model = model
        _call = StateObject(wrappedValue: LiveCall(model: model))
    }
    @Environment(\.watchLowPower) private var lowPower
    private var layout: WatchLayout { WatchLayout.current }
    private var showSideMeters: Bool { !layout.compact && !lowPower && !still }
    private let accent = Style.mint
    private let lilac = Style.lavender
    #else
    @ObservedObject private var bridge: PhoneBridge
    @State private var checkingVoice = false
    init(bridge: PhoneBridge) {
        self.bridge = bridge
        _call = StateObject(wrappedValue: LiveCall(bridge: bridge))
    }
    private let accent = Color.teal
    private let lilac = Color.indigo
    #endif

    private var running: Bool {
        started && call.phase != .idle && call.phase != .failed
    }
    private var active: Bool { scene == .active && !dimmed }
    private var elapsed: String {
        String(format: "%02d:%02d", call.elapsed / 60, call.elapsed % 60)
    }
    private var stateLabel: String {
        if suspended { return "通话已结束" }
        switch call.phase {
        case .idle: return started ? "通话已结束" : "实时通话"
        case .connecting: return "正在接通"
        case .listening: return call.muted ? "已静音" : "我在听"
        case .hearing: return call.muted ? "已静音" : "听你说"
        case .thinking: return "想一想"
        case .speaking: return "TizzyQ 在说"
        case .failed: return "连接中断"
        }
    }
    private var mood: Companion.Mood {
        if suspended || dimmed { return .sleep }
        return Companion.liveMood(phase: call.phase, user: call.userText,
                                  reply: call.replyText, level: call.level)
    }
    private var volume: CGFloat {
        #if os(watchOS)
        guard !lowPower else { return 0 }
        #endif
        guard !still && active && running && call.level.isFinite else { return 0 }
        if call.muted && call.phase != .speaking { return 0 }
        return CGFloat(min(1, max(0, call.level)))
    }
    private var color: Color { call.phase == .speaking ? lilac : accent }

    var body: some View {
        Group {
            if !accepted { consent }
            else if dimmed {
                Companion(mood: .sleep, size: 54)
            } else if review {
                #if os(iOS)
                if staged {
                    NativeDotSheet(bridge: bridge)
                } else { taskReview.opacity(scene == .active ? 1 : 0) }
                #else
                taskReview.opacity(scene == .active ? 1 : 0)
                #endif
            } else {
                #if os(watchOS)
                wrist
                #else
                phone
                #endif
            }
        }
        .privacySensitive()
        .onAppear {
            guard !appeared else { return }
            appeared = true
            if accepted && active { connect() }
        }
        .onChange(of: scene) { _, value in
            // Permission prompts can transiently mark the app inactive during setup.
            if running && (value == .background || (value == .inactive && !call.preparingAudio)) {
                stop()
            }
        }
        .onChange(of: dimmed) { _, value in if value { stop() } }
        #if os(iOS)
        .sheet(isPresented: $checkingVoice) {
            NavigationStack {
                VoiceCheck(bridge: bridge).toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { checkingVoice = false }
                    }
                }
            }
        }
        .onChange(of: bridge.projectText) { _, _ in stop() }
        .onChange(of: bridge.watchCalling) { _, active in
            if active { hangUp() }
        }
        #endif
        .onDisappear { stop() }
    }

    private func connect(agreeing: Bool = false) {
        guard active, accepted || agreeing, !running else { return }
        #if os(iOS)
        guard bridge.hasKey && !bridge.watchCalling else { return }
        #endif
        if agreeing { accepted = true }
        suspended = false
        started = true
        call.start()
    }

    private func stop() {
        guard started else { return }
        started = false
        suspended = true
        call.end()
    }

    private func hangUp() {
        stop()
        dismiss()
    }

    @ViewBuilder private var writeToDot: some View {
        if running && !call.userText.isEmpty && call.phase != .hearing {
            Button {
                // Copy the visible user caption before end() clears both sides.
                // Review is local. Preparing a task is always another explicit tap.
                taskText = call.userText
                review = true
                stop()
            } label: {
                Label("挂断并写给 Dot", systemImage: "envelope")
                    .font(.footnote.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(accent)
            .accessibilityHint("停止通话，仅带入你刚说的话，修改后再确认。")
        }
    }

    private var cleanTask: String {
        taskText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var taskReview: some View {
        ScrollView {
            VStack(spacing: 12) {
                Companion(mood: staged ? .agree : .listening, size: 54)
                Text(staged ? "已暂存到 iPhone" : "通话已结束").font(.headline)
                if staged {
                    Text("请到手机「原生 Dot」核对，再复制到 ChatGPT 或用邮件发送。尚未发送给 Dot。")
                    Button("完成") { dismiss() }.buttonStyle(.borderedProminent)
                } else {
                    Text("只带入你最后一段可见字幕。转录可能有误，请先核对。")
                        .foregroundStyle(.secondary)
                    #if os(watchOS)
                    TextField("编辑任务", text: $taskText)
                        .disabled(staging)
                    Text(verbatim: taskText).fixedSize(horizontal: false, vertical: true)
                    #else
                    TextField("编辑任务", text: $taskText, axis: .vertical)
                        .lineLimit(3...12)
                        .textFieldStyle(.roundedBorder)
                        .disabled(staging)
                    #endif
                    Text("\(cleanTask.count) / 600").monospacedDigit()
                    if cleanTask.count > 600 || cleanTask.utf8.count > 4500 {
                        Text("请缩短任务后再暂存。").foregroundStyle(.orange)
                    }
                    if !taskIssue.isEmpty { Text(verbatim: taskIssue).foregroundStyle(.orange) }
                    #if os(watchOS)
                    Button(staging ? "传送中…" : "传到 iPhone") { stage() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStage)
                    #else
                    Button("存为待核对任务") { stage() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStage)
                    #endif
                    Text("仅暂存到手机，不自动发送给 Dot。").foregroundStyle(.secondary)
                    Button("丢弃并关闭") { dismiss() }.buttonStyle(.bordered).disabled(staging)
                }
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            #if os(watchOS)
            .font(.footnote)
            .padding(.horizontal, 3)
            #else
            .padding(22)
            #endif
        }
        #if os(iOS)
        .background(DotSky())
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private var canStage: Bool {
        active && !staging && !staged && (1...600).contains(cleanTask.count) && cleanTask.utf8.count <= 4500
    }

    private func stage() {
        guard canStage else { return }
        staging = true
        taskIssue = ""
        let task = cleanTask
        Task { @MainActor in
            defer { staging = false }
            do {
                #if os(watchOS)
                _ = try await model.handoffToDot(task)
                #else
                try bridge.prepareDotDraft(task)
                #endif
                taskText = ""
                staged = true
            } catch { taskIssue = AssistantIssue.userMessage(error) }
        }
    }

    private var consent: some View {
        ScrollView {
            VStack(spacing: 14) {
                #if os(watchOS)
                Companion(mood: .listening, size: 48)
                #else
                Companion(mood: .listening, size: 142)
                #endif
                Text("实时通话").font(.headline)
                VStack(alignment: .leading, spacing: 12) {
                    #if os(watchOS)
                    Text("请让手表和配对 iPhone 上的 TizzyQ Dot 都保持在前台。手表通过 iPhone 接通。")
                    #endif
                    Text("此处使用独立的 OpenAI 实时模型，无法接通你的原生 Dot。通话时，未静音的麦克风音频会持续传给 OpenAI。你会听到 AI 合成声音，语音 API 按用量另行计费。")
                    Text("App 不将通话录音和字幕写入磁盘。如需写给原生 Dot，可点「挂断并写给 Dot」核对你说的最后一段文字。服务商的数据留存遵循其条款。请避免说出敏感信息。")
                    Text("如果你已在 iPhone 上启用项目摘录，该摘录也会发给 OpenAI。通话不读取其他对话或健康数据，不会控制电脑或自动画图。")
                    #if os(iOS)
                    if !bridge.projectText.isEmpty {
                        Label("本次将使用已启用的项目摘录", systemImage: "folder.fill").foregroundStyle(.teal)
                    }
                    #endif
                    Text("同意后，下次点通话会直接接通。可在本机的声音设置里恢复确认。切到后台会挂断。单次最长 10 分钟。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                #if os(watchOS)
                .font(.footnote)
                #else
                .font(.callout)
                .padding(18)
                .modifier(DotGlass(radius: 24))
                #endif
                Button("同意并接通") { connect(agreeing: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!active)
                    #if os(watchOS)
                    .tint(accent).foregroundStyle(.black)
                    #else
                    .controlSize(.large)
                    #endif
                Button("暂不接通") { dismiss() }.buttonStyle(.bordered)
            }
            #if os(watchOS)
            .padding(.horizontal, 4).padding(.bottom, 8)
            #else
            .padding(22)
            #endif
        }
        #if os(iOS)
        .background(DotSky())
        #endif
    }

    private var animateRing: Bool {
        #if os(watchOS)
        // Small watches display the latest measured level directly.
        return showSideMeters
        #else
        return !still
        #endif
    }

    private func avatar(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.28), lilac.opacity(0.06)],
                                     center: .center, startRadius: 0, endRadius: size * 0.5))
            Circle()
                .stroke(color.opacity(0.32), lineWidth: 1 + volume * 2)
                .scaleEffect(0.91 + volume * 0.15)
                .animation(animateRing ? .easeOut(duration: 0.14) : nil, value: volume)
            Companion(mood: mood, size: size * 0.92)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onTapGesture { call.interrupt() }
        .accessibilityHidden(true)
    }

    // Bar heights follow measured audio amplitude. No additional timer runs.
    private func wave(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: width * 0.6) {
            ForEach(0..<9, id: \.self) { i in
                let strength: CGFloat = [0.28, 0.57, 0.43, 0.87, 1, 0.62, 0.74, 0.40, 0.25][i]
                Capsule()
                    .fill(color)
                    .frame(width: width, height: width + (height - width) * volume * strength)
            }
        }
        .frame(height: height)
        .animation(still ? nil : .linear(duration: 0.11), value: volume)
        .accessibilityHidden(true)
    }

    private var status: some View {
        HStack(spacing: 5) {
            Image(systemName: call.muted && running ? "mic.slash.fill" : "waveform")
                .foregroundStyle(call.muted && running ? Color.orange : color)
            Text(stateLabel).fontWeight(.semibold)
            if running {
                if call.usingProject {
                    Image(systemName: "folder.fill").foregroundStyle(accent)
                        .accessibilityLabel("正在使用项目摘录")
                }
                Text(elapsed).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .accessibilityElement(children: .combine)
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !call.userText.isEmpty {
                caption("我", text: call.userText, tint: accent)
            }
            if !call.replyText.isEmpty {
                caption("TizzyQ", text: call.replyText, tint: lilac)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? nil : .easeOut(duration: 0.18), value: call.userText.isEmpty)
        .animation(still ? nil : .easeOut(duration: 0.18), value: call.replyText.isEmpty)
    }

    private func caption(_ name: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption.bold()).foregroundStyle(tint)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .transition(still ? .identity : .opacity.combined(with: .move(edge: .bottom)))
    }

    @ViewBuilder private var message: some View {
        if running && call.linkSlow {
            Text("配对传输较慢，请靠近 iPhone。").foregroundStyle(.orange)
        }
        if suspended {
            Text("已关闭麦克风。要继续请重新接通。")
        } else if !call.note.isEmpty {
            Text(verbatim: call.note)
                .foregroundStyle(call.phase == .failed ? Color.orange : Color.secondary)
        } else if call.phase == .failed {
            Text("请检查 iPhone 的网络、OpenAI 密钥和麦克风权限。")
        } else if call.phase == .connecting {
            Text("正在准备麦克风和通话，请保持在前台。")
        } else if call.phase == .listening && !call.muted {
            Text("可以直接说话。")
        } else if call.phase == .speaking {
            if call.requiresManualInterrupt {
                Text("当前外放需点小龙打断。要直接插话，请试用耳机。")
            } else { Text(call.muted ? "点小龙可打断。" : "开口或点小龙打断。") }
        }
        if !running && !suspended && (call.phase == .failed || started) {
            #if os(watchOS)
            Text("也可以回首页点麦克风，选听写后发送文字。")
            #else
            Button { checkingVoice = true } label: {
                Label("语音自检", systemImage: "stethoscope")
            }
            .buttonStyle(.bordered)
            Text("也可以回首页点「听写」，修改识别内容后发送。")
            #endif
        }
    }

    private var retry: some View {
        VStack(spacing: 8) {
            Button("重新接通") { connect() }
                .buttonStyle(.borderedProminent)
                .disabled(!active)
            Button("关闭") { dismiss() }.buttonStyle(.bordered)
        }
    }

    #if os(watchOS)
    private var wrist: some View {
        VStack(spacing: 4) {
            status.font(.footnote)
            ScrollView {
                LazyVStack(spacing: 5) {
                    HStack(spacing: 3) {
                        if showSideMeters { wave(width: 2, height: 18) }
                        avatar(size: layout.callPortrait)
                        if showSideMeters { wave(width: 2, height: 18) }
                    }
                    if running && (!call.userText.isEmpty || !call.replyText.isEmpty) {
                        let recent = (call.phase == .hearing && !call.userText.isEmpty) || call.replyText.isEmpty
                            ? call.userText : call.replyText
                        Text(verbatim: recent).lineLimit(2).truncationMode(.head)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        writeToDot
                    }
                    message.fixedSize(horizontal: false, vertical: true)
                    if running && (!call.userText.isEmpty || !call.replyText.isEmpty) {
                        Divider()
                        captions
                    }
                    if running && call.usingProject { Text("正在使用项目摘录").font(.caption2).foregroundStyle(accent) }
                    if !running { retry }
                    Text("OpenAI · 按量计费").foregroundStyle(Style.secondary).font(.caption2)
                }
                .font(.footnote)
                .padding(.horizontal, 3)
            }
            if running {
                HStack(spacing: 6) {
                    Button(action: call.toggleMute) {
                        Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(call.muted ? Color.orange : Color.white)
                    }
                    .accessibilityLabel(call.muted ? "取消静音" : "静音")
                    Button(action: hangUp) {
                        Image(systemName: "phone.down.fill").foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(Color(red: 0.76, green: 0.12, blue: 0.21), in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("挂断")
                    Button(action: call.interrupt) {
                        Image(systemName: "hand.raised.fill")
                    }
                    .accessibilityLabel("打断回答")
                }
                .buttonStyle(PadButtonStyle())
                .padding(.horizontal, layout.short ? 2 : 4)
            }
        }
        .background {
            RadialGradient(colors: [lilac.opacity(0.14), .black], center: .top, startRadius: 5, endRadius: 150)
                .ignoresSafeArea()
        }
    }
    #else
    private var phone: some View {
        VStack(spacing: 16) {
            status.font(.headline)
            if running && call.usingProject {
                Label("正在使用项目摘录", systemImage: "folder.fill").font(.footnote).foregroundStyle(accent)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 18) {
                        avatar(size: 178)
                        wave(width: 6, height: 36)
                        message.font(.callout)
                        if running && (!call.userText.isEmpty || !call.replyText.isEmpty) {
                            VStack(alignment: .leading, spacing: 10) {
                                captions
                                DotCopyTurn(user: call.userText, reply: call.replyText)
                                writeToDot
                            }
                            .padding(18)
                            .modifier(DotGlass(radius: 24))
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 18)
                }
                .onChange(of: call.userText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: call.replyText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if running {
                HStack(spacing: 14) {
                    control(call.muted ? "取消静音" : "静音",
                            symbol: call.muted ? "mic.slash.fill" : "mic.fill",
                            background: call.muted ? .orange : .indigo, action: call.toggleMute)
                    control("挂断", symbol: "phone.down.fill",
                            background: Color(red: 0.76, green: 0.12, blue: 0.21), action: hangUp)
                    control("打断", symbol: "hand.raised.fill", background: .indigo, action: call.interrupt)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 10)
                .modifier(DotGlass(radius: 34))
                .padding(.horizontal, 16)
            } else { retry }
            Text("OpenAI 实时语音 · AI 生成声音 · 按量计费")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 22)
        .background(DotSky())
    }

    private func control(_ label: String, symbol: String, background: Color,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.title2.weight(.medium)).foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(background, in: Circle())
                Text(label).font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
    #endif
}
