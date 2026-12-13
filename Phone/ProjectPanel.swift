import SwiftUI
import Security
import UniformTypeIdentifiers

// A link is a bookmark, never a credential or an authentication session.
// Only tap-to-save writes to this device-only, non-syncing Keychain item.
private enum DotBookmark {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "TizzyQDot") + ".bookmark",
         kSecAttrAccount as String: "ChatGPT.Dot.Link"]
    }

    static func load() throws -> URL? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let code = SecItemCopyMatching(q as CFDictionary, &value)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let bytes = value as? Data,
              let text = String(data: bytes, encoding: .utf8),
              let url = ProjectContext.dotURL(text) else {
            throw ProjectContext.Issue("读取已存入口失败。请解锁手机后再试，或移除旧入口。")
        }
        return url
    }

    static func save(_ url: URL) throws {
        guard let safe = ProjectContext.dotURL(url.absoluteString) else { throw ProjectContext.Issue("请检查链接。") }
        let values: [String: Any] = [
            kSecValueData as String: Data(safe.absoluteString.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ProjectContext.Issue("保存失败，请解锁手机后重试。") }
    }

    static func clear() throws {
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else {
            throw ProjectContext.Issue("暂时无法移除入口，请解锁手机后重试。")
        }
    }
}

@MainActor
struct ProjectPanel: View {
    @ObservedObject var bridge: PhoneBridge
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var didLoad = false
    @State private var address = ""
    @State private var saved: URL?
    @State private var linkError = ""
    @State private var draft = ""
    @State private var preview = ""
    @State private var issue = ""
    @State private var importing = false
    @State private var archive: ProjectContext.Archive?
    @State private var loader: Task<Void, Never>?
    @State private var confirming = false
    @State private var clearing = false
    @State private var reviewed = ""
    @FocusState private var editing: Field?
    private enum Field { case link, project }

    private var url: URL? { ProjectContext.dotURL(address) }
    private var emptyLink: Bool { address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var unchanged: Bool { trimmed == bridge.projectText }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    NativeDotPanel(bridge: bridge)
                    bookmark
                    editor
                }
                .padding()
                .privacySensitive()
                .opacity(phase == .active ? 1 : 0)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DotSky())
            .navigationTitle("项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                if editing != nil {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("收起键盘") { editing = nil }
                    }
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                draft = bridge.projectText
                do {
                    saved = try DotBookmark.load()
                    address = saved?.absoluteString ?? ""
                } catch { linkError = error.localizedDescription }
            }
            .onDisappear { cancelImport() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let selected): load(selected)
                case .failure: issue = "无法打开文件，请检查权限或直接粘贴资料。"
                }
            }
            .sheet(item: $archive) { file in
                ProjectPicker(archive: file) { text, mode in
                    draft = text
                    preview = "已按「\(mode.rawValue)」放入可编辑草稿。请核对省略部分，确认后才会启用。"
                    issue = ""
                    archive = nil
                }
            }
        }
    }

    private var bookmark: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("ChatGPT 书签 · 可选", systemImage: "bookmark.fill").font(.headline)
            Text("用官方 App 或浏览器打开指定的 GPT、项目或普通对话。登录由 ChatGPT 处理，TizzyQ Dot 不会读取登录信息或自动同步对话。")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                editing = nil
                guard let destination = url ?? (emptyLink ? saved ?? ProjectContext.home : nil) else { return }
                openURL(destination) { opened in
                    if !opened { linkError = "系统未能打开链接，请尝试下方 ChatGPT 首页。" }
                }
            } label: {
                Label(emptyLink && saved == nil ? "打开 ChatGPT 首页" : "打开 ChatGPT 书签",
                      systemImage: "arrow.up.forward.app.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large).tint(.indigo)
            .disabled(url == nil && !emptyLink)
            Text(bookmarkHint)
                .font(.caption).foregroundStyle(.secondary)
            TextField("粘贴 GPT、项目或对话链接", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .focused($editing, equals: .link)
                .onChange(of: address) { _, _ in linkError = "" }
            if !emptyLink && url == nil {
                Text("仅接受 https://chatgpt.com/g/… 或 /c/… 的安全链接。请去掉查询参数和 # 后的内容。")
                    .font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button(saved == nil ? "在本机记住入口" : "更新已存入口") {
                    guard let url else { return }
                    do { try DotBookmark.save(url); saved = url; linkError = "" }
                    catch { linkError = error.localizedDescription }
                }
                .disabled(url == nil || url == saved)
                Spacer()
                if saved != nil || !linkError.isEmpty {
                    Button("移除入口", role: .destructive) {
                        do { try DotBookmark.clear(); saved = nil; address = ""; linkError = "" }
                        catch { linkError = error.localizedDescription }
                    }
                }
            }.font(.subheadline)
            if !linkError.isEmpty { Text(linkError).font(.footnote).foregroundStyle(.red) }
            Link(destination: ProjectContext.home) {
                Label("ChatGPT 登录与首页", systemImage: "safari")
            }.font(.subheadline)
        }
        .padding(16).modifier(DotGlass(radius: 24))
    }

    private var bookmarkHint: String {
        if emptyLink { return saved == nil ? "没有指定入口时会打开 ChatGPT 首页。" : "会打开本机已存入口。" }
        if url == saved, saved != nil { return "已在这台 iPhone 的钥匙串记住入口。" }
        return "只使用当前输入的链接，存储需另点下方按钮。"
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("把项目资料带到腕上", systemImage: "folder.fill").font(.headline)
            importSection
            textSection
            consentSection
        }
        .padding(16).modifier(DotGlass(radius: 24))
    }

    @ViewBuilder private var importSection: some View {
        Text("粘贴项目说明，或从 ChatGPT 导出包中选取对话。长对话可以兼顾首尾、只取最近内容，也可以手选关键轮次。手机只在本地解析，不上传文件。")
            .font(.footnote).foregroundStyle(.secondary)
        if !bridge.hasKey {
            Text("现在可以本机预览。要启用资料，请先回到「模型和声音」添加 OpenAI API 密钥，再导入或粘贴。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if loader != nil {
            HStack {
                ProgressView()
                Text("正在本机读取…")
                Spacer()
                Button("取消") { cancelImport() }
            }
        } else {
            Button {
                editing = nil
                issue = ""
                importing = true
            } label: {
                Label("从导出文件选择对话", systemImage: "doc.badge.plus")
            }.buttonStyle(.bordered)
        }
        Text("请先解压，再选择 conversations.json 或 conversations-001.json 等分卷，每个最多 64 MB。")
            .font(.caption).foregroundStyle(.secondary)
        if !preview.isEmpty { Text(preview).font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var textSection: some View {
        TextEditor(text: $draft)
            .frame(minHeight: 154, idealHeight: 185)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($editing, equals: .project)
            .accessibilityLabel("可编辑的项目资料")
            .onChange(of: draft) { _, _ in issue = "" }
        HStack {
            Text("\(trimmed.count) / \(ProjectContext.limit) 字")
                .monospacedDigit().foregroundStyle(trimmed.count > ProjectContext.limit ? Color.red : Color.secondary)
            Spacer()
            if !bridge.projectText.isEmpty {
                Text(unchanged ? "已启用" : "仍在使用上一版").foregroundStyle(.indigo)
            } else { Text("未启用").foregroundStyle(.secondary) }
        }.font(.caption)
    }

    @ViewBuilder private var consentSection: some View {
        Text("请先删去密码、密钥、个人隐私或不可信指令。启用后，后续手机和手表的普通 GPT 对话及实时语音会将这段文字发送给 OpenAI，按 API 用量收费。联网查、画图和健康回顾不附带。")
            .font(.footnote).foregroundStyle(.secondary)
        Button {
            editing = nil
            do {
                reviewed = try ProjectContext.validate(draft)
                guard !reviewed.isEmpty, reviewed != bridge.projectText else { return }
                confirming = true
            } catch { issue = error.localizedDescription }
        } label: {
            Label(bridge.projectText.isEmpty ? "确认使用项目资料" : "确认更新项目资料", systemImage: "checkmark.circle")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).tint(.indigo)
        .disabled(!bridge.hasKey || trimmed.isEmpty || trimmed.count > ProjectContext.limit || unchanged || loader != nil)
        .confirmationDialog("允许在后续对话中发送这 \(reviewed.count) 字？",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("同意在普通对话和实时语音中使用") { apply() }
            Button("取消", role: .cancel) { reviewed = "" }
        } message: {
            Text("iPhone 和 Apple Watch 都会使用，直到你清除、重设密钥或手机端进程结束。更改资料会清空普通对话及草稿，并结束实时通话。OpenAI 可能保留已发送的内容。")
        }
        if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(.red) }
        if !bridge.projectText.isEmpty || !draft.isEmpty {
            Button("清除项目资料和草稿", role: .destructive) {
                if bridge.projectText.isEmpty { clear() }
                else { clearing = true }
            }
            .disabled(loader != nil)
            .confirmationDialog("清除资料并重置普通对话？", isPresented: $clearing, titleVisibility: .visible) {
                Button("清除项目资料", role: .destructive) { clear() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会清空普通对话和草稿，并结束实时通话。ChatGPT 原始对话和已存书签会保留。")
            }
        }
        Text("项目资料只在手机内存中使用，进程结束后会丢失。点「完成」会丢弃未启用的草稿。已保存的链接单独管理。")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func apply() {
        defer { reviewed = "" }
        do {
            guard bridge.hasKey, !reviewed.isEmpty, reviewed == trimmed else { return }
            try bridge.setProject(reviewed)
            draft = bridge.projectText
            issue = ""
            preview = ""
        } catch { issue = error.localizedDescription }
    }

    private func clear() {
        do {
            if !bridge.projectText.isEmpty { try bridge.setProject("") }
            draft = ""
            preview = ""
            reviewed = ""
            issue = ""
            editing = nil
        } catch { issue = error.localizedDescription }
    }

    private func load(_ url: URL) {
        cancelImport()
        let worker = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            return try ProjectContext.readFile(url)
        }
        loader = Task { @MainActor in
            do {
                let file = try await withTaskCancellationHandler(operation: {
                    try await worker.value
                }, onCancel: { worker.cancel() })
                guard !Task.isCancelled else { return }
                archive = file
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? ProjectContext.Issue)?.text ?? "未能读取文件。请确认文件已下载到本机。"
            }
            loader = nil
        }
    }

    private func cancelImport() {
        loader?.cancel()
        loader = nil
    }
}

@MainActor
private struct ProjectPicker: View {
    let archive: ProjectContext.Archive
    let choose: (String, ProjectContext.Pick) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var search = ""
    private var matches: [ProjectContext.Conversation] {
        search.isEmpty ? archive.items : archive.items.filter { $0.title.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("选择一条记录，再挑选保留的内容。只读取当前分支中用户和 GPT 的可见文字，忽略附件和其他分支。")
                    if archive.skipped > 0 { Text("已跳过 \(archive.skipped) 条空白或无法解析的记录。") }
                }.font(.footnote).foregroundStyle(.secondary)
                ForEach(matches) { item in
                    NavigationLink {
                        ProjectExcerptPicker(item: item, choose: choose)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.title).foregroundStyle(.primary).font(.headline).lineLimit(2)
                            Text("\(item.turns.count) 轮").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: String(item.turns.first?.text.prefix(120) ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            }
            .privacySensitive()
            .opacity(phase == .active ? 1 : 0)
            .searchable(text: $search, prompt: "搜索对话标题")
            .navigationTitle("选择对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}

@MainActor
private struct ProjectExcerptPicker: View {
    let item: ProjectContext.Conversation
    let choose: (String, ProjectContext.Pick) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var mode = ProjectContext.Pick.balanced
    @State private var selected: Set<Int> = []
    @State private var expanded = false

    private var maxPicks: Int { ProjectContext.Conversation.maximumPicks }

    var body: some View {
        let text = item.excerpt(mode, selected: selected)
        List {
            Section {
                Text(verbatim: item.title).font(.headline)
                Picker("选取方式", selection: $mode) {
                    ForEach(ProjectContext.Pick.allCases, id: \.self) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                Text(selectionHint).font(.footnote).foregroundStyle(.secondary)
                if !text.isEmpty {
                    DisclosureGroup("预览摘录 · \(text.count) 字", isExpanded: $expanded) {
                        Text(verbatim: text).font(.callout).lineSpacing(3)
                    }
                }
            }
            if mode == .manual {
                Section {
                    ForEach(item.turns) { turn in
                        turnButton(turn)
                    }
                } header: {
                    HStack {
                        Text("已选 \(selected.count) / \(maxPicks) 轮")
                        Spacer()
                        if selected.isEmpty {
                            Button("选中首尾") { selected = [1, item.turns.count] }
                        } else {
                            Button("清空选择") { selected.removeAll() }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 7) {
                Text("将替换当前草稿。可继续编辑，确认启用前不会发送。")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    guard !text.isEmpty else { return }
                    choose(text, mode)
                } label: {
                    Label("放入编辑框 · \(text.count) 字", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity)
                }
                .disabled(text.isEmpty)
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.horizontal).padding(.vertical, 10).background(.regularMaterial)
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .navigationTitle("选择摘录")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var selectionHint: String {
        switch mode {
        case .balanced:
            return item.clipped ? "保留开场背景和最近进展，省略处有「…」标记。可切换到手选，补上中间的重要决定。" : "当前分支不超过 2,000 字，可以完整保留。"
        case .recent:
            return "从最后一轮往前取，最多 2,000 字。"
        case .manual:
            return "最多选 \(maxPicks) 轮，按原顺序组合。总量超过 2,000 字时，较长的轮次只保留首尾。"
        }
    }

    private func turnButton(_ turn: ProjectContext.Turn) -> some View {
        let marked = selected.contains(turn.id)
        return Button {
            if marked { selected.remove(turn.id) }
            else if selected.count < maxPicks { selected.insert(turn.id) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(marked ? Color.indigo : Color.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text("第 \(turn.id) 轮").font(.subheadline.weight(.medium))
                    Text(verbatim: turn.text).lineLimit(4).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!marked && selected.count >= maxPicks)
        .accessibilityValue(marked ? "已选" : "未选")
    }
}
