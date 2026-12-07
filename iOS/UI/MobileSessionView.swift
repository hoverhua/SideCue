import SwiftUI

struct MobileSessionView: View {
    @EnvironmentObject private var store: SessionStore
    let reviewing: Bool
    let onListen: () -> Void
    let onCorrect: (SpokenTurn) -> Void
    let onSettings: () -> Void
    let onReport: () -> Void

    @State private var inspected: UUID?
    @State private var revealMyWords = false
    private var example: Bool { store.current?.isExample == true }
    private var capturing: Bool { store.isListening || store.isStarting || store.isFinishing }
    private var cues: [Cue] { store.current?.cues ?? [] }
    private var shownCue: Cue? { cues.first(where: { $0.id == inspected }) ?? (example ? cues.first : cues.last) }
    private var turns: [SpokenTurn] { store.current?.turns ?? [] }
    private var showsMyWords: Bool { reviewing || example || revealMyWords }
    private var visibleTurns: [SpokenTurn] {
        if reviewing || example { return turns }
        return turns.reversed().filter { showsMyWords || $0.speaker == .other }
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 720 && !reviewing {
                HStack(alignment: .top, spacing: 20) {
                    ScrollView { cuePanel }
                    ScrollView { transcriptColumn }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .accessibilityIdentifier("session.split")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if !reviewing { cuePanel.id("currentCue") }
                            transcriptColumn
                        }.padding(.horizontal, 18).padding(.vertical, 12)
                    }
                    .onChange(of: cues.last?.id) { _, new in
                        if !reviewing && !example && inspected == nil && new != nil { scroll.scrollTo("currentCue", anchor: .top) }
                    }
                }
            }
        }
        .foregroundStyle(MobileInk.ink)
        .onChange(of: store.selectedID) { _, _ in inspected = nil }
        .safeAreaInset(edge: .top, spacing: 0) {
            SessionReferenceFiles(documents: store.current?.preparation?.documents ?? [])
                .padding(.horizontal, 18)
                .background(MobileInk.paper)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: store.isListening) { _, listening in
            if listening { revealMyWords = false }
        }
    }

    private var transcriptColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !store.statusMessage.isEmpty { MobileNotice(message: store.statusMessage) }
            if !capturing, !example, turns.contains(where: { $0.speaker == .me }) {
                Button(action: onReport) { Label("会话复盘", systemImage: "list.clipboard").font(.headline) }
                    .accessibilityIdentifier("session.report")
            }
            transcript
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(showsMyWords ? "对话原文" : "对方发言")
                    .font(.title3.bold()).accessibilityIdentifier("session.transcript")
                Spacer()
                if reviewing || example {
                    Text("\(turns.count) 段发言").font(.caption).foregroundStyle(MobileInk.muted)
                } else {
                    Button { revealMyWords.toggle() } label: {
                        Label(revealMyWords ? "收起我的原话" : "显示我的原话",
                              systemImage: revealMyWords ? "eye.slash" : "eye")
                            .font(.subheadline).frame(minHeight: 44)
                    }.accessibilityIdentifier("session.toggleMine")
                }
            }
            if !reviewing {
                ForEach(showsMyWords ? [Speaker.other, .me] : [.other], id: \.self) { speaker in
                    if let words = store.partials[speaker], !words.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(speaker == .me ? "我 · 转写中" : "对方 · 转写中", systemImage: "waveform")
                                .font(.caption.bold())
                            Text(words).font(.body)
                        }.foregroundStyle(MobileInk.muted)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(MobileInk.cool.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            let displayed = visibleTurns
            if displayed.isEmpty && store.partials[.other] == nil && (!showsMyWords || store.partials[.me] == nil) {
                Text(showsMyWords ? "暂无发言。" : "对方的发言会显示在这里。")
                    .font(.subheadline).foregroundStyle(MobileInk.muted)
            }
            ForEach(displayed) { turn in turnRow(turn) }
        }
    }

    private var cuePanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles").font(.subheadline)
                Text(example ? "示例回答" : "推荐回答 · AI 生成").font(.subheadline.bold())
                Spacer()
                if cues.count > 1, let cue = shownCue, let idx = cues.firstIndex(where: { $0.id == cue.id }) {
                    HStack(spacing: 1) {
                        Button { inspected = cues[idx - 1].id } label: {
                            Image(systemName: "chevron.left").frame(width: 32, height: 34)
                        }.disabled(idx == 0).accessibilityLabel(example ? "上一问" : "上一条提示")
                            .accessibilityIdentifier(example ? "example.previous" : "session.previousCue")
                        Text("\(idx + 1)/\(cues.count)").font(.caption.monospacedDigit())
                        Button { inspected = !example && idx + 2 == cues.count ? nil : cues[idx + 1].id } label: {
                            Image(systemName: "chevron.right").frame(width: 32, height: 34)
                        }.disabled(idx + 1 == cues.count).accessibilityLabel(example ? "下一问" : "下一条提示")
                            .accessibilityIdentifier(example ? "example.next" : "session.nextCue")
                    }.font(.subheadline)
                } else if example {
                    Text("预设示例").font(.caption)
                }
                if !example && !reviewing {
                    Menu {
                        Toggle("对方问完自动提示", isOn: $store.automaticallySuggests)
                            .disabled(!store.canGenerateCues)
                        Toggle("停止聆听后用模型复盘", isOn: $store.automaticallyReviews)
                            .disabled(!store.canGenerateCues)
                        if store.canGenerateCues, let latest = turns.last(where: { $0.speaker == .other }) {
                            Button("回答最近的提问") { store.requestCue(for: latest.id) }
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 32, height: 32)
                    }.accessibilityLabel("提示选项")
                }
            }.foregroundStyle(MobileInk.mint)
            if let cue = shownCue {
                let question = turns.first { $0.id == cue.questionID && (showsMyWords || $0.speaker == .other) }
                if example, let question {
                    Text(question.text).font(.headline).foregroundStyle(.white)
                        .accessibilityIdentifier("example.question")
                }
                if !cue.text.isEmpty {
                    AnswerBody(text: cue.text, isGenerated: !example && cue.state != .failed)
                        .font(example || cue.state == .failed ? .body : .system(.title3, design: .default, weight: .semibold))
                        .lineSpacing(4).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("session.cueText")
                }
                switch cue.state {
                case .generating:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(MobileInk.mint)
                        Text("正在生成").font(.caption)
                    }.foregroundStyle(MobileInk.mint)
                case .failed, .interrupted:
                    HStack {
                        if cue.state == .interrupted { Text("提示已中断").font(.caption) }
                        Button("重新生成") { store.requestCue(for: cue.questionID) }
                            .disabled(!store.canGenerateCues)
                            .accessibilityIdentifier("session.retry")
                        Button("模型设置", action: onSettings)
                    }.font(.subheadline.bold()).foregroundStyle(MobileInk.mint)
                case .ready:
                    EmptyView()
                }
                if !example, let question {
                    Text(question.text).font(.subheadline).foregroundStyle(.white.opacity(0.74))
                        .lineLimit(reviewing ? nil : 2)
                }
            } else if !example && (store.modelReadiness == .needsSetup || !store.canGenerateCues) {
                Text("本机转写可用").font(.title2.bold()).foregroundStyle(.white)
                Button(store.settings.kind.usesService ? "设置会话文本共享" : "连接模型以生成回答", action: onSettings)
                    .buttonStyle(.bordered).foregroundStyle(MobileInk.mint)
                    .accessibilityIdentifier("session.connectModel")
            } else {
                Text("等待对方提问").font(.title2.bold()).foregroundStyle(.white)
                Text(store.automaticallySuggests ? "问题说完后，提示会显示在这里。" : "已切换为手动。通过提示选项或发言菜单生成回答。").font(.subheadline).foregroundStyle(.white.opacity(0.78))
                MobileWave().frame(height: 48)
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileInk.evergreen, in: RoundedRectangle(cornerRadius: 23))
    }

    private func turnRow(_ turn: SpokenTurn) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle().fill(turn.speaker == .me ? MobileInk.evergreen : Color(red: 0.68, green: 0.51, blue: 0.30))
                    .frame(width: 7, height: 7)
                Text(turn.speaker == .me ? "我" : "对方").font(.subheadline.bold())
                Text(turn.date.formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit())
                    .foregroundStyle(MobileInk.muted)
                Spacer()
                if !example {
                    Menu {
                        Button { onCorrect(turn) } label: { Label("更正原文", systemImage: "pencil") }
                        Button {
                            store.changeSpeaker(for: turn.id, to: turn.speaker == .me ? .other : .me)
                        } label: { Label(turn.speaker == .me ? "改为对方发言" : "改为我的发言", systemImage: "person.2") }
                        if turn.speaker == .other && store.canGenerateCues {
                            Button { store.requestCue(for: turn.id) } label: { Label("生成回答提示", systemImage: "sparkles") }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 36, height: 36).contentShape(Rectangle())
                    }.accessibilityLabel("发言操作").accessibilityIdentifier("turn.menu." + turn.id.uuidString)
                }
            }
            Text(turn.text).font(.body).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if reviewing, let answer = cues.first(where: { $0.questionID == turn.id }) {
                DisclosureGroup(example ? "示例回答" : "推荐回答 · AI 生成") {
                    VStack(alignment: .leading, spacing: 8) {
                        AnswerBody(text: answer.text, isGenerated: !example && answer.state != .failed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !example && (answer.state == .failed || answer.state == .interrupted) {
                            HStack {
                                Button("重新生成") { store.requestCue(for: turn.id) }
                                    .disabled(!store.canGenerateCues)
                                Button("模型设置", action: onSettings)
                            }
                        } else if answer.state == .generating {
                            ProgressView("正在生成")
                        }
                    }.padding(.vertical, 6)
                }
                .tint(MobileInk.evergreen)
            }
        }.padding(.horizontal, 14).padding(.vertical, 9)
            .background(MobileInk.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if store.isListening {
                if store.usingAutomaticVoice {
                    Menu {
                        Button("使用手动模式") { store.setVoiceAutomaticEnabled(false) }
                    } label: {
                        HStack {
                            Label("自动区分我和其他人", systemImage: "waveform")
                            Image(systemName: "chevron.down").font(.caption2)
                        }.font(.subheadline.weight(.medium)).foregroundStyle(MobileInk.muted)
                            .frame(minHeight: 44)
                    }.accessibilityIdentifier("listen.automatic")
                } else {
                    HStack(spacing: 10) {
                        Text("当前发言人").font(.subheadline.weight(.medium))
                        MobileSpeakerPicker(selected: store.roomSpeaker, prefix: "listen", select: store.setRoomSpeaker)
                    }
                }
            }
            Button {
                if capturing { store.stop() } else { onListen() }
            } label: {
                Label(controlTitle, systemImage: capturing ? "stop.fill" : "mic.fill")
            }
            .buttonStyle(MobilePrimary())
            .disabled(store.isFinishing || store.voiceEnrolling)
            .accessibilityIdentifier(capturing ? "session.stop" : "session.listen")
        }.padding(.horizontal, 18).padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(MobileInk.paper)
            .overlay(alignment: .top) { Rectangle().fill(MobileInk.rule).frame(height: 0.7) }
    }

    private var controlTitle: String {
        if store.isFinishing { return "正在保存" }
        if store.isStarting { return "取消启动" }
        if store.isListening { return "停止聆听" }
        if example { return "开始我的对话" }
        return reviewing ? "继续聆听" : "开始聆听"
    }
}
