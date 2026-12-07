import SwiftUI

@MainActor
struct ConversationReviewView: View {
    let conversation: Conversation
    @EnvironmentObject private var session: SessionStore
    private var settings: ModelSettings { session.settings }
    @ObservedObject private var store = InterviewPracticeStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showTranscript = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(conversation.title).font(.title2.bold())
                    if let report = store.review(for: conversation) {
                        ConversationReportBody(report: report, title: conversation.title)
                    } else if store.busy.contains(conversation.id) {
                        HStack {
                            ProgressView("正在核对回答并生成复盘…")
                            Spacer()
                            Button("取消") { store.cancel(conversation.id) }
                        }
                    } else if conversation.isExample || !conversation.turns.contains(where: { $0.speaker == .me }) {
                        Text("会话记录中需要有你自己的实际发言，才能生成评分和改进建议。")
                    } else {
                        Text("根据本次记录中标为「我」的发言评分，每项反馈会引用回答原文。").foregroundStyle(.secondary)
                        Button("生成会话复盘") { store.reviewConversation(conversation, settings: settings) }
                            .buttonStyle(.borderedProminent).disabled(!store.canGenerate(settings))
                        if !store.canGenerate(settings) { ReviewModelButton() }
                    }
                    if let error = store.errors[conversation.id] ?? store.storageError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    if !conversation.turns.isEmpty {
                        Divider()
                        DisclosureGroup("本次对话原文", isExpanded: $showTranscript) {
                            ReviewTranscript(turns: conversation.turns)
                        }
                    }
                }
                .frame(maxWidth: 680, alignment: .leading).padding().frame(maxWidth: .infinity)
            }
            .navigationTitle("会话复盘")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 530, idealWidth: 620, minHeight: 450, idealHeight: 650)
        #endif
    }
}

private struct ReviewModelButton: View {
    @EnvironmentObject private var session: SessionStore
    @State private var configuring = false

    var body: some View {
        Button { configuring = true } label: { Label("连接自己的 AI 模型", systemImage: "key") }
            .accessibilityIdentifier("review.connectModel")
            .sheet(isPresented: $configuring) {
                #if os(iOS)
                MobileSettings(settings: session.settings, locale: session.locale) {
                    Task { await session.enrollVoice() }
                }
                .environmentObject(session)
                .interactiveDismissDisabled(session.voiceEnrolling)
                #else
                ProviderSheet(settings: session.settings, locale: session.locale).environmentObject(session)
                #endif
            }
    }
}

private struct ConversationReportBody: View {
    let report: InterviewReport
    let title: String
    private var shareText: String {
        var sections = [title, "评分与建议由 AI 生成。", "会话评分 " + String(format: "%.1f / 5", report.mean)]
        if report.sampled { sections.append("评分依据为本场会话的转写节选。") }
        for item in report.findings {
            sections.append("""
                \(item.dimension) · \(item.score)/5
                发言 \(item.turn) · “\(item.quote)”
                \(item.reason)
                改进建议：\(item.action)
                """)
        }
        return sections.joined(separator: "\n\n")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("会话评分 · AI 生成").font(.headline).accessibilityIdentifier("review.score")
                Spacer()
                Text(report.mean, format: .number.precision(.fractionLength(1))).font(.title.bold())
                Text("/ 5").foregroundStyle(.secondary)
            }
            ShareLink(item: shareText) { Label("分享复盘", systemImage: "square.and.arrow.up") }
            if report.sampled { Text("本次对话较长，评分依据覆盖整场的转写节选。").font(.footnote).foregroundStyle(.secondary) }
            ForEach(report.findings, id: \.dimension) { finding in
                Divider()
                Text("\(finding.dimension) · \(finding.score)/5").font(.headline)
                Text("“\(finding.quote)”  ·  发言 \(finding.turn)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text(finding.reason)
                Label(finding.action, systemImage: "arrow.forward.circle").font(.callout)
            }
        }
    }
}

private struct ReviewTranscript: View {
    let turns: [SpokenTurn]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(turns.enumerated()), id: \.element.id) { number, turn in
                VStack(alignment: .leading, spacing: 4) {
                    Text("发言 \(number + 1) · \(turn.speaker == .me ? "我" : "对方")")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                    Text(turn.text).textSelection(.enabled)
                }
            }
        }.padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
    }
}
