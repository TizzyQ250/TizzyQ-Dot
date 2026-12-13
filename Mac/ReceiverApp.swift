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
    private let workspaceEvents = NSWorkspace.shared.notificationCenter
    private let checkAccess = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "applewatch")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: [.purple, .indigo],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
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
            }

            VStack(spacing: 10) {
                details
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 180)
            .padding(.vertical, 12)
            .background(LinearGradient(colors: [.purple.opacity(0.09), .indigo.opacity(0.05)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 14))

            HStack(spacing: 10) {
                Button {
                    openWindow(id: "health")
                } label: {
                    Label("健康日记", systemImage: "heart.text.square.fill")
                }
                .tint(.pink)
                .buttonStyle(.bordered)
                Spacer()
                Link(destination: URL(string: "https://chatgpt.com/dots")!) {
                    Label("打开原生 Dot", systemImage: "arrow.up.right.square")
                }
                .help("用浏览器打开 ChatGPT 的 Dots 页面，登录与语音服务由 ChatGPT 提供。")
            }

            HStack(spacing: 8) {
                Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(trusted ? Color.green : Color.orange)
                Text(trusted ? "已允许辅助功能" : "请在「辅助功能」中允许 TizzyQ Dot")
                    .font(.callout)
                Spacer()
                if !trusted {
                    Button("打开设置…") { MacInput.requestAccess() }
                }
            }
            .frame(minHeight: 24)

            HStack(spacing: 12) {
                controls
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(22)
        .frame(width: 432)
        .onReceive(checkAccess) { _ in
            trusted = MacInput.isTrusted
            if listening && (!trusted || !MacInput.sessionIsActive) {
                receiver.stop()
            }
        }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.willSleepNotification)) { _ in stopIfNeeded() }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in stopIfNeeded() }
        .onReceive(workspaceEvents.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in stopIfNeeded() }
        .onDisappear { receiver.stop() }
    }

    @ViewBuilder private var details: some View {
        switch receiver.phase {
        case .off:
            Companion(mood: .wave, size: 76)
            Text("用手表控制这台 Mac").font(.title3.bold())
            note("开启接收后，在 Apple Watch 上选择这台 Mac。\n需要你核对配对码并允许连接。")
        case .starting:
            Companion(mood: .idle, size: 76)
            Text("正在准备蓝牙…").font(.headline)
            note("首次使用时，请允许 TizzyQ Dot 使用蓝牙。")
        case let .unavailable(reason):
            Companion(mood: .sad, size: 76)
            Text("暂时无法接收").font(.headline)
            note(reason)
        case .waiting:
            Companion(mood: .search, size: 76)
            Text(receiver.deviceName).font(.system(.title, design: .monospaced).bold())
            note("打开手表上的 TizzyQ Dot，选择上方名称。\n请保持两台设备蓝牙开启并靠近。")
        case let .confirm(code):
            Companion(mood: .focus, size: 60)
            Text(code).font(.system(size: 42, weight: .semibold, design: .monospaced))
                .tracking(4)
                .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
            note("请核对手表上的配对码，数字一致时再允许连接。\n如果不是你发起的请求，请拒绝。")
        case .connected:
            Companion(mood: .happy, size: 76)
            Text(receiver.lastCommand.isEmpty ? "可以使用手表了" : receiver.lastCommand)
                .font(.title3.bold())
            Text("已接收 \(receiver.actionCount) 次操作")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            note("请切换到要控制的窗口。关闭本窗口即可停止接收。")
        }
    }

    @ViewBuilder private var controls: some View {
        switch receiver.phase {
        case .off, .unavailable:
            Button("开始接收") { receiver.start() }
                .buttonStyle(.borderedProminent)
                .disabled(!trusted)
        case .starting, .waiting:
            Button("停止接收") { receiver.stop() }
        case .confirm:
            Button("停止接收") { receiver.stop() }
            Spacer()
            Button("拒绝") { receiver.reject() }
            Button("允许连接") { receiver.approve() }
                .buttonStyle(.borderedProminent)
                .disabled(!trusted)
        case .connected:
            Button("断开连接") { receiver.disconnect() }
            Button("停止接收") { receiver.stop() }
                .buttonStyle(.borderedProminent)
        }
    }

    private var status: (title: String, color: Color) {
        switch receiver.phase {
        case .off:         return ("未开启", .gray)
        case .starting:    return ("启动中", .blue)
        case .unavailable: return ("需检查", .orange)
        case .waiting:     return ("等待连接", .teal)
        case .confirm:     return ("待确认", .orange)
        case .connected:   return ("已连接", .green)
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
    }

}
