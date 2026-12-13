import SwiftUI
import UIKit
import CoreTransferable
import UniformTypeIdentifiers

// Keep the original JPEG bytes for explicit sharing instead of re-encoding
// the preview. No Photos permissions or persistent image files are needed.
private struct DotArtwork: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { (item: DotArtwork) in item.data }
            .suggestedFileName("TizzyQ-Dot.jpg")
    }
}

@MainActor
struct ImageStudio: View {
    @ObservedObject var bridge: PhoneBridge
    @Binding var prompt: String
    @State private var model = ImageService.models[0]
    @State private var quality = ImageService.qualities[0]
    @State private var size = ImageService.sizes[0]
    @State private var dictating = false
    @State private var confirm = false
    @State private var issue = ""
    @State private var request: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool

    private var busy: Bool { request != nil || bridge.imageBusy }
    private var cleanPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var detail: String { quality == "low" ? "低" : "中" }
    private var confirmation: String {
        "OpenAI 将收到画面描述，用 \(model) 生成 \(size) 图片，质量为\(detail)。按 API 用量单独计费。即使取消也可能产生费用。成功后会替换应用中的上一张图片。"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        intro.id("start")
                        if busy { progress }
                        if let data = bridge.latestImage {
                            ArtworkCard(data: data, busy: busy) {
                                if !busy && bridge.latestImage == data { bridge.clearImage() }
                            }
                        }
                        inputs.disabled(busy)
                        controls.disabled(busy)
                        if !issue.isEmpty {
                            Text(issue).font(.callout).foregroundStyle(.red)
                        }
                        if !bridge.hasKey {
                            Label("请先回首页，在「模型和声音」中添加 OpenAI 密钥。首次设置时会保留这份画图草稿。", systemImage: "key")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if !busy { submit }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: busy) { _, active in
                    if active { proxy.scrollTo("start", anchor: .top) }
                }
                .onChange(of: bridge.latestImage) { _, next in
                    if next != nil {
                        issue = ""
                        proxy.scrollTo("start", anchor: .top)
                    }
                }
                .onChange(of: issue) { _, next in
                    if !next.isEmpty { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .background(DotSky())
            .navigationTitle("画图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(request != nil)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { editing = false }
                }
            }
            .interactiveDismissDisabled(request != nil)
            .confirmationDialog("付费生成 1 张图片？", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认付费生成") { generate() }
                Button("取消", role: .cancel) {}
            } message: { Text(confirmation) }
            .sheet(isPresented: $dictating) { DotDictation(text: $prompt) }
        }
    }

    private var intro: some View {
        HStack(spacing: 12) {
            Companion(mood: busy ? .focus : (bridge.latestImage == nil ? .discover : .celebrate), size: 68)
            VStack(alignment: .leading, spacing: 4) {
                Text("想画点什么？").font(.title3.weight(.bold))
                Text("手机和手表最近生成的图片在这里看原图。只保留最新一张，退出进程后清空。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("画面描述", systemImage: "pencil").font(.headline)
                Spacer()
                Button {
                    editing = false
                    dictating = true
                } label: {
                    Label("语音输入", systemImage: "mic.fill").font(.subheadline)
                        .frame(minHeight: 44)
                }
            }
            TextField("写下主体、环境和画风…", text: $prompt, axis: .vertical)
                .lineLimit(4...10)
                .focused($editing)
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            HStack {
                if cleanPrompt.isEmpty {
                    Button("填入示例") {
                        prompt = "一座云海上的小灯塔，星光落在屋檐，一只银色小龙在窗边打盹，淡紫色水彩插画。"
                    }
                } else {
                    Button("清除描述") { prompt = "" }
                }
                Spacer()
                Text("\(cleanPrompt.count) / 600").monospacedDigit()
                    .foregroundStyle(cleanPrompt.count > 600 ? Color.red : Color.secondary)
            }
            .font(.footnote).frame(minHeight: 34)
        }
        .padding(14)
        .modifier(DotGlass(radius: 24))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("图像模型", selection: $model) {
                ForEach(ImageService.models, id: \.self) { item in Text(item).tag(item) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel("图像模型")
            Text("图像质量").font(.subheadline.weight(.medium))
            Picker("图像质量", selection: $quality) {
                ForEach(ImageService.qualities, id: \.self) { item in
                    Text(item == "low" ? "低" : "中").tag(item)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("画幅").font(.subheadline.weight(.medium))
                Spacer()
                Text(size.replacingOccurrences(of: "x", with: " × ")).font(.caption).foregroundStyle(.secondary)
            }
            Picker("画幅", selection: $size) {
                ForEach(ImageService.sizes, id: \.self) { item in
                    Text(item == "1024x1024" ? "方形" : (item == "1536x1024" ? "横向" : "竖向")).tag(item)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding()
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var submit: some View {
        VStack(spacing: 10) {
            Button {
                editing = false
                do {
                    _ = try ImageService.validate(prompt)
                    issue = ""
                    confirm = true
                } catch { issue = AssistantIssue.userMessage(error) }
            } label: {
                Label("生成 1 张", systemImage: "sparkles")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(!bridge.hasKey || cleanPrompt.isEmpty || cleanPrompt.count > 600)
            Text("OpenAI 单独计费。确认后只提交画面描述和生成参数。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView()
                Text(request == nil ? "正在处理画图请求…" : "TizzyQ 正在画图…")
                Spacer()
                if request != nil {
                    Button("取消", role: .destructive) {
                        request?.cancel()
                        request = nil
                        issue = "已取消本次等待。已提交的请求可能产生费用。"
                    }
                }
            }
            Text("请保持 iPhone 网络通畅。生成图片可能需要一些时间。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding().modifier(DotGlass(radius: 20))
    }

    private func generate() {
        guard bridge.hasKey, !busy else { return }
        let text = cleanPrompt
        let chosen = (model, quality, size)
        request = Task { @MainActor in
            do {
                try Task.checkCancellation()
                _ = try await bridge.generateImage(text, model: chosen.0, quality: chosen.1, size: chosen.2)
            } catch {
                guard !Task.isCancelled else { return }
                issue = AssistantIssue.userMessage(error)
            }
            if !Task.isCancelled { request = nil }
        }
    }
}

@MainActor
private struct ArtworkCard: View {
    let data: Data
    let busy: Bool
    let remove: () -> Void
    @State private var deleting = false
    @State private var preview: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel("最新生成的图片")
                    .privacySensitive()
            } else if failed {
                Text("图片无法显示，请先核对 OpenAI 用量再决定是否重试。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
            HStack {
                if let preview {
                    ShareLink(item: DotArtwork(data: data),
                              preview: SharePreview("TizzyQ Dot", image: Image(uiImage: preview))) {
                        Label("分享原图", systemImage: "square.and.arrow.up")
                    }
                }
                Spacer()
                Button(role: .destructive) { deleting = true } label: {
                    Label("清除", systemImage: "trash")
                }
                .disabled(busy)
            }
            .font(.subheadline)
        }
        .padding(12)
        .modifier(DotGlass(radius: 24))
        .onChange(of: data, initial: true) { _, next in
            deleting = false
            preview = UIImage(data: next)
            failed = preview == nil
        }
        .confirmationDialog("清除手机里这张临时图片？", isPresented: $deleting, titleVisibility: .visible) {
            Button("清除图片", role: .destructive, action: remove)
        } message: {
            Text("手表缩略图和已另存的副本会保留。")
        }
    }
}
