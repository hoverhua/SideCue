import SwiftUI

struct ConversationDesk: View {
    @EnvironmentObject private var store: SessionStore
    let isReview: Bool
    let openListening: () -> Void
    let openSettings: () -> Void
    @State private var revealsMyWords = false
    @State private var selectedQuestion: UUID?
    @State private var editingTurn: SpokenTurn?
    @State private var followsLatest = true

    private var turns: [SpokenTurn] { store.current?.turns ?? [] }
    private var showsMyWords: Bool { isReview || isExample || revealsMyWords }
    private var visibleTurns: [SpokenTurn] { showsMyWords ? turns : turns.filter { $0.speaker == .other } }
    private var visiblePartials: [Speaker: String] {
        showsMyWords ? store.partials : store.partials.filter { $0.key == .other }
    }
    private var title: String {
        guard let session = store.current else { return "新会话" }
        return isReview ? session.title : session.liveDisplayTitle
    }
    private var cues: [Cue] { store.current?.cues ?? [] }
    private var cue: Cue? {
        if let selectedQuestion { return cues.last { $0.questionID == selectedQuestion } }
        return isExample ? cues.first : cues.last
    }
    private var cueIndex: Int? { cues.firstIndex { $0.id == cue?.id } }
    private var isExample: Bool { store.current?.isExample == true }
    private var capturing: Bool { store.isListening || store.isStarting || store.isFinishing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                    Text(isExample ? "预设演示 · 问题、即兴回答与后续追问" : "\(turns.count) 段发言 · \(cues.count) 条提示")
                        .font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                }
                Spacer(minLength: 0)
                if !isExample {
                    Menu("提示选项") {
                        Toggle("对方问完自动提示", isOn: $store.automaticallySuggests)
                        Toggle("停止聆听后用模型复盘", isOn: $store.automaticallyReviews)
                    }.fixedSize()
                }
                if capturing {
                    Button { store.stop() } label: {
                        if store.isFinishing {
                            Label("正在保存", systemImage: "clock")
                        } else {
                            Label("停止聆听", systemImage: "stop.fill")
                        }
                    }.buttonStyle(CueButtonStyle(.bordered)).disabled(store.isFinishing)
                } else {
                    Button(action: openListening) {
                        Label(isExample ? "开始我的对话" : "继续聆听", systemImage: "mic.fill")
                    }.buttonStyle(CueButtonStyle(.primary)).disabled(store.voiceEnrolling)
                }
            }
            SessionReferenceFiles(documents: store.current?.preparation?.documents ?? [])
            if !store.statusMessage.isEmpty { StatusBanner(message: store.statusMessage) }
            if store.mode == .room && store.isListening {
                RoomVoiceControls(showsManualPicker: true)
            }
            GeometryReader { geo in
                HStack(alignment: .top, spacing: 14) {
                    if isReview {
                        transcriptPanel.frame(width: (geo.size.width - 14) * 0.60)
                        cuePanel
                    } else {
                        cuePanel.frame(width: (geo.size.width - 14) * 0.60)
                        transcriptPanel
                    }
                }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .sheet(item: $editingTurn) { turn in
            TranscriptCorrectionSheet(turn: turn) { text in
                store.correctText(for: turn.id, to: text)
            }
        }
        .onChange(of: cues.last?.id) { _, _ in
            if followsLatest { selectedQuestion = nil }
        }
        .onChange(of: isReview) { _, _ in revealsMyWords = false }
    }

    private var transcriptPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.alignleft").foregroundStyle(CuePalette.teal)
                Text(showsMyWords ? "对话原文" : "对方发言").font(.system(size: 16, weight: .semibold))
                Spacer()
                if !isReview && !isExample {
                    Toggle("显示我的发言", isOn: $revealsMyWords)
                        .toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
                }
            }.padding(.horizontal, 15).frame(height: 49)
            separation
            if visibleTurns.isEmpty && visiblePartials.isEmpty {
                DeskPlaceholder(icon: "waveform", title: showsMyWords ? "暂无发言" : "等待对方发言",
                                detail: showsMyWords ? "双方的原话会显示在这里。" : "你的原话可在会话记录中回看。")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 15) {
                            ForEach(visibleTurns, id: \.id) { turn in
                                turnRow(turn).id(turn.id)
                            }
                            ForEach([Speaker.other, .me], id: \.self) { speaker in
                                if let value = visiblePartials[speaker], !value.isEmpty {
                                    VStack(alignment: .leading, spacing: 5) {
                                        speakerHeading(speaker, stamp: "转写中")
                                        Text(value).font(.system(size: 14)).lineSpacing(4).foregroundStyle(CuePalette.muted)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            Color.clear.frame(height: 1).id("live-end")
                        }.padding(16)
                    }
                    .onAppear { if !isReview && !isExample { proxy.scrollTo("live-end", anchor: .bottom) } }
                    .onChange(of: visibleTurns.last?.id) { _, _ in
                        if !isReview { proxy.scrollTo("live-end", anchor: .bottom) }
                    }
                    .onChange(of: visiblePartials) { _, _ in
                        if !isReview { proxy.scrollTo("live-end", anchor: .bottom) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(CuePalette.subtle))
    }

    private func turnRow(_ turn: SpokenTurn) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                speakerHeading(turn.speaker, stamp: turn.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)), turn: turn)
                Spacer(minLength: 4)
                if turn.speaker == .other {
                    let existing = cues.last { $0.questionID == turn.id }
                    Button {
                        if existing == nil { store.requestCue(for: turn.id) }
                        selectedQuestion = turn.id
                        followsLatest = (existing == nil || cues.last?.id == existing?.id)
                    } label: {
                        Image(systemName: existing == nil ? "sparkles" : "text.bubble")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(CuePalette.teal)
                            .frame(width: 24, height: 23)
                    }.buttonStyle(PressStyle())
                        .help(existing == nil ? "针对这段话生成提示" : "查看这段话的提示")
                        .accessibilityLabel(existing == nil ? "生成回答提示" : "查看回答提示")
                        .disabled(isExample && existing == nil)
                }
            }
            Text(turn.text).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func speakerHeading(_ speaker: Speaker, stamp: String, turn: SpokenTurn? = nil) -> some View {
        HStack(spacing: 8) {
            if let turn, !isExample {
                Menu {
                    Button("更正原文…") { editingTurn = turn }
                    Divider()
                    Button("改为对方") { store.changeSpeaker(for: turn.id, to: .other) }
                        .disabled(speaker == .other)
                    Button("改为我") { store.changeSpeaker(for: turn.id, to: .me) }
                        .disabled(speaker == .me)
                } label: {
                    roleBadge(speaker, editable: true)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .padding(.horizontal, 4).padding(.vertical, 2)
                .background(speaker == .me ? CuePalette.pale : CuePalette.warm, in: RoundedRectangle(cornerRadius: 4))
                .help("更正这段原文或发言人")
                .accessibilityLabel(speaker == .me ? "我的发言，更正原文或发言人" : "对方的发言，更正原文或发言人")
            } else {
                roleBadge(speaker, editable: false)
            }
            Text(stamp).font(.system(size: 10, design: .monospaced)).foregroundStyle(CuePalette.muted)
        }
    }

    private func roleBadge(_ speaker: Speaker, editable: Bool) -> some View {
        HStack(spacing: 4) {
            Text(speaker == .me ? "我" : "对方").font(.system(size: 11, weight: .semibold))
            if editable { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .foregroundStyle(speaker == .me ? CuePalette.teal : Color(red: 0.40, green: 0.25, blue: 0.12))
        .background(speaker == .me ? CuePalette.pale : CuePalette.warm, in: RoundedRectangle(cornerRadius: 4))
    }

    private var cuePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(CuePalette.teal)
                Text("回答提示").font(.system(size: 16, weight: .semibold))
                Spacer()
                if let i = cueIndex, cues.count > 1 {
                    navButton("chevron.left", label: "上一条提示", disabled: i == 0) { navigate(to: i - 1) }
                    Text("\(i + 1)/\(cues.count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(CuePalette.muted)
                    navButton("chevron.right", label: "下一条提示", disabled: i + 1 >= cues.count) { navigate(to: i + 1) }
                }
            }.padding(.horizontal, 15).frame(height: 49)
            separation
            if let cue {
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        let question = turns.first { $0.id == cue.questionID && $0.speaker == .other }
                        if isExample, let question {
                            Text(question.text).font(.headline).lineSpacing(3)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        if !cue.text.isEmpty {
                            AnswerBody(text: cue.text).font(.system(size: 15)).lineSpacing(6).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if cue.state == .generating {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.small)
                                Text("正在生成提示").font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                            }
                        } else if cue.state == .failed || cue.state == .interrupted {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(cue.state == .failed ? "生成失败" : "生成已中断").font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                                HStack {
                                    Button("重试") { store.requestCue(for: cue.questionID) }.buttonStyle(CueButtonStyle(.bordered))
                                    Button("模型设置", action: openSettings).buttonStyle(CueButtonStyle(.bordered))
                                }
                            }
                        }
                        if !isExample, let question {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("对方的问题").font(.system(size: 11, weight: .semibold)).foregroundStyle(CuePalette.teal)
                                Text(question.text).font(.system(size: 14, weight: .medium)).lineSpacing(3)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(CuePalette.pale, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                }.id(cue.id)
            } else {
                DeskPlaceholder(icon: "text.bubble", title: "等待对方提问",
                                detail: "识别到问题后会在这里给出提示。也可点击对方发言旁的星光图标手动生成。")
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(CuePalette.subtle))
    }

    private var separation: some View { Rectangle().fill(CuePalette.subtle).frame(height: 1) }

    private func navButton(_ icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).frame(width: 21, height: 24)
        }.buttonStyle(PressStyle()).disabled(disabled).opacity(disabled ? 0.34 : 1).accessibilityLabel(label).help(label)
    }

    private func navigate(to index: Int) {
        guard cues.indices.contains(index) else { return }
        selectedQuestion = cues[index].questionID
        followsLatest = index == cues.count - 1
    }

}

struct SpeakerPicker: View {
    @Binding var speaker: Speaker
    var body: some View {
        HStack(spacing: 2) {
            choice(.other, label: "对方")
            choice(.me, label: "我")
        }.padding(2).background(CuePalette.paper, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(CuePalette.subtle))
    }
    private func choice(_ role: Speaker, label: String) -> some View {
        Button { speaker = role } label: {
            Text(label).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(minWidth: 38, minHeight: 24)
                .foregroundStyle(speaker == role ? Color.white : CuePalette.muted)
                .background(speaker == role ? CuePalette.deep : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(PressStyle()).accessibilityAddTraits(speaker == role ? [.isSelected] : [])
    }
}

private struct TranscriptCorrectionSheet: View {
    let turn: SpokenTurn
    let save: (String) -> Void
    @State private var text: String
    @FocusState private var isEditing: Bool
    @Environment(\.dismiss) private var dismiss

    init(turn: SpokenTurn, save: @escaping (String) -> Void) {
        self.turn = turn
        self.save = save
        _text = State(initialValue: turn.text)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("更正原文").font(.system(size: 21, weight: .semibold))
            HStack(spacing: 6) {
                Text(turn.speaker == .me ? "我的发言" : "对方的发言")
                Text(turn.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
            }.font(.system(size: 12)).foregroundStyle(CuePalette.muted)
            TextEditor(text: $text)
                .font(.system(size: 15)).focused($isEditing)
                .scrollContentBackground(.hidden).padding(7)
                .background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CuePalette.subtle))
                .frame(height: 123).accessibilityLabel("发言原文")
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(CueButtonStyle(.bordered)).keyboardShortcut(.cancelAction)
                Button("保存更正") {
                    save(trimmed)
                    dismiss()
                }
                .buttonStyle(CueButtonStyle(.primary)).keyboardShortcut(.return, modifiers: .command)
                .disabled(trimmed.isEmpty || trimmed == turn.text)
            }
        }
        .padding(22).frame(width: 450).background(CuePalette.paper).foregroundStyle(CuePalette.ink)
        .onAppear { isEditing = true }
    }
}
