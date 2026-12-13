import AVFoundation
import Speech
import SwiftUI
import UIKit

/// Inspection is passive until an explicit test. Neither test uses a model or a network client.
@MainActor
struct VoiceCheck: View {
    @ObservedObject var bridge: PhoneBridge
    @StateObject private var speaker = PhoneSpeaker()
    @StateObject private var microphone = MicrophoneCheck()
    @State private var confirmMicrophone = false
    @State private var snapshot = Snapshot()
    @Environment(\.scenePhase) private var phase

    private struct Snapshot {
        let mic = AVAudioApplication.shared.recordPermission
        let speech = SFSpeechRecognizer.authorizationStatus()
        let offline = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?.supportsOnDeviceRecognition
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType
        let volume = AVAudioSession.sharedInstance().outputVolume

        var microphone: String {
            switch mic {
            case .granted: return "已允许"
            case .denied: return "未允许"
            case .undetermined: return "尚未申请"
            @unknown default: return "未知"
            }
        }

        var recognition: String {
            switch speech {
            case .authorized: return "已允许"
            case .denied: return "未允许"
            case .restricted: return "受系统限制"
            case .notDetermined: return "尚未申请"
            @unknown default: return "未知"
            }
        }

        var output: String {
            guard let port else { return "尚未选定" }
            switch port {
            case .builtInSpeaker: return "本机扬声器"
            case .builtInReceiver: return "本机听筒"
            case .headphones: return "有线耳机"
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE: return "蓝牙设备"
            case .usbAudio: return "USB 音频"
            case .airPlay: return "隔空播放"
            default: return "其他音频设备"
            }
        }

        var guidance: String {
            if mic == .denied { return "请在系统设置里允许麦克风。若看不到开关，请检查「隐私与安全性」。" }
            if mic == .undetermined { return "首次听写、实时通话或单独测试麦克风时会申请权限。" }
            if volume <= 0 { return "当前音量为零。请先调高媒体音量，再点「本机试音」。" }
            if speech == .denied || speech == .restricted {
                return "听写还需要语音识别权限，请检查「隐私与安全性」和屏幕使用时间。实时通话不需要此权限。"
            }
            return "通话时系统可能切换输出。若听不到声音，请结束其他通话，断开蓝牙后重试。"
        }
    }

    private var readingModel: String {
        if bridge.voice == "system" { return "系统声音" }
        return bridge.realtime ? bridge.liveModel : bridge.ttsModel
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("手机麦克风", value: snapshot.microphone)
                LabeledContent("语音识别", value: snapshot.recognition)
                LabeledContent("普通话听写", value: snapshot.offline.map { $0 ? "支持离线" : "需联网" } ?? "暂不可用")
                LabeledContent("声音输出", value: snapshot.output)
                LabeledContent("媒体音量", value: "\(Int((snapshot.volume * 100).rounded()))%")
                Text(snapshot.guidance).font(.footnote).foregroundStyle(.secondary)
                microphoneButton
                Button {
                    if speaker.current == nil {
                        speaker.play(id: UUID(), text: "你好，这里是本机试音。", bridge: bridge, localTest: true)
                    } else { speaker.stop() }
                } label: {
                    Label(speaker.current == nil ? "本机试音" : "停止试音",
                          systemImage: speaker.current == nil ? "speaker.wave.2.fill" : "stop.fill")
                }
                .disabled(bridge.anyWatchCall || phase != .active || microphone.checking)
            } header: {
                Text("本机音频")
            } footer: {
                Text("麦克风测试需单独确认，只在本机检查音频，不保存、不上传。试音使用系统声音。")
            }
            Section {
                LabeledContent("OpenAI 密钥", value: bridge.hasKey ? "已保存" : "未填写")
                LabeledContent("通话模型", value: bridge.liveModel)
                LabeledContent("朗读模型", value: readingModel)
                LabeledContent("Apple Watch", value: bridge.watchStatus)
            } header: {
                Text("已保存的设置")
            } footer: {
                Text("这里仅显示本机配置。返回「模型和声音」可核对模型目录，或测试通话连接。")
            }
            Section {
                Button("重新检查") { snapshot = Snapshot() }
                Button("打开系统设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    stopTests()
                    UIApplication.shared.open(url)
                }
            }
        }
        .navigationTitle("语音自检")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { snapshot = Snapshot() }
        .onChange(of: phase) { _, state in
            if state == .active { snapshot = Snapshot(); return }
            speaker.stop()
            // A first-use permission prompt is transiently inactive. The audio
            // engine still waits for the foreground and never runs in background.
            if state == .background || AVAudioApplication.shared.recordPermission != .undetermined {
                microphone.cancel()
            }
        }
        .onChange(of: bridge.anyWatchCall) { _, calling in if calling { stopTests() } }
        .onChange(of: microphone.checking) { _, checking in if !checking { snapshot = Snapshot() } }
        .onChange(of: speaker.loading) { _, loading in if !loading { snapshot = Snapshot() } }
        .onDisappear { stopTests() }
        .alert("试音未完成", isPresented: $speaker.showError) {
            Button("好", role: .cancel) {}
        } message: { Text(speaker.errorMessage) }
    }
    private func stopTests() {
        confirmMicrophone = false
        microphone.cancel()
        speaker.stop()
    }

    @ViewBuilder private var microphoneButton: some View {
        Button {
            if microphone.checking { microphone.cancel() } else { confirmMicrophone = true }
        } label: {
            Label(microphone.checking ? "停止检测" : "本机测麦克风",
                  systemImage: microphone.checking ? "stop.fill" : "mic")
        }
        .disabled(bridge.anyWatchCall || phase != .active || speaker.current != nil)
        .alert("要临时开启麦克风吗？", isPresented: $confirmMicrophone) {
            Button("取消", role: .cancel) {}
            Button("开始本机检测") {
                guard phase == .active, !bridge.anyWatchCall, speaker.current == nil else { return }
                microphone.start()
            }
        } message: {
            Text("仅检查本机能否收到首个音频包，收到就关闭。无需说话，不保存、不上传，也不会连接模型。")
        }
        if !microphone.message.isEmpty {
            Text(microphone.message).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// A fresh graph per test prevents a delayed permission callback from touching
/// another call. No microphone handler or network client is attached.
@MainActor
private final class MicrophoneCheck: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var message = ""
    private var stream: LiveAudio?
    private var worker: Task<Void, Never>?

    func start() {
        guard !checking else { return }
        guard !PhoneSpeaker.hasActiveOutput, !LiveAudio.occupied,
              !AVAudioSession.sharedInstance().isOtherAudioPlaying else {
            message = "音频正在使用中，请结束通话或播放后再测。"
            return
        }
        let probe = LiveAudio()
        stream = probe
        checking = true
        message = "正在检查麦克风，请保持在前台…"
        probe.onFailure = { [weak self, weak probe] issue in
            guard let probe, self?.stream === probe else { return }
            self?.finish(issue)
        }
        worker = Task { @MainActor [weak self] in
            guard self?.stream === probe else { return }
            guard !PhoneSpeaker.hasActiveOutput else {
                self?.finish("请先结束播放再测。")
                return
            }
            do {
                try await probe.start(localProbe: true)
                guard self?.stream === probe else { return }
                self?.finish("已收到麦克风音频，麦克风已关闭。静音也能通过，此项不检查音质。")
            } catch {
                guard self?.stream === probe else { return }
                self?.finish(AssistantIssue.userMessage(error))
            }
        }
    }

    func cancel() {
        if checking { finish("已取消本机检测。") }
    }

    private func finish(_ note: String) {
        worker?.cancel()
        worker = nil
        stream?.onFailure = nil
        stream?.stop()
        stream = nil
        message = note
        checking = false
    }

    deinit { worker?.cancel() }
}
