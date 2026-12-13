import AppKit
import Combine
import SwiftUI

/// Only this window owns the API key. No credentials, prompts or answers
/// travel through the LAN controller, HealthDesk or the web login.
@MainActor
private final class MacChatSession: ObservableObject {
    @Published var key = ""
    @Published var model = PromptRules.standardModel
    @Published var history = ConversationHistory()
    @Published var draft = ""
    @Published private(set) var active = UUID()
    @Published private(set) var turns: [ChatTurn] = []
    @Published private(set) var pending: String?
    @Published private(set) var issue = ""
    private var request: Task<Void, Never>?
    private var generation = UUID()
    private var temporary = false

    var current: ConversationRecord? { history.item(active) }
    var busy: Bool { pending != nil }
    var validKey: Bool {
        key.hasPrefix("sk-") && !key.lowercased().hasPrefix("sk-ant-") &&
        (16...1024).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains(Int($0)) }
    }
    var canSend: Bool {
        !busy && validKey && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func saves(_ enabled: Bool) -> Bool { enabled && !temporary && (current?.isStored ?? true) }

    func load() {
        do { try history.load(); issue = "" }
        catch { issue = error.localizedDescription }
    }

    func select(_ item: ConversationRecord?, saving: Bool) {
        guard !busy, item?.id != active else { return }
        history.draft(draft, id: active, model: model, save: saves(saving))
        if !draft.isEmpty && current?.draft != draft {
            issue = "暂时无法保留草稿。请先复制文字或整理历史。"
            return
        }
        show(item)
    }

    private func show(_ item: ConversationRecord?) {
        active = item?.id ?? UUID()
        draft = item?.draft ?? ""
        turns = item?.turns ?? []
        temporary = item?.isStored == false
        issue = ""
    }

    func send(saving: Bool) {
        guard canSend else { return }
        let question: String
        do { question = try PromptRules.question(draft) }
        catch { issue = error.localizedDescription; return }
        guard !PromptRules.isWeb(question) else {
            issue = "这里是普通对话。联网搜索请打开 ChatGPT 网页或 iPhone 的「联网查」。"
            return
        }
        guard !question.contains(key), ConversationHistory.clean(question) else {
            issue = "请先移除提问中的密钥或登录凭据。"
            return
        }
        let token = UUID()
        generation = token
        let save = saves(saving)
        let previous = turns
        let selected = model
        let cloud = PhoneCloud(key: key, model: selected)
        issue = ""
        pending = question
        draft = ""
        request = Task { [weak self] in
            do {
                let reply = try await cloud.ask(question, history: previous)
                guard !Task.isCancelled, let self, generation == token else { return }
                pending = nil
                request = nil
                guard !reply.answer.contains(key), ConversationHistory.clean(reply.answer) else {
                    draft = question
                    issue = "回复疑似包含密钥，已丢弃。"
                    return
                }
                turns = Array((previous + [reply]).suffix(32))
                if !save {
                    temporary = true
                    if let current, current.isStored, !current.turns.isEmpty {
                        history.draft("", id: active, model: selected, save: false)
                        active = UUID()
                    }
                }
                do { try history.record(id: active, model: selected, turns: turns, save: save) }
                catch { issue = "本轮只在当前窗口显示。\(error.localizedDescription)" }
            } catch {
                guard !Task.isCancelled, let self, generation == token else { return }
                pending = nil
                request = nil
                draft = question
                issue = AssistantIssue.userMessage(error).replacingOccurrences(of: "iPhone", with: "Mac")
            }
        }
    }

    func stop() {
        generation = UUID()
        request?.cancel()
        request = nil
        if let pending { draft = pending }
        pending = nil
    }

    func rename(_ id: UUID, to name: String) {
        guard !busy else { return }
        do { try history.rename(id, to: name); issue = "" }
        catch { issue = error.localizedDescription }
    }

    func erase(_ id: UUID?) {
        guard !busy else { return }
        do {
            if let id { try history.delete(id) }
            else { try history.clear() }
            if id == nil || id == active { show(nil) }
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func close() {
        stop()
        key = ""
        history.clearTemporary()
        show(nil)
    }
}

@MainActor
struct MacConversations: View {
    @StateObject private var chat = MacChatSession()
    @AppStorage("dotMacStoreChats") private var saving = true
    @State private var query = ""
    @State private var web = false
    @State private var target: UUID?
    @State private var title = ""
    @State private var rename = false
    @State private var deleting = false
    private let workspace = NSWorkspace.shared.notificationCenter

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 202, idealWidth: 230, maxWidth: 312)
                .background(.regularMaterial)
            VStack(spacing: 12) {
                header
                Divider()
                transcript
                composer
            }
            .padding(18)
            .frame(minWidth: 432)
        }
        .frame(minHeight: 500)
        .privacySensitive()
        .onAppear { chat.load() }
        .onDisappear { clearWindow() }
        .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in clearWindow() }
        .onReceive(workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in clearWindow() }
        .sheet(isPresented: $web) { ChatGPTWebPanel() }
        .alert("修改对话名称", isPresented: $rename) {
            TextField("标题", text: $title)
            Button("保存") { if let target { chat.rename(target, to: title) }; title = "" }
            Button("取消", role: .cancel) { title = "" }
        }
        .alert(target == nil ? "删除 Mac 上的全部对话？" : "删除这段对话？", isPresented: $deleting) {
            Button("删除", role: .destructive) { chat.erase(target) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选中的对话和草稿会一并删除，不影响 iPhone 或 ChatGPT 网页。")
        }
    }

    private func clearWindow() {
        chat.close()
        query = ""
        title = ""
        target = nil
        rename = false
        deleting = false
        web = false
    }

    private var sidebar: some View {
        let items = chat.history.matching(query)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("对话历史").font(.headline)
                Spacer()
                Button("ChatGPT 网页") { web = true }
            }
            Button {
                chat.select(nil, saving: saving)
                query = ""
            } label: {
                Label("新对话", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("n", modifiers: [.command, .shift])
            TextField("搜索标题或消息", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !chat.history.loaded {
                        Button("重新读取历史") { chat.load() }
                    } else if items.isEmpty {
                        Text(query.isEmpty ? "对话会在收到回复后出现在这里。" : "没有找到匹配的对话。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in historyRow(item) }
                }
            }
            Divider()
            Toggle("在此 Mac 保存", isOn: $saving).toggleStyle(.switch)
            Text(saving ? "仅保留最近 32 轮。临时对话和草稿在关窗时清空。"
                        : "临时对话仅在窗口内保留。之前保存的对话仍在本机。")
                .font(.caption).foregroundStyle(.secondary)
            Button("删除全部历史", role: .destructive) {
                target = nil
                deleting = true
            }
            .disabled(chat.history.loaded && chat.history.items.isEmpty)
        }
        .padding(14).disabled(chat.busy)
    }

    private func historyRow(_ item: ConversationRecord) -> some View {
        HStack(spacing: 4) {
            Button {
                chat.select(item, saving: saving)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.title).font(.body.weight(.medium)).lineLimit(2)
                    HStack(spacing: 5) {
                        Text(item.updated, format: .dateTime.month().day())
                        Text("\(item.turns.count) 轮")
                        if !item.draft.isEmpty { Text("草稿").foregroundStyle(.orange) }
                        if !item.isStored { Text("临时") }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("重命名") { target = item.id; title = item.title; rename = true }
                Button("删除", role: .destructive) { target = item.id; deleting = true }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("对话操作")
        }
        .padding(9)
        .background(chat.active == item.id ? Color.indigo.opacity(0.17) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Companion(mood: chat.busy ? .focus : .wave, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: chat.current?.title ?? "TizzyQ Dot").font(.title3.bold()).lineLimit(1)
                    Label(chat.saves(saving) ? "本机对话" : "临时对话 · 关窗清空",
                          systemImage: chat.saves(saving) ? "internaldrive" : "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("模型", selection: $chat.model) {
                    ForEach(ModelCatalog.presets, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 155)
            }
            HStack {
                SecureField("OpenAI API 密钥 · 关闭窗口后清空", text: $chat.key)
                    .textFieldStyle(.roundedBorder).privacySensitive()
                Button("清除密钥") { chat.key = "" }.disabled(chat.key.isEmpty)
            }
            if !chat.key.isEmpty && !chat.validKey {
                Text("请检查 OpenAI API 密钥。").font(.caption).foregroundStyle(.red)
            }
            Text("发送时会将问题和当前对话的近期内容交给 OpenAI。API 单独计费，与网页登录相互独立。")
                .font(.caption).foregroundStyle(.secondary)
            if let item = chat.current, item.model != chat.model {
                Text("上次使用 \(item.model)，继续发送将改用 \(chat.model)。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(chat.busy)
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if chat.turns.isEmpty && !chat.busy {
                        VStack(spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle).foregroundStyle(.indigo)
                            Text("聊点什么？").font(.title2.bold())
                            Text("从左侧选一段对话继续，或在下方输入新问题。").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 32)
                    }
                    ForEach(chat.turns) { item in
                        message(item.question, user: true)
                        message(item.answer, user: false)
                    }
                    if let pending = chat.pending {
                        message(pending, user: true)
                        HStack { ProgressView().controlSize(.small); Text("思考中…") }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
            .onChange(of: chat.turns.last?.id) { _ in reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.pending) { _ in reader.scrollTo("end", anchor: .bottom) }
        }
    }

    private func message(_ value: String, user: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(user ? "我" : "TizzyQ").font(.caption.bold()).foregroundStyle(.secondary)
                Button {
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    clipboard.setString(value, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).help("复制").accessibilityLabel("复制消息")
            }
            Text(verbatim: value).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(user ? Color.indigo.opacity(0.13) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chat.issue.isEmpty { Text(verbatim: chat.issue).font(.callout).foregroundStyle(.orange) }
            HStack(alignment: .bottom) {
                TextField("打字问 TizzyQ…", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5).disabled(chat.busy)
                if chat.busy {
                    Button("停止") { chat.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("发送") { chat.send(saving: saving) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent).disabled(!chat.canSend)
                }
            }
            Text("⌘ ↩ 发送 · 每次最多 600 字").font(.caption).foregroundStyle(.secondary)
        }
    }
}
