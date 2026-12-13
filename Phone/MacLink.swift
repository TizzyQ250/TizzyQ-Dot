import SwiftUI
import Foundation

/// CoreBluetooth connects directly. No Apple account, OpenAI key or Watch
/// session is needed for discovery, the signed self-test, or local controls.
@MainActor
struct PhoneMacPanel: View {
    @StateObject private var link = WatchLink()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var prior = CGSize.zero
    @State private var activeGesture = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    connection
                    if link.phase != .connected {
                        VStack(alignment: .leading, spacing: 9) {
                            Label("在 Mac 上开启接收", systemImage: "laptopcomputer")
                                .font(.headline)
                            Text("在 Mac 打开 TizzyQ Dot，点击「仅测连接」或「开始接收」。首次使用请在两端允许蓝牙。")
                            Text("两台设备靠近并保持解锁。找不到上次的 Mac 时会自动改为搜索。每次连接都要比对新的六位码。")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .scrollDisabled(activeGesture)
            .background(DotSky())
            .navigationTitle("连接 Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { link.stop(); dismiss() }
                }
            }
            .privacySensitive()
            .onDisappear { link.stop() }
            .onChange(of: phase) { _, value in
                if value == .background { link.stop() }
            }
            .onChange(of: link.phase) { _, _ in
                prior = .zero
                activeGesture = false
            }
        }
    }

    @ViewBuilder private var connection: some View {
        switch link.phase {
        case .idle, .failed:
            VStack(alignment: .leading, spacing: 14) {
                Label("蓝牙直连", systemImage: "dot.radiowaves.left.and.right").font(.title2.bold())
                if case .failed(let message) = link.phase {
                    Text(message).font(.callout).foregroundStyle(.orange)
                }
                Text("可以先检查来回通信，不会移动鼠标。以后再连接时只记住设备标识，仍需在 Mac 确认。")
                    .font(.callout)
                if link.lastMac != nil {
                    Button("重连上次的 Mac") { link.start(reconnect: true) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
                Button("搜索附近的 Mac") { link.start() }
                    .buttonStyle(.bordered).controlSize(.large)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding().modifier(DotGlass(radius: 22))
        case .scanning:
            HStack(spacing: 12) {
                ProgressView()
                Text(link.tryingLastMac ? "寻找上次的 Mac" : "正在搜索附近的 Mac").font(.headline)
            }
            ForEach(link.devices) { device in
                Button { link.connect(device) } label: {
                    HStack {
                        Image(systemName: device.id.uuidString == link.lastMac ? "star.fill" : "laptopcomputer")
                        Text(verbatim: device.name).font(.headline).lineLimit(2)
                        Spacer()
                        if let signal = device.signal {
                            Text("\(signal) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right")
                    }
                    .padding().modifier(DotGlass(radius: 18))
                }
                .buttonStyle(.plain)
            }
            cancel
        case .connecting:
            HStack {
                ProgressView().padding(.trailing, 8)
                Text("正在连接 \(link.peerName)…").font(.headline)
            }
            cancel
        case .confirm(let code):
            VStack(spacing: 12) {
                Text(verbatim: link.peerName).font(.headline)
                Text(verbatim: code)
                    .font(.system(size: 38, weight: .bold, design: .monospaced))
                    .tracking(4).lineLimit(1).minimumScaleFactor(0.65)
                    .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
                Text("只在两端数字一致时，才在 Mac 上允许此请求。")
                    .font(.callout).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding().modifier(DotGlass(radius: 22))
            cancel
        case .connected:
            VStack(alignment: .leading, spacing: 11) {
                Label(link.peerName, systemImage: "checkmark.circle.fill").font(.headline)
                if let ms = link.handshakeMS {
                    Text("建立蓝牙连接并交换密钥约 \(ms) 毫秒")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(link.canControl ? "已获准遥控。只有下方触控板和操作按钮会向 Mac 发送输入。" :
                     "已连通，暂未遥控。若 Mac 正在仅测连接，请先停止测试。允许辅助功能后，点「开始接收」重新配对。")
                    .font(.callout)
                HStack {
                    Button("连接自检") { link.checkLink() }.buttonStyle(.borderedProminent)
                        .disabled(link.testing)
                    Spacer()
                    Button("断开连接", role: .destructive) { link.stop() }.buttonStyle(.bordered)
                }
                .controlSize(.large)
                Text(link.testMessage.isEmpty ? "仅检查双向消息，不发送鼠标或键盘动作。" : link.testMessage)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding().modifier(DotGlass(radius: 22))
            if link.canControl {
                controls.disabled(link.testing)
            }
            Text("退出本页或切到后台将断开本机连接。已配对手表的独立连接不受影响。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var cancel: some View {
        Button("取消") { link.stop() }.buttonStyle(.bordered).controlSize(.large)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(.indigo.opacity(activeGesture ? 0.18 : 0.09))
                VStack(spacing: 8) {
                    Image(systemName: "hand.draw").font(.largeTitle)
                    Text("拖动以移动指针").font(.headline)
                    Text("单击请使用下方按钮").font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 172)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                activeGesture = true
                let x = value.translation.width - prior.width
                let y = value.translation.height - prior.height
                prior = value.translation
                let dx = Int16(clamping: Int((x * 2).rounded()))
                let dy = Int16(clamping: Int((y * 2).rounded()))
                if dx != 0 || dy != 0 { link.send(.move(dx, dy)) }
            }.onEnded { _ in
                prior = .zero
                activeGesture = false
            })
            .accessibilityLabel("Mac 触控板")
            HStack {
                control("单击", "cursorarrow.click", .click)
                control("右键", "computermouse", .rightClick)
            }
            HStack {
                control("上一页", "chevron.left", .previous)
                control("下一页", "chevron.right", .next)
            }
        }
    }

    private func control(_ title: String, _ symbol: String, _ command: PadCommand) -> some View {
        Button { link.send(command) } label: {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.bordered).controlSize(.large)
    }
}
