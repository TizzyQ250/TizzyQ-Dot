import Foundation
import SwiftUI

/// A new presentation always starts with a fresh consent screen. Opening the
/// sheet never enables the microphone, contacts xem or reuses a text draft.
struct XEMVoiceTarget: Identifiable {
    let id = UUID()
    let model: String
    #if os(watchOS)
    let revision: String
    #endif
}

@MainActor
struct XEMVoiceView: View {
    let target: XEMVoiceTarget
    @StateObject private var call: XEMVoiceCall
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var initialSetup = false

    #if os(watchOS)
    @Environment(\.watchLowPower) private var lowPower
    private let mint = Style.mint
    private let iris = Style.lavender
    private let inset: CGFloat = 4
    private let gap: CGFloat = 7
    private var size: CGFloat { WatchLayout.current.callPortrait }
    private var animate: Bool { !still && !lowPower }
    init(target: XEMVoiceTarget) {
        self.target = target
        _call = StateObject(wrappedValue: XEMVoiceCall(model: target.model, revision: target.revision))
    }
    #else
    @ObservedObject private var bridge: PhoneBridge
    @ObservedObject private var service: XEMService
    @State private var allowNetwork = false
    private let mint = Color.teal
    private let iris = Color.indigo
    private let inset: CGFloat = 20
    private let gap: CGFloat = 16
    private var size: CGFloat { 150 }
    private var animate: Bool { !still }
    init(bridge: PhoneBridge, target: XEMVoiceTarget) {
        self.bridge = bridge
        self.service = bridge.xem
        self.target = target
        _call = StateObject(wrappedValue: XEMVoiceCall(bridge: bridge, model: target.model))
    }
    #endif

    private var active: Bool { scene == .active && !dimmed }
    private var running: Bool { call.phase != .idle && call.phase != .failed && call.phase != .ended }
    private var canBegin: Bool {
        guard active, call.phase == .idle, !target.model.isEmpty else { return false }
        #if os(iOS)
        return !service.busy && !bridge.watchCalling && !bridge.xemWatchCalling &&
            target.model.utf8.elementsEqual(service.model.utf8)
        #else
        return true
        #endif
    }

    var body: some View {
        Group {
            if dimmed { Companion(mood: .sleep, size: 44) }
            else if call.phase == .idle { consent }
            else { conversation }
        }
        #if os(watchOS)
        .font(.footnote)
        .background {
            RadialGradient(colors: [iris.opacity(0.18), .black], center: .top, startRadius: 0, endRadius: 152)
                .ignoresSafeArea()
        }
        #else
        .background(DotSky())
        .onChange(of: bridge.watchCalling) { _, started in if started { close() } }
        .onChange(of: bridge.xemWatchCalling) { _, started in if started { close() } }
        .onChange(of: service.model) { _, _ in close() }
        #endif
        .privacySensitive()
        .opacity(scene == .active ? 1 : 0)
        .onChange(of: call.phase) { _, next in
            if next != .connecting { initialSetup = false }
        }
        .onChange(of: scene) { _, next in
            guard running else { return }
            // System permission dialogs may transiently take focus during setup.
            if next == .background || (next == .inactive && !(initialSetup && call.preparing)) {
                call.stop()
            }
        }
        .onChange(of: dimmed) { _, value in if value && running { call.stop() } }
        .onDisappear { call.stop() }
    }

    private func begin() {
        guard canBegin else { return }
        initialSetup = true
        #if os(watchOS)
        call.start(allowNetwork: false)
        #else
        call.start(allowNetwork: allowNetwork)
        #endif
    }

    private func close() {
        call.stop()
        dismiss()
    }

    private var consent: some View {
        ScrollView {
            VStack(spacing: gap) {
                #if os(watchOS)
                Text("语音助手").font(.headline)
                #else
                Companion(mood: .wave, size: 100).accessibilityHidden(true)
                Text("和 TizzyQ 聊聊").font(.title2.bold())
                #endif
                modelName
                VStack(alignment: .leading, spacing: gap) {
                    #if os(watchOS)
                    Text("先在 iPhone 的「xem API」点「准备手表语音」。两端保持前台。手表录音传到 iPhone，在手机本机识别普通话。")
                    #else
                    Text("请说普通话。iPhone 默认在本机识别。停顿约 1 秒后自动提交文字，读完回答后继续听。")
                    Toggle("本次允许 Apple 联网识别", isOn: $allowNetwork)
                        .font(.subheadline.weight(.medium))
                    Text(allowNetwork
                         ? "识别时可能将语音发送给 Apple。关闭后仅使用本机识别。"
                         : "如果设备缺少普通话离线识别资源，可以开启此项。音频可能交给 Apple 处理。")
                        .font(.footnote).foregroundStyle(.secondary)
                    #endif
                    Text("你停顿后，iPhone 会自动把本次提问和最近最多 6 轮语音对话的文字发给第三方 ai.xem8k5.top。该站可能收费并保留文字。请避免说出敏感信息。")
                    Text("每轮最多说 45 秒。系统读出前 260 字后继续听。点小龙或举手键可打断，已发出的请求仍可能计费。单次最长 10 分钟，退到后台会挂断。")
                    Text("应用不保存录音和字幕，不附加文字窗口的聊天、项目或健康数据。")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                #if os(iOS)
                .font(.callout)
                .padding(18)
                .modifier(DotGlass(radius: 24))
                #endif
                Button("同意并开始", action: begin)
                    .disabled(!canBegin)
                    #if os(watchOS)
                    .buttonStyle(PadButtonStyle(primary: true))
                    #else
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    #endif
                Button("暂不开始", action: close).buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, inset).padding(.vertical, gap)
        }
    }

    private var modelName: some View {
        Text(verbatim: target.model)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(iris)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("当前模型 \(target.model)")
    }

    private var stateLabel: String {
        switch call.phase {
        case .idle: return "语音助手"
        case .connecting: return "正在准备"
        case .listening: return "我在听"
        case .hearing: return "听你说"
        case .finishing: return "识别中"
        case .thinking: return "思考中"
        case .speaking: return "正在朗读"
        case .paused: return "已暂停"
        case .failed: return "语音中断"
        case .ended: return "已结束"
        }
    }

    private var hint: String {
        if !call.note.isEmpty { return call.note }
        switch call.phase {
        case .listening: return "请说话，停顿后自动发送。"
        case .hearing: return "说完稍作停顿。"
        case .thinking, .speaking: return call.canInterrupt ? "轻点小龙打断。" : ""
        case .paused: return "点继续后再说话。"
        case .ended, .failed: return "麦克风已关闭。返回后可重新开始。"
        default: return ""
        }
    }

    private var mood: Companion.Mood {
        switch call.phase {
        case .idle: return .wave
        case .connecting: return .explore
        case .listening: return .listening
        case .paused, .ended: return .sleep
        case .failed: return .sad
        case .hearing, .finishing, .thinking, .speaking:
            let stage: LivePhase = call.phase == .speaking ? .speaking : call.phase == .hearing ? .hearing : .thinking
            return Companion.liveMood(phase: stage, user: call.userText, reply: call.replyText, level: call.level)
        }
    }

    private var avatar: some View {
        let color = call.phase == .speaking ? iris : mint
        let level = animate && call.level.isFinite && running ? CGFloat(min(1, max(0, call.level))) : 0
        return ZStack {
            Circle().fill(RadialGradient(colors: [color.opacity(0.25), iris.opacity(0.07)],
                                         center: .center, startRadius: 0, endRadius: size / 2))
            Circle().stroke(color.opacity(0.55), lineWidth: 1 + 2 * level)
                .scaleEffect(0.88 + 0.12 * level)
                .animation(animate ? .easeOut(duration: 0.13) : nil, value: level)
            Companion(mood: mood, size: size * 0.9)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onTapGesture { if active && call.canInterrupt { call.interrupt() } }
        .accessibilityHidden(true)
    }

    private var status: some View {
        HStack(spacing: 5) {
            Image(systemName: call.phase == .paused ? "pause.fill" : "waveform")
                .foregroundStyle(call.phase == .speaking ? iris : mint)
            Text(stateLabel).fontWeight(.semibold)
            if running {
                Text(String(format: "%02d:%02d", call.elapsed / 60, call.elapsed % 60))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var portrait: some View {
        #if os(watchOS)
        let prior = call.replyText
        let current = call.userText
        let showReply = !prior.isEmpty && (call.phase == .speaking || call.phase == .listening || current.isEmpty)
        let line = showReply ? prior : current
        if running && !line.isEmpty {
            HStack(spacing: 5) {
                avatar
                Text(verbatim: line)
                    .lineLimit(2).truncationMode(showReply ? .tail : .head)
                    .font(.footnote).foregroundStyle(showReply ? iris : mint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
            }
        } else { avatar }
        #else
        avatar
        #endif
    }

    private var conversation: some View {
        VStack(spacing: gap) {
            status
            #if os(iOS)
            Text(verbatim: target.model).font(.subheadline.weight(.medium))
                .lineLimit(1).truncationMode(.middle).foregroundStyle(iris)
                .padding(.horizontal, inset)
            #endif
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: gap) {
                        portrait.id("top")
                        if !hint.isEmpty {
                            Text(verbatim: hint)
                                .font(.footnote)
                                .foregroundStyle(call.phase == .failed ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.center)
                        }
                        if !call.userText.isEmpty || !call.replyText.isEmpty {
                            VStack(alignment: .leading, spacing: gap) {
                                if !call.userText.isEmpty {
                                    caption("我", line: call.userText, tint: mint)
                                }
                                if !call.replyText.isEmpty {
                                    caption("TizzyQ", line: call.replyText, tint: iris)
                                    if call.replyText.count > 260 {
                                        Text("系统仅读出前 260 字。").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            #if os(iOS)
                            .padding(18).modifier(DotGlass(radius: 22))
                            #endif
                        }
                        #if os(watchOS)
                        modelName
                        #endif
                        Text("xem API · 可能计费")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, inset)
                }
                .onChange(of: call.phase) { _, next in
                    if next == .listening || next == .failed || next == .ended {
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
            }
            if running { controls }
            else { Button("返回", action: close).buttonStyle(.bordered) }
        }
        .padding(.vertical, inset)
    }

    private func caption(_ name: String, line: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption.bold()).foregroundStyle(tint)
            Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        HStack(spacing: gap) {
            control(call.phase == .paused ? "继续" : "暂停",
                    symbol: call.phase == .paused ? "play.fill" : "pause.fill",
                    available: call.canPause, action: call.togglePause)
            control("挂断", symbol: "phone.down.fill", destructive: true, action: close)
            control("打断", symbol: "hand.raised.fill", available: call.canInterrupt, action: call.interrupt)
                .accessibilityHint("停止当前回复并继续听")
        }
        #if os(iOS)
        .padding(.vertical, 14).padding(.horizontal, 10)
        .modifier(DotGlass(radius: 34))
        .padding(.horizontal, inset)
        #endif
    }

    private func control(_ title: String, symbol: String, available: Bool = true,
                         destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let color = destructive ? Color(red: 0.78, green: 0.1, blue: 0.2) : Color.indigo
            #if os(watchOS)
            Image(systemName: symbol).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(destructive ? color : Style.graphite, in: Capsule())
                .contentShape(Rectangle())
            #else
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(.white)
                    .frame(width: 54, height: 54).background(color, in: Circle())
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(!available || !active)
        .opacity(available ? 1 : 0.42)
    }
}
