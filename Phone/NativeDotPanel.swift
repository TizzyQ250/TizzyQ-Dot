import SwiftUI
import MessageUI
import UIKit
import Security
import UniformTypeIdentifiers

// Only the explicitly saved destination goes into the local keychain.
// This is a separate item from both the ChatGPT bookmark and OpenAI API key.
private enum DotRecipient {
    struct Issue: LocalizedError {
        var errorDescription: String? { "无法访问已存的 Dot 地址，请先解锁手机。也可以移除本机记录后再试。" }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: "Dotmail.Recipient",
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "TizzyQDot") + ".dotmail",
         kSecAttrSynchronizable as String: false]
    }

    static func load() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              let valid = DotMail.address(value) else { throw Issue() }
        return valid
    }

    static func save(_ value: String) throws {
        guard let valid = DotMail.address(value) else { throw Issue() }
        let update: [String: Any] = [
            kSecValueData as String: Data(valid.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(update) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Issue() }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Issue() }
    }
}

/// UIKit's composer is the only mail interface. It requires the user to choose
/// the sender, review the recipients and tap Send. No inbox access or retries.
@MainActor
private struct DotComposer: UIViewControllerRepresentable {
    let draft: DotMail.Draft
    let finished: (MFMailComposeResult) -> Void

    @MainActor
    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let finish: (MFMailComposeResult) -> Void
        init(_ finish: @escaping (MFMailComposeResult) -> Void) { self.finish = finish }
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            finish(error == nil ? result : .failed)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finished) }
    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients([draft.recipient])
        controller.setCcRecipients([])
        controller.setBccRecipients([])
        controller.setSubject("给 Dot 的任务")
        controller.setMessageBody(draft.body, isHTML: false)
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {
        // Never replace edits made in the system composer with a new Watch task.
    }
}

/// Direct route shared with the existing ProjectPanel card. The native
/// ChatGPT workflow requires no OpenAI API configuration in this app.
@MainActor
struct NativeDotSheet: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    var body: some View {
        NavigationStack {
            ScrollView {
                NativeDotPanel(bridge: bridge)
                    .padding()
                    .opacity(scene == .active ? 1 : 0)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DotSky())
            .navigationTitle("原生 Dot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

@MainActor
struct NativeDotPanel: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.scenePhase) private var phase
    @State private var expanded = false
    @State private var loaded = false
    @State private var recipient = ""
    @State private var remembered: String?
    @State private var vaultIssue = ""
    @State private var text = ""
    @State private var adopted = ""
    @State private var mail: DotMail.Draft?
    @State private var status = ""
    @State private var discard = false
    @FocusState private var editing: Field?
    private enum Field { case task, email }

    private var address: String? { DotMail.address(recipient) }
    private var taskText: String? { DotMail.task(text) }
    private var pending: Bool { !bridge.dotDraft.isEmpty }
    private var reviewing: Bool { pending && adopted == bridge.dotDraft }
    private var canMail: Bool { MFMailComposeViewController.canSendMail() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("在 ChatGPT 和 Dot 通话", systemImage: "phone.bubble.fill").font(.headline)
            Text("在 iPhone 的 ChatGPT 官方 App 点「Dot」，或打开侧边栏的「Dots」。进入你的 Dot 对话，点电话图标即可使用原生语音。也可以粘贴任务后手动发送。")
                .font(.callout)
            Text("此入口无需 API 密钥，原生通话由 ChatGPT 提供。手机网页版不支持 Dot。电脑可访问 chatgpt.com/dots。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("用原生 Dot 收发消息") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("如果你的 Dot 资料里已有 Texting，可按官方指引验证本人号码后，通过 iMessage 或 RCS 发消息。普通短信和直接拨号不支持。")
                    Text("此功能仅向部分地区和账号开放。服务经过第三方处理，并非端到端加密。")
                    Link("查看官方支持范围", destination: URL(string: "https://help.openai.com/en/articles/20001530-getting-started-with-your-dot")!)
                }
                .font(.footnote)
                .padding(.top, 6)
            }.font(.subheadline.bold())
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 14) {
                    taskEditor
                    destination
                    delivery
                    instructions
                }
                .padding(.top, 10)
            } label: {
                Label(pending ? "核对暂存的 Dot 任务" : "起草任务 · 复制或写邮件", systemImage: "envelope")
                    .font(.subheadline.bold())
            }
        }
        .padding(16)
        .modifier(DotGlass(radius: 24))
        .privacySensitive()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            do {
                remembered = try DotRecipient.load()
                recipient = remembered ?? ""
            } catch { vaultIssue = error.localizedDescription }
            receive()
        }
        .onChange(of: bridge.dotDraft) { _, _ in receive() }
        .onChange(of: expanded) { _, open in if !open { editing = nil } }
        .sheet(item: $mail) { draft in
            if MFMailComposeViewController.canSendMail() {
                DotComposer(draft: draft) { result in finish(result, draft: draft) }
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 18) {
                    Text("当前无法打开系统邮件。请返回并复制任务，手动粘贴给你的 Dot。")
                    Button("返回") { mail = nil }
                }.padding()
            }
        }
        .confirmationDialog("清除本机暂存的 Dot 任务？", isPresented: $discard, titleVisibility: .visible) {
            Button("清除 Dot 任务", role: .destructive) {
                if reviewing { text = ""; adopted = "" }
                bridge.clearDotDraft()
                status = "已清除本机暂存的 Dot 任务。"
            }
        } message: {
            Text("如果正在编辑该任务，修改也会清空。不会撤回已交给邮件 App 的内容。")
        }
    }

    private var taskEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            if pending {
                Label(reviewing ? "已暂存到本机 · 没有自动发送" : "另有一条本机任务待核对", systemImage: "doc.text")
                    .font(.subheadline.weight(.medium))
                if !reviewing {
                    Text("当前输入不会被覆盖。处理完后，请清空输入框再载入暂存任务。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("载入暂存任务") { receive() }.disabled(!text.isEmpty)
                }
                Button("移除暂存任务", role: .destructive) { discard = true }.font(.footnote)
            }
            TextField("写下想交给 Dot 的任务", text: $text, axis: .vertical)
                .lineLimit(3...12).textFieldStyle(.roundedBorder).focused($editing, equals: .task)
            HStack {
                Button("复制任务") {
                    if let taskText { copy(taskText, name: "任务") }
                }.disabled(taskText == nil)
                Spacer()
                Text("\(text.count) / 600").monospacedDigit()
                    .foregroundStyle(!text.isEmpty && taskText == nil ? Color.red : Color.secondary)
                if editing != nil { Button("收起键盘") { editing = nil } }
            }.font(.footnote)
            if !text.isEmpty && taskText == nil {
                Text("请写下 1 至 600 字的任务，去掉无效字符或过长的组合符号。")
                    .font(.footnote).foregroundStyle(.red)
            }
            if !pending && taskText != nil {
                Button("在本机暂存任务") { stage() }
                    .font(.footnote.weight(.semibold))
            }
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.primary) }
            Text("关闭页面会丢弃本页的修改。暂存的原始任务会保留到清除或进程结束。请核对文字，再复制到 ChatGPT 或在邮件中发送。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("你的 Dot 收件地址").font(.subheadline.bold())
            TextField("从 Dot 个人资料复制地址", text: $recipient)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($editing, equals: .email)
            if !recipient.isEmpty && address == nil {
                Text("仅支持单个 @dotmail.com 地址或 @工作区.dotmail.com 地址。请粘贴完整地址，去掉姓名和空格。")
                    .font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button(remembered == nil ? "在本机记住地址" : "更新已存地址") {
                    guard let address else { return }
                    do {
                        try DotRecipient.save(address)
                        remembered = address
                        vaultIssue = ""
                        status = "地址已存入本机钥匙串。"
                    } catch { vaultIssue = error.localizedDescription }
                }
                .disabled(address == nil || address == remembered)
                Spacer()
                if remembered != nil || !vaultIssue.isEmpty {
                    Button("删除记录", role: .destructive) {
                        do {
                            try DotRecipient.clear()
                            if recipient == remembered { recipient = "" }
                            remembered = nil
                            vaultIssue = ""
                            status = "本机已存地址已移除。"
                        } catch { vaultIssue = error.localizedDescription }
                    }
                }
            }.font(.footnote)
            if !vaultIssue.isEmpty { Text(vaultIssue).font(.footnote).foregroundStyle(.red) }
        }
    }

    private var delivery: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("发件人必须是拥有该 Dot 的 ChatGPT 账号邮箱，别名可能无效。请核对收件地址，仅发给自己的 Dot。添加其他收件人或抄送后，Dot 可能直接回复所有人。")
                .font(.footnote)
            if canMail {
                Button {
                    editing = nil
                    guard phase == .active, mail == nil, MFMailComposeViewController.canSendMail(),
                          let draft = DotMail.Draft(recipient: recipient, task: text) else { return }
                    status = ""
                    mail = draft
                } label: {
                    Label("在邮件中核对草稿", systemImage: "envelope.open")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .disabled(address == nil || taskText == nil || mail != nil)
            } else {
                Text("系统邮件尚未就绪。可用「复制任务」粘贴到 ChatGPT 的 Dot 对话，或在其他邮件 App 手动起草。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("复制收件地址") {
                    if let address { copy(address, name: "收件地址") }
                }.disabled(address == nil)
            }
            Text("仅预填任务文字和一个收件人。不会自动发送、读取收件箱或附上健康数据与项目。打开草稿后，邮件 App 可能保存或同步内容。发给 Dot 的消息受 ChatGPT 的记忆和数据设置影响。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var instructions: some View {
        DisclosureGroup("如何开通 Dot 邮箱") {
            VStack(alignment: .leading, spacing: 9) {
                Text("请在 ChatGPT 中让个人 Dot 设置邮箱，再从它的资料 → Customize → Contact info 复制地址。地址格式检查无法确认归属。")
                Text("Dot 邮箱目前面向 Pro 和符合条件的 Business 账号。Plus 需等待开放，Enterprise 需管理员启用。团队 Dot 和仅在电脑本地运行的 Dot 不支持。")
                Text("把 Dot 地址手动存入通讯录后，也能在 Apple Watch 自带「邮件」里选择所属账号，新建邮件给它。")
                Link("OpenAI 的 Dot 设置说明", destination: URL(string: "https://help.openai.com/en/articles/20001530-getting-started-with-your-dot")!)
                Link("OpenAI 的 Dot 邮箱说明", destination: URL(string: "https://help.openai.com/en/articles/20001732-set-up-and-use-your-dots-email")!)
            }
            .font(.footnote)
            .padding(.top, 8)
        }.font(.subheadline)
    }

    private func stage() {
        guard !pending, phase == .active, mail == nil, let taskText else { return }
        editing = nil
        do {
            _ = try bridge.prepareDotDraft(taskText)
            adopted = bridge.dotDraft
            status = "已暂存，尚未发送。"
        } catch {
            status = AssistantIssue.userMessage(error)
        }
    }

    private func receive() {
        guard pending else {
            if !adopted.isEmpty { text = ""; adopted = "" }
            return
        }
        expanded = true
        guard text.isEmpty, mail == nil, let body = DotMail.task(bridge.dotDraft) else { return }
        adopted = bridge.dotDraft
        text = body
        status = ""
    }

    private func copy(_ value: String, name: String) {
        editing = nil
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        status = "\(name)已复制到本机，有效期 2 分钟。请自行粘贴，尚未发送。"
    }

    private func finish(_ result: MFMailComposeResult, draft: DotMail.Draft) {
        guard mail?.id == draft.id else { return }
        mail = nil
        switch result {
        case .cancelled: status = "已取消邮件，尚未发送。"
        case .failed: status = "邮件 App 报告发送失败。请先检查发件箱，再决定是否重试。"
        case .saved: status = "邮件 App 已保存草稿，尚未发送。"
        case .sent:
            status = "邮件 App 已接收发送请求。请在 ChatGPT 向 Dot 确认是否收到。"
            if reviewing { bridge.clearDotDraft() }
            if taskText == draft.body { text = ""; adopted = "" }
        @unknown default: status = "请在邮件 App 核对发送结果。"
        }
    }
}
