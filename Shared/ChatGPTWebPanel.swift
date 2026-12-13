import SwiftUI
import Security
#if os(iOS)
import SafariServices
#elseif os(macOS)
import AppKit
#endif

// A link is a bookmark, never a credential or an authentication session.
// Only tap-to-save writes to this device-only, non-syncing Keychain item.
enum DotBookmark {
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
            throw ProjectContext.Issue("读取已存入口失败。请解锁设备后再试，或移除旧入口。")
        }
        return url
    }

    static func save(_ url: URL) throws {
        guard let safe = ProjectContext.dotURL(url.absoluteString) else { throw ProjectContext.Issue("请检查链接。") }
        var values: [String: Any] = [
            kSecValueData as String: Data(safe.absoluteString.utf8)
        ]
        #if os(iOS)
        values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        var result = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ProjectContext.Issue("保存失败，请解锁设备后重试。") }
    }

    static func clear() throws {
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else {
            throw ProjectContext.Issue("暂时无法移除入口，请解锁设备后重试。")
        }
    }
}

#if os(iOS)
/// System-owned web surface. No JavaScript bridge, URL observation, cookies,
/// form inspection or credential handoff to the app.
private struct ChatGPTSafari: UIViewControllerRepresentable {
    let destination: URL
    @Environment(\.dismiss) private var dismiss
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { done() }
    }
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: destination)
        controller.delegate = context.coordinator
        controller.dismissButtonStyle = .close
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif

@MainActor
struct ChatGPTWebPanel: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("web.useBookmark") private var preferSaved = false
    @State private var saved: URL?
    @State private var address = ""
    @State private var note = ""
    @State private var confirmErase = false
    @State private var editing = false
    #if os(iOS)
    @AppStorage("web.external") private var external = false
    private struct Page: Identifiable {
        let id = UUID()
        let url: URL
    }
    @State private var page: Page?
    #endif
    private var destination: URL { preferSaved ? saved ?? ProjectContext.home : ProjectContext.home }
    private var valid: URL? { ProjectContext.dotURL(address) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        Companion(mood: .wave, size: 64).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Label("chatgpt.com", systemImage: "lock.fill").font(.title3.bold())
                            Text("用你的 ChatGPT 账号继续对话").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if saved != nil {
                        Picker("打开位置", selection: $preferSaved) {
                            Text("首页与历史").tag(false)
                            Text("已存书签").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    #if os(iOS)
                    Picker("打开方式", selection: $external) {
                        Text("应用内浏览器").tag(false)
                        Text("系统打开").tag(true)
                    }.pickerStyle(.segmented)
                    #endif
                    Button { launch(destination) } label: {
                        Label(preferSaved && saved != nil ? "继续书签中的对话或项目" : "登录或打开 ChatGPT", systemImage: "safari")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.borderedProminent)
                    Text("登录后从网页侧栏打开历史对话。使用同一浏览器和账号，登录有效时可直接继续。临时聊天不会出现在历史里，记忆由 ChatGPT 的设置决定。")
                        .font(.subheadline)
                    #if os(iOS)
                    Text("应用内浏览器与 Safari 的登录状态可能不同。若登录或验证受限，请选「系统打开」，或复制网址到 Safari 的普通标签页。")
                        .font(.footnote).foregroundStyle(.secondary)
                    #elseif os(macOS)
                    Text("在 Mac 的 Safari 中登录。下次从这里继续，或将网页加到程序坞。")
                        .font(.footnote).foregroundStyle(.secondary)
                    #endif
                    HStack {
                        Button("复制网址") {
                            #if os(iOS)
                            UIPasteboard.general.setItems([["public.utf8-plain-text": destination.absoluteString]],
                                                         options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                            #elseif os(macOS)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(destination.absoluteString, forType: .string)
                            #endif
                            note = "网址已复制。请只在信任的浏览器中打开。"
                        }
                        #if os(macOS)
                        Button("用默认浏览器打开") { openExternal(destination) }
                        #endif
                    }.buttonStyle(.bordered)
                    Divider()
                    DisclosureGroup(isExpanded: $editing) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("需要直接回到某一条对话时，复制浏览器地址栏中的 chatgpt.com/c/… 或 /g/… 链接。请勿粘贴分享链接、登录链接、验证码或密钥。")
                                .font(.footnote).foregroundStyle(.secondary)
                            TextField("https://chatgpt.com/c/…", text: $address)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .keyboardType(.URL).textInputAutocapitalization(.never)
                                #endif
                                .privacySensitive()
                            if valid == nil && !address.isEmpty {
                                Text("只接受官方对话、GPT 或项目地址，请去掉问号及后面的内容。").font(.caption).foregroundStyle(.orange)
                            }
                            HStack {
                                Button(saved == nil ? "保存并设为入口" : "替换并设为入口") {
                                    guard let valid else { return }
                                    do {
                                        try DotBookmark.save(valid)
                                        saved = valid
                                        address = ""
                                        preferSaved = true
                                        editing = false
                                        note = "已保存书签，下次可以直接打开。"
                                    } catch { note = error.localizedDescription }
                                }.disabled(valid == nil)
                                if saved != nil {
                                    Button("移除书签", role: .destructive) { confirmErase = true }
                                }
                            }.buttonStyle(.bordered)
                            #if os(iOS)
                            Text("与本机「项目」中的书签共用同一个位置。").font(.caption)
                            #endif
                        }.padding(.top, 10)
                    } label: {
                        Label(saved == nil ? "保存对话或项目书签" : "管理已存书签", systemImage: saved == nil ? "bookmark" : "bookmark.fill")
                            .font(.headline)
                    }
                    if !note.isEmpty { Text(verbatim: note).font(.callout).foregroundStyle(.secondary) }
                    Text("应用只记住入口偏好和你主动保存的书签。登录、退出和账号历史在官方页面管理。网页登录不会授权 API、手表或中转服务，也不会导入网页聊天记录。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20).frame(maxWidth: 600)
            }
            .navigationTitle("ChatGPT 网页")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(item: $page) { entry in
                ChatGPTSafari(destination: entry.url).ignoresSafeArea()
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("移除本机书签？不会删除官方对话或退出账号。", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("移除书签", role: .destructive) {
                    do {
                        try DotBookmark.clear()
                        saved = nil
                        address = ""
                        preferSaved = false
                        note = "已移除书签。"
                    } catch { note = error.localizedDescription }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 490, idealWidth: 540, minHeight: 510, idealHeight: 575)
        #endif
        .onAppear {
            do {
                saved = try DotBookmark.load()
                if saved == nil { preferSaved = false }
            } catch { note = error.localizedDescription }
        }
    }

    private func launch(_ url: URL) {
        note = ""
        #if os(iOS)
        if external { openExternal(url) }
        else { page = Page(url: url) }
        #elseif os(macOS)
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            openExternal(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: .init()) { _, error in
            if error != nil {
                Task { @MainActor in note = "Safari 未能打开网页，请改用默认浏览器。" }
            }
        }
        #endif
    }

    private func openExternal(_ url: URL) {
        openURL(url) { opened in
            if !opened { note = "无法打开链接，请复制网址到 Safari。" }
        }
    }
}
