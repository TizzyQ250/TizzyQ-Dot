import Combine
import Foundation
import SwiftUI
import WatchKit

@main
@MainActor
struct TizzyQDotWatchApp: App {
    var body: some Scene {
        WindowGroup {
            WatchHome()
                .tint(Style.mint)
        }
    }
}

enum Style {
    static let mint = Color(red: 0.39, green: 0.95, blue: 0.76)
    static let graphite = Color(red: 0.14, green: 0.12, blue: 0.20)
    static let lavender = Color(red: 0.78, green: 0.71, blue: 1)
    static let secondary = Color(red: 0.85, green: 0.83, blue: 0.95)
    static let stop = Color(red: 1, green: 0.53, blue: 0.48)
}

// Size the interface in points, independently of the paired watch's name,
// product identifier or the version of watchOS it runs.
struct WatchLayout {
    let screen: CGSize

    @MainActor static let current = WatchLayout(screen: WKInterfaceDevice.current().screenBounds.size)

    var short: Bool { screen.width <= 162 || screen.height <= 197 }
    var compact: Bool { screen.width <= 184 || screen.height <= 224 }
    var portrait: CGFloat { short ? 50 : compact ? 56 : 65 }
    var gallery: CGFloat { short ? 68 : compact ? 86 : 103 }
    var callPortrait: CGFloat { short ? 44 : compact ? 52 : 58 }
}

private struct LowPowerKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var watchLowPower: Bool {
        get { self[LowPowerKey.self] }
        set { self[LowPowerKey.self] = newValue }
    }
}

// Keep the system's refraction on controls only. Stronger contrast, reduced
// transparency, always-on screens and older versions all get opaque surfaces.
private struct WatchGlass: ViewModifier {
    let primary: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.watchLowPower) private var lowPower

    func body(content: Content) -> some View {
        // On 40/44 mm watches reserve glass compositing for the main action.
        if #available(watchOS 26.0, *), !opaque, !dimmed, !lowPower,
           contrast == .standard, primary || !WatchLayout.current.compact {
            content
                .background(primary ? Style.mint : Color.clear, in: Capsule())
                .glassEffect(.regular.tint(primary ? Style.mint : Style.lavender.opacity(0.13))
                    .interactive(!still), in: Capsule())
        } else {
            content.background(primary ? Style.mint : Style.graphite, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.6))
        }
    }
}

struct PadButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.74)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 40)
            .foregroundStyle(primary ? Color.black : Color.white)
            .modifier(WatchGlass(primary: primary))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.64 : 1)
    }
}

// Keep the small screens centered when possible and scrollable at large text sizes.
struct Page<Content: View>: View {
    let content: Content

    init(@ViewBuilder _ content: () -> Content) {
        self.content = content()
    }

    private var stack: some View {
        VStack(spacing: 5) { content }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack.fixedSize(horizontal: false, vertical: true)
            ScrollView { stack }
        }
    }
}

@MainActor
private struct WatchHome: View {
    @StateObject private var link = WatchLink()
    @StateObject private var assistant = AssistantModel()
    @StateObject private var dotTasks = WatchDotSession()
    @State private var remote = false
    @State private var practice = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var compact: Bool { WatchLayout.current.compact }

    var body: some View {
        Group {
            if !remote {
                AssistantView(model: assistant, dot: dotTasks, openRemote: { remote = true })
            } else if practice {
                Controls(peer: "离线练习", practice: true, send: { _ in }, finish: { practice = false })
            } else {
                connection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.watchLowPower, lowPower)
        .background {
            ZStack {
                Color.black
                if !dimmed && !lowPower {
                    RadialGradient(colors: [Style.lavender.opacity(0.26), .clear],
                                   center: UnitPoint(x: 0.33, y: 0.21), startRadius: 0, endRadius: 142)
                    RadialGradient(colors: [Style.mint.opacity(0.14), .clear],
                                   center: UnitPoint(x: 0.88, y: 0.79), startRadius: 0, endRadius: 107)
                }
            }
            .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onAppear { assistant.start() }
        .onChange(of: assistant.state) { _, state in
            if state == .speaking && (remote || scenePhase == .background) {
                assistant.stopSpeaking()
            }
        }
        .onChange(of: scenePhase) { _, newValue in
            if newValue == .background {
                link.stop()
                assistant.stopSpeaking()
            } else if newValue == .active {
                assistant.start()
            }
        }
    }

    @ViewBuilder private var connection: some View {
        switch link.phase {
        case .idle:
            Page {
                HStack(spacing: 5) {
                    Companion(mood: .wave, size: compact ? 32 : 42)
                    Text("Mac 遥控")
                        .font(.system(size: compact ? 16 : 18, weight: .bold, design: .rounded))
                }
                Button(link.lastMac == nil ? "搜索 Mac" : "重连上次的 Mac") {
                    link.start(reconnect: link.lastMac != nil)
                }
                    .buttonStyle(PadButtonStyle(primary: true))
                if link.lastMac != nil {
                    Button("选择其他 Mac") { link.start() }
                        .buttonStyle(PadButtonStyle())
                }
                Button("离线练习") { practice = true }
                    .buttonStyle(PadButtonStyle())
                Button("返回") { remote = false }
                    .buttonStyle(PadButtonStyle())
            }
        case .scanning:
            ScrollView {
                VStack(spacing: 7) {
                    Companion(mood: .search, size: compact ? 35 : 48)
                    Label(link.tryingLastMac ? "寻找上次的 Mac" : "搜索附近的 Mac", systemImage: "dot.radiowaves.left.and.right")
                        .font(.footnote.bold())
                        .foregroundStyle(Style.mint)
                    if link.devices.isEmpty {
                        Text("在 Mac 上打开 TizzyQ Dot，点「开始接收」。")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                    }
                    ForEach(link.devices, id: \.id) { device in
                        Button {
                            link.connect(device)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: device.id.uuidString == link.lastMac ? "star.fill" : "laptopcomputer")
                                Text(device.name).truncationMode(.middle)
                            }
                        }
                        .buttonStyle(PadButtonStyle(primary: true))
                    }
                    cancel
                }
                .padding(.vertical, 5)
            }
        case .connecting:
            Page {
                Companion(mood: .search, size: compact ? 42 : 56)
                Text("正在连接").font(.headline)
                peerLabel
                cancel
            }
        case .confirm(let code):
            Page {
                HStack(spacing: 5) {
                    Companion(mood: .focus, size: compact ? 32 : 46)
                    peerLabel
                }
                Text(verbatim: code)
                    .font(.system(size: 29, weight: .bold, design: .monospaced))
                    .foregroundStyle(Style.mint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(Text(code.map(String.init).joined(separator: " ")))
                Text("两边数字一致时，在 Mac 上点「允许连接」。")
                    .font(.footnote)
                cancel
            }
        case .connected:
            if link.canControl {
                Controls(peer: link.peerName, practice: false, send: link.send, finish: link.stop)
            } else {
                Page {
                    Text("已连通 · 暂未遥控").font(.headline)
                    Text("若 Mac 选择了「仅测连接」，请停止测试。允许辅助功能后，点击「开始接收」重新配对。")
                        .font(.footnote)
                    Button("断开连接") { link.stop() }
                        .buttonStyle(PadButtonStyle())
                }
            }
        case .failed(let reason):
            Page {
                Companion(mood: .sad, size: compact ? 38 : 52)
                Text(reason).font(.footnote)
                Button("重新搜索") { link.start() }
                    .buttonStyle(PadButtonStyle(primary: true))
                Button("返回") { link.stop() }
                    .buttonStyle(PadButtonStyle())
            }
        }
    }

    private var peerLabel: some View {
        Text(link.peerName)
            .font(.footnote.bold())
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var cancel: some View {
        Button("取消") { link.stop() }
            .buttonStyle(PadButtonStyle())
    }
}

private struct Controls: View {
    let peer: String
    let practice: Bool
    let send: (PadCommand) -> Void
    let finish: () -> Void
    @State private var slides = false
    @State private var confirmExit = false
    @State private var slide = 1
    @State private var feedback = ""
    @State private var feedbackID = 0

    private var exitLabel: String {
        practice ? "结束练习" : "断开连接"
    }

    var body: some View {
        if confirmExit {
            Page {
                Companion(mood: .wave, size: 42)
                Text(peer).font(.headline).lineLimit(1).truncationMode(.middle)
                Button(exitLabel, action: finish)
                    .buttonStyle(PadButtonStyle(primary: true))
                Button("继续使用") { confirmExit = false }
                    .buttonStyle(PadButtonStyle())
            }
        } else {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Circle().fill(practice ? Color.orange : Style.mint).frame(width: 6, height: 6)
                    Text(feedback.isEmpty ? peer : feedback)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Style.secondary)
                }
                .padding(.horizontal, 8)
                .task(id: feedbackID) {
                    guard !feedback.isEmpty else { return }
                    try? await Task.sleep(nanoseconds: 850_000_000)
                    if !Task.isCancelled { feedback = "" }
                }
                if slides {
                    HStack(spacing: 5) {
                        slideButton(next: false)
                        slideButton(next: true)
                    }
                } else {
                    TouchSurface(practice: practice, waving: feedback == "左键" || feedback == "右键",
                                 action: perform)
                }
                HStack(spacing: 4) {
                    Button(slides ? "空格" : "右键") { perform(slides ? .space : .rightClick) }
                        .buttonStyle(PadButtonStyle())
                    Button(slides ? "触控" : "演示") {
                        feedback = ""
                        slides.toggle()
                    }
                    .buttonStyle(PadButtonStyle())
                    Button { confirmExit = true } label: {
                        Image(systemName: "xmark").foregroundStyle(Style.stop)
                    }
                    .buttonStyle(PadButtonStyle())
                    .frame(width: 40)
                    .accessibilityLabel(Text(exitLabel))
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 3)
            }
        }
    }

    private func slideButton(next: Bool) -> some View {
        Button { perform(next ? .next : .previous) } label: {
            VStack(spacing: 5) {
                Image(systemName: next ? "chevron.right" : "chevron.left")
                    .font(.system(size: 24, weight: .bold))
                Text(next ? "下页" : "上页").font(.footnote.bold())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(next ? Color.black : Color.white)
            .background(next ? Style.mint : Style.graphite, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func perform(_ command: PadCommand) {
        if !practice { send(command) }
        switch command {
        case .move: return
        case .scroll(let y): feedback = y > 0 ? "↑ 向上滚动" : "↓ 向下滚动"
        case .click: feedback = "左键"
        case .rightClick: feedback = "右键"
        case .previous:
            slide = max(1, slide - 1)
            feedback = practice ? "练习 · 第 \(slide) 页" : "上页"
        case .next:
            slide += 1
            feedback = practice ? "练习 · 第 \(slide) 页" : "下页"
        case .space: feedback = "空格"
        }
        feedbackID += 1
        if case .scroll = command { return }
        WKInterfaceDevice.current().play(.click)
    }
}

private struct TouchSurface: View {
    let practice: Bool
    let waving: Bool
    let action: (PadCommand) -> Void
    @GestureState private var finger: CGPoint?
    @State private var startTime: Date?
    @State private var sent = CGSize.zero
    @State private var dragging = false
    @State private var heading: Companion.Mood = .focus
    @State private var cursor = CGPoint(x: 0.77, y: 0.44)
    @State private var gridOffset: CGFloat = 0
    @State private var crown = 0.0
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: [Color(red: 0.22, green: 0.17, blue: 0.33), Style.graphite],
                               startPoint: .top, endPoint: .bottom)
                Canvas { context, size in
                    for row in -1...Int(size.height / 13) + 1 {
                        for col in 0...Int(size.width / 13) {
                            let dot = CGRect(x: CGFloat(col) * 13 + 5,
                                             y: CGFloat(row) * 13 + gridOffset,
                                             width: 1.8, height: 1.8)
                            context.fill(Path(ellipseIn: dot), with: .color(Style.lavender.opacity(0.26)))
                        }
                    }
                }
                VStack(spacing: 4) {
                    Companion(mood: finger != nil ? heading : (waving ? .wave : .happy),
                              size: min(64, geometry.size.height * 0.55))
                    Text("轻点左键 · 表冠滚动")
                        .foregroundStyle(Style.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .font(.system(size: 12, weight: .medium))
                }
                if practice {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Style.mint)
                        .shadow(color: .black, radius: 2)
                        .position(x: cursor.x * geometry.size.width, y: cursor.y * geometry.size.height)
                }
                if let finger {
                    Circle().fill(Style.mint.opacity(0.24))
                        .overlay(Circle().stroke(Style.mint, lineWidth: 1.5))
                        .frame(width: 32, height: 32)
                        .position(finger)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
            .gesture(touch(size: geometry.size))
        }
        .focusable()
        .focused($focused)
        .digitalCrownRotation($crown, from: -1_000_000, through: 1_000_000, by: 1,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: false)
        .onAppear { focused = true }
        .onChange(of: crown) { old, new in
            let y = Int16(clamping: Int(((old - new) * 36).rounded()))
            guard y != 0 else { return }
            gridOffset = (gridOffset + CGFloat(y) / 4).truncatingRemainder(dividingBy: 13)
            action(.scroll(y))
        }
        .onChange(of: finger != nil) { _, isDown in
            if !isDown { resetDrag() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("触控板")
        .accessibilityHint("滑动移动指针，轻点左键，转动表冠滚动。")
        .accessibilityAction { action(.click) }
    }

    private func touch(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($finger) { value, point, _ in point = value.location }
            .onChanged { value in
                if startTime == nil {
                    startTime = value.time
                    focused = true
                }
                move(value.translation, size: size)
            }
            .onEnded { value in
                move(value.translation, size: size)
                if !dragging && value.time.timeIntervalSince(startTime ?? value.time) < 0.5 {
                    action(.click)
                }
                resetDrag()
            }
    }

    private func resetDrag() {
        startTime = nil
        sent = .zero
        dragging = false
        heading = .focus
    }

    private func move(_ delta: CGSize, size: CGSize) {
        guard dragging || hypot(delta.width, delta.height) >= 3 else { return }
        dragging = true
        // Rounding the accumulated translation preserves slow, sub-point movement.
        let total = CGSize(width: (delta.width * 4).rounded(), height: (delta.height * 4).rounded())
        let dx = total.width - sent.width
        let dy = total.height - sent.height
        sent = total
        guard dx != 0 || dy != 0 else { return }
        if abs(dx) >= 2 { heading = dx < 0 ? .runLeft : .search }
        if practice {
            cursor.x = min(0.92, max(0.08, cursor.x + dx / (4 * max(1, size.width))))
            cursor.y = min(0.88, max(0.12, cursor.y + dy / (4 * max(1, size.height))))
        } else {
            action(.move(Int16(clamping: Int(dx)), Int16(clamping: Int(dy))))
        }
    }
}
