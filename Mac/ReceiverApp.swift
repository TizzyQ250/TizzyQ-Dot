import AppKit
import Combine
import SwiftUI

@main
struct ReceiverApp: App {
    @NSApplicationDelegateAdaptor(ReceiverDelegate.self) private var delegate

    var body: some Scene {
        Window("TizzyQ Dot", id: "receiver") {
            ReceiverPanel()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        Window("TizzyQ Dot · 对话", id: "chats") {
            MacConversations()
        }
        .defaultSize(width: 880, height: 630)
        Window("TizzyQ Dot · 健康日记", id: "health") {
            HealthDesk()
        }
        .defaultSize(width: 550, height: 670)
    }
}

private final class ReceiverDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private struct ReceiverPanel: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var receiver = Receiver()
    @State private var trusted = MacInput.isTrusted
    @State private var helpVisible = false
    @State private var uptime = ProcessInfo.processInfo.systemUptime
    private let workspaceEvents = NSWorkspace.shared.notificationCenter
    private let checkAccess = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Companion(mood: listening ? .focus : .wave, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("TizzyQ Dot").font(.title2.bold())
                    Text(receiver.deviceName).font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(status.color).frame(width: 8, height: 8)
                    Text(status.title).font(.callout.weight(.medium))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(status.color.opacity(0.12), in: Capsule())
                Button { helpVisible = true } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.plain)
                .help("连接帮助")
                .accessibilityLabel("连接帮助")
                .popover(isPresented: $helpVisible) { connectionHelp }
            }

            VStack(spacing: 12) {
                if receiver.sessions.isEmpty {
                    intro
                } else {
                    ForEach(receiver.sessions) { item in sessionCard(item) }
                    if receiver.sessions.count < 2 {
                        note(receiver.negotiating > 0 ? "正在核对第二台设备…" : "还能连接一台设备。每台都要单独核对配对码。")
                    }
                }
                if receiver.diagnosticsOnly {
                    Label("仅测连接 · 不接受键盘或鼠标操作", systemImage: "checkmark.shield")
                        .font(.callout.weight(.medium)).foregroundStyle(.teal)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 188)
            .padding(15)
            .background(LinearGradient(colors: [.purple.opacity(0.09), .indigo.opacity(0.05)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16))

            HStack(spacing: 8) {
                Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(trusted ? Color.green : Color.orange)
                Text(trusted ? "辅助功能已允许 · 可选遥控" : "遥控需要允许辅助功能，连接测试可直接使用。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !trusted {
                    Button("打开设置…") { MacInput.requestAccess() }
                }
            }
            .frame(minHeight: 24)

            HStack(spacing: 12) {
                if listening {
                    Text(receiver.diagnosticsOnly ? "再次配对后可切换至遥控" : "锁屏、睡眠或关闭此窗口时停止接收")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(receiver.diagnosticsOnly ? "停止测试" : "停止接收") { receiver.stop() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("仅测连接") { receiver.start(diagnosticsOnly: true) }
                    Spacer()
                    Button("开始接收") { receiver.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!trusted)
                }
            }
            .controlSize(.large)

            Divider()
            HStack {
                Button { openWindow(id: "chats") } label: {
                    Label("对话历史", systemImage: "bubble.left.and.bubble.right")
                }
                Button { openWindow(id: "health") } label: {
                    Label("健康日记", systemImage: "heart.text.square.fill")
                }
                Spacer()
                Link(destination: URL(string: "https://chatgpt.com/dots")!) {
                    Label("打开原生 Dot", systemImage: "arrow.up.right.square")
                }
                .help("浏览器登录与语音服务由 ChatGPT 提供。")
            }
        }
        .padding(22)
        .frame(width: 478)
        .onReceive(checkAccess) { _ in
            trusted = MacInput.isTrusted
            if !receiver.sessions.isEmpty { uptime = ProcessInfo.processInfo.systemUptime }
            if listening && ((!trusted && !receiver.diagnosticsOnly) || !MacInput.sessionIsActive) {
                receiver.stop()
            }
        }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.willSleepNotification)) { _ in stopIfNeeded() }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in stopIfNeeded() }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in stopIfNeeded() }
        .onDisappear { receiver.stop() }
    }

    @ViewBuilder private var intro: some View {
        switch receiver.phase {
        case .off:
            Image(systemName: "antenna.radiowaves.left.and.right").font(.largeTitle).foregroundStyle(.indigo)
            Text("连接 iPhone 和 Apple Watch").font(.title3.bold())
            note("先选「仅测连接」检查蓝牙。需要操作 Mac 时选「开始接收」。\n手机点「连接 Mac」，手表点「遥控」，再搜索这台 Mac。")
        case .starting:
            ProgressView().controlSize(.small)
            Text("正在准备蓝牙…").font(.headline)
            note("首次使用时请允许 TizzyQ Dot 使用蓝牙。")
        case let .unavailable(reason):
            Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(.orange)
            Text("暂时无法接收").font(.headline)
            note(reason)
        case .waiting, .confirm, .connected:
            Label(receiver.negotiating > 0 ? "正在交换配对信息…" : "正在等待附近的设备", systemImage: "dot.radiowaves.left.and.right")
                .foregroundStyle(.teal)
            Text(receiver.deviceName).font(.system(.title, design: .monospaced).bold())
            note("iPhone 点「连接 Mac」或手表点「遥控」，选择上方名称。\n若系统只显示附近的 Mac，请以两端的六位码为准。")
        }
    }

    private func sessionCard(_ item: RemoteSession) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(item.kind.title, systemImage: item.kind == .watch ? "applewatch" : (item.kind == .phone ? "iphone" : "antenna.radiowaves.left.and.right"))
                    .font(.headline)
                Spacer()
                if item.code == nil {
                    let seconds = max(0, Int(uptime - item.lastSeen))
                    Text(seconds >= 7 ? "等待心跳 · \(seconds) 秒" : "已连接")
                        .font(.callout).foregroundStyle(seconds >= 7 ? Color.orange : Color.teal)
                    Button("断开") { receiver.disconnect(item.id) }
                } else {
                    Button("拒绝") { receiver.disconnect(item.id) }
                    Button(receiver.diagnosticsOnly ? "允许测试" : "允许连接") { receiver.approve(item.id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!trusted && !receiver.diagnosticsOnly)
                }
            }
            if let code = item.code {
                Text(code).font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .tracking(4)
                    .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
                Text(receiver.diagnosticsOnly ? "核对两端数字，一致后再允许测试。" : "只允许自己发起且两端数字一致的遥控请求。")
                    .font(.callout)
            } else {
                Text("配对交换 \(item.handshakeMS) 毫秒 · " + activity(item))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .id(item.id)
    }

    private func activity(_ item: RemoteSession) -> String {
        if receiver.diagnosticsOnly { return "测试中，可在手机点「连接自检」" }
        if item.count == 0 { return "尚未接收遥控操作" }
        return "\(item.count) 次操作 · \(item.last)"
    }

    private var connectionHelp: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接帮助").font(.headline)
            Text("1. 打开 Mac、iPhone 或手表的蓝牙。检查「隐私与安全性 → 蓝牙」中的 TizzyQ Dot 权限。")
            Text("2. Mac 点「仅测连接」或「开始接收」。手机点「连接 Mac」，手表点「遥控」。保持应用在前台，选择这台 Mac。")
            Text("3. 设备类型由对端报告。即使是重连也要核对新的六位码。两个连接互相独立，允许遥控的两台设备都可以操作这台 Mac。")
            Text("4. 没有找到时，先在附近设备重新搜索，再在 Mac 停止并重启接收。若覆盖安装后遥控无效，请再次确认辅助功能权限。")
            Text("蓝牙握手用时不含搜索和手动确认。无需联网或开发者模式即可在已安装的应用中测试。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding().frame(width: 305)
    }

    private var status: (title: String, color: Color) {
        switch receiver.phase {
        case .off:         return ("未开启", .gray)
        case .starting:    return ("启动中", .blue)
        case .unavailable: return ("需检查", .orange)
        case .waiting:     return ("等待连接", .teal)
        case .confirm:     return ("待确认", .orange)
        case .connected:   return ("已连接 \(receiver.sessions.count) / 2", .green)
        }
    }

    private var listening: Bool {
        switch receiver.phase {
        case .off, .unavailable: return false
        default: return true
        }
    }

    private func stopIfNeeded() {
        if listening { receiver.stop() }
    }

    private func note(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary).lineSpacing(3)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}
