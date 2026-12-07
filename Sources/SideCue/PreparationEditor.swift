import SwiftUI

struct SessionReferenceFiles: View {
    let documents: [PreparationDocument]
    @State private var selected: PreparationDocument?

    var body: some View {
        if !documents.isEmpty {
            HStack(spacing: 10) {
                Text("参考文件 · \(documents.count)")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel("参考文件，共 \(documents.count) 份")
                    .accessibilityIdentifier("session.attachments")
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(documents) { document in
                            Button { selected = document } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.text")
                                    Text(verbatim: document.name)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .frame(maxWidth: 210)
                                .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                                #if os(iOS)
                                .frame(minHeight: 44)
                                #endif
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(document.name)
                            .accessibilityLabel(Text(verbatim: document.name))
                            .accessibilityHint("查看文件正文")
                            .accessibilityIdentifier("session.attachment." + document.id.uuidString)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
            }
            .sheet(item: $selected) { document in
                ReferenceFileReader(document: document)
            }
        }
    }
}

private struct ReferenceFileReader: View {
    let document: PreparationDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("参考文件", systemImage: "doc.text").font(.subheadline.weight(.semibold))
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("reader.close")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: document.name)
                        .font(.title3.bold()).accessibilityIdentifier("reader.filename")
                    Text(verbatim: document.text)
                        .font(.body).lineSpacing(5)
                        .accessibilityIdentifier("reader.text")
                }
                .textSelection(.enabled)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(20).frame(maxWidth: .infinity)
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 620, minHeight: 320, idealHeight: 500)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(MobileInk.card)
        #endif
    }
}

struct ListeningSetupView: View {
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @EnvironmentObject private var store: SessionStore
    #endif
    @State private var draft: SessionPreparation
    @State private var pickingFiles = false
    @State private var errors: [String] = []
    @State private var importTask: Task<Void, Never>?
    let start: (SessionPreparation) throws -> Void

    init(initial: SessionPreparation = SessionPreparation(), start: @escaping (SessionPreparation) throws -> Void) {
        _draft = State(initialValue: SessionPreparation(background: initial.background, documents: initial.documents))
        self.start = start
    }

    var body: some View {
        NavigationStack {
            Form {
                #if os(macOS)
                Section("音频来源") { MacListeningSourcePicker() }
                #else
                Section {
                    Text(store.settings.allowsConversationSharing
                         ? "请先征得所有参与者同意。收音后在本机转写，生成回答或复盘时，相关发言、背景和文件摘录会发送给" + store.settings.sharingRecipient + "。"
                         : "请先征得所有参与者同意。点击「开始收音」后，言伴会使用麦克风在本机转写并保存对话。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                #endif
                Section("背景提示词（可选）") {
                    TextField("例如：这次讨论支付系统设计，回答时先讲方案，再说明取舍。", text: $draft.background, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(3...7)
                        .accessibilityLabel("背景提示词")
                        .accessibilityIdentifier("prep.background")
                    if draft.background.count > 4_000 {
                        Text("背景最多 4,000 字。").font(.footnote).foregroundStyle(.red)
                    }
                }
                Section {
                    ForEach(draft.documents) { document in
                        HStack {
                            Label(document.name, systemImage: "doc.text")
                            Spacer()
                            Button(role: .destructive) {
                                draft.documents.removeAll { $0.id == document.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("移除" + document.name)
                        }
                    }
                    if importTask != nil {
                        ProgressView("正在读取文件…")
                    } else {
                        Button { pickingFiles = true } label: {
                            Label("添加文件", systemImage: "paperclip")
                        }
                        .disabled(draft.documents.count >= PreparationImporter.maxDocuments)
                        .accessibilityIdentifier("prep.import")
                    }
                    ForEach(Array(errors.enumerated()), id: \.offset) { _, message in
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("参考文件（可选）")
                } footer: {
                    Text("支持 TXT、Markdown、DOCX 和文字版 PDF。")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("聆听设置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
                ToolbarItem(placement: .confirmationAction) { startButton }
            }
            #else
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 10) {
                        Spacer()
                        cancelButton.keyboardShortcut(.cancelAction)
                        startButton.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }.padding(.horizontal, 20).padding(.vertical, 12)
                }
                .background(.bar)
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 360, idealHeight: 420)
        #endif
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: PreparationImporter.contentTypes,
                      allowsMultipleSelection: true) { selection in
            switch selection {
            case .success(let urls): importFiles(urls)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { errors = [error.localizedDescription] }
            }
        }
        .onDisappear { importTask?.cancel() }
    }

    private var cancelButton: some View {
        Button("取消") { dismiss() }.accessibilityIdentifier("listen.cancel")
    }

    private var startButton: some View {
        Button("开始收音") {
            do {
                try start(draft.cleanedForSaving)
                dismiss()
            } catch { errors = [error.localizedDescription] }
        }
        .disabled(importTask != nil || draft.background.count > 4_000)
        .accessibilityIdentifier("listen.start")
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty, importTask == nil else { return }
        errors = []
        let remaining = PreparationImporter.maxDocuments - draft.documents.count
        guard urls.count <= remaining else {
            errors = ["本次还可导入 \(remaining) 份文档，请重新选择。"]
            return
        }
        importTask = Task {
            let job = Task.detached(priority: .userInitiated) {
                var documents: [PreparationDocument] = []
                var issues: [String] = []
                for url in urls {
                    if Task.isCancelled { break }
                    do { documents.append(try PreparationImporter.read(url)) }
                    catch { issues.append(url.lastPathComponent + "：" + error.localizedDescription) }
                }
                return (documents, issues)
            }
            let (documents, issues) = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            errors = issues
            for doc in documents {
                if draft.documents.contains(where: { $0.name == doc.name && $0.text == doc.text }) {
                    errors.append(doc.name + " 已在资料中。")
                } else { draft.documents.append(doc) }
            }
            importTask = nil
        }
    }
}
