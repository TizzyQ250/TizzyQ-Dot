import SwiftUI

/// The leading drawer is a local browser. Opening a row never calls a model.
@MainActor
struct ConversationShelf: View {
    @Binding var history: ConversationHistory
    @Binding var saving: Bool
    let activeID: UUID
    let model: String
    let projectActive: Bool
    let canClear: Bool
    let open: (ConversationRecord?) -> Void
    let deletedCurrent: () -> Void
    let clearWindow: () -> Void
    let close: () -> Void

    @FocusState private var filtering: Bool
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var showNameEditor = false
    @State private var webPanel = false
    @State private var query = ""
    @State private var name = ""
    @State private var editing: UUID?
    @State private var action: Action?
    @State private var issue: String?

    private enum Action: Identifiable {
        case resume(ConversationRecord), remove(ConversationRecord), clearAll
        var id: String {
            switch self {
            case .resume(let item): return "open-" + item.id.uuidString
            case .remove(let item): return "delete-" + item.id.uuidString
            case .clearAll: return "clear"
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("对话历史").font(.title2.bold())
                Spacer()
                Button("关闭", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly).font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal)
            if !filtering && verticalSize != .compact { quickActions }
            searchField
            rows
            if !filtering && verticalSize != .compact { settings }
        }
        .padding(.vertical, 8)
        .background(DotSky())
        .privacySensitive()
        .accessibilityAction(.escape) { close() }
        .sheet(isPresented: $webPanel) { ChatGPTWebPanel() }
        .alert("修改对话名称", isPresented: $showNameEditor) {
            TextField("标题", text: $name)
            Button("保存") {
                if let editing {
                    do { try history.rename(editing, to: name) }
                    catch { issue = error.localizedDescription }
                }
                editing = nil
                name = ""
            }
            Button("取消", role: .cancel) { editing = nil; name = "" }
        }
        .alert(item: $action) { choice in confirmation(choice) }
        .alert("历史记录", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(issue ?? "") }
    }

    private var quickActions: some View {
        VStack(spacing: 12) {
            Button { webPanel = true } label: {
                HStack {
                    Label("ChatGPT 网页", systemImage: "safari")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal)
            Button { open(nil) } label: {
                Label("新对话", systemImage: "square.and.pencil")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal)
            .disabled(projectActive || !history.loaded)
            if projectActive {
                Text("当前使用项目摘录。先在「项目」中关闭摘录，才能切换普通对话。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索标题或消息", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($filtering)
                .submitLabel(.search)
                .onSubmit { filtering = false }
            if !query.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private var rows: some View {
        let matches = history.matching(query)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if !filtering && verticalSize == .compact { quickActions }
                if !history.loaded {
                    Text("历史暂不可用。解锁手机后再试。")
                    Button("重新读取") {
                        do { try history.load() }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(.bordered)
                } else if matches.isEmpty {
                    Label(query.isEmpty ? "还没有普通对话" : "未找到匹配的对话",
                          systemImage: query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                    if query.isEmpty {
                        Text("从这个版本开始记录。之前没有保存的对话无法还原。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                ForEach(matches) { item in row(item) }
                if !filtering && verticalSize == .compact { settings }
            }
            .padding(.horizontal, 12)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func row(_ item: ConversationRecord) -> some View {
        HStack(spacing: 4) {
            Button {
                if item.model == model { open(item) }
                else { action = .resume(item) }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if item.id == activeID {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.indigo)
                                .accessibilityLabel("当前对话")
                        }
                        Text(verbatim: item.title).font(.body.weight(.medium)).lineLimit(2)
                    }
                    Text(verbatim: item.model).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(item.updated, format: .dateTime.month().day())
                        Text("\(item.turns.count) 轮")
                        if !item.draft.isEmpty { Text("草稿").foregroundStyle(.orange) }
                        if !item.isStored { Text("临时") }
                    }.font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(projectActive)
            Menu {
                Button("重命名", systemImage: "pencil") { name = item.title; editing = item.id; showNameEditor = true }
                Button("删除", systemImage: "trash", role: .destructive) { action = .remove(item) }
            } label: {
                Label("对话操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
        .padding(.leading, 12).padding(.vertical, 10)
        .background(item.id == activeID ? Color.indigo.opacity(0.13) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle("在此 iPhone 保存", isOn: $saving)
                .font(.subheadline.weight(.medium)).tint(.indigo)
            Text(saving
                 ? "只保留普通对话，每段最多 32 轮。草稿和临时对话仅在内存中。选中后，下次提问会携带该对话的近期内容。"
                 : "新消息仅留在内存，已有文件保留。重新开启后请新建对话，以免把临时内容存入历史。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("清空当前窗口", action: clearWindow).disabled(!canClear)
                Spacer()
                Button("删除全部历史", role: .destructive) { action = .clearAll }
                    .disabled(history.loaded && history.items.isEmpty)
            }
            .font(.footnote).frame(minHeight: 38)
        }
        .padding(.horizontal)
    }

    private func confirmation(_ choice: Action) -> Alert {
        switch choice {
        case .resume(let item):
            return Alert(title: Text("使用当前模型继续？"),
                         message: Text("这段对话使用 \(item.model)。选择后只在本机查看，再次发送时会把本段近期内容交给当前的 \(model)。"),
                         primaryButton: .default(Text("打开")) { open(item) },
                         secondaryButton: .cancel(Text("取消")))
        case .remove(let item):
            return Alert(title: Text("删除这段对话？"),
                         message: Text("该对话和未发送的草稿将从这台手机移除。"),
                         primaryButton: .destructive(Text("删除")) {
                do {
                    try history.delete(item.id)
                    if activeID == item.id { deletedCurrent() }
                } catch { issue = error.localizedDescription }
            }, secondaryButton: .cancel(Text("取消")))
        case .clearAll:
            return Alert(title: Text("删除本机的全部普通对话？"),
                         message: Text("本机保存的普通对话、临时普通对话和草稿都会清空。手表与其他窗口不受影响。"),
                         primaryButton: .destructive(Text("全部删除")) {
                do { try history.clear(); deletedCurrent() }
                catch { issue = error.localizedDescription }
            }, secondaryButton: .cancel(Text("取消")))
        }
    }
}
