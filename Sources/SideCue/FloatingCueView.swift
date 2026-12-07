import AppKit
import Carbon.HIToolbox
import SwiftUI

/// An unpinned window follows incoming questions. Browsing anchors it to a turn, even as new answers stream in.
struct FloatingCuePage {
    let turns: [SpokenTurn]
    let index: Int?
    private let answers: [UUID: Cue]

    init(session: Conversation?, selectedID: UUID?) {
        let turns = session?.turns.filter { $0.speaker == .other } ?? []
        self.turns = turns
        index = turns.firstIndex { $0.id == selectedID } ?? turns.indices.last
        answers = Dictionary((session?.cues ?? []).map { ($0.questionID, $0) }, uniquingKeysWith: { _, later in later })
    }

    var question: SpokenTurn? { index.map { turns[$0] } }
    var answer: Cue? { question.flatMap { answers[$0.id] } }

    func neighbor(forward: Bool, answeredOnly: Bool = false) -> UUID? {
        guard var i = index else { return nil }
        i += forward ? 1 : -1
        while turns.indices.contains(i) {
            let id = turns[i].id
            if !answeredOnly { return id }
            if let answer = answers[id], answer.state != .failed, !answer.text.isEmpty { return id }
            i += forward ? 1 : -1
        }
        return nil
    }
}

struct CueShortcut: Equatable {
    enum Modifiers: String, CaseIterable {
        case controlOption, controlShift, commandOption, commandShift, controlCommand

        var symbol: String {
            switch self {
            case .controlOption: "⌃⌥"
            case .controlShift: "⌃⇧"
            case .commandOption: "⌥⌘"
            case .commandShift: "⇧⌘"
            case .controlCommand: "⌃⌘"
            }
        }
        var flags: UInt32 {
            switch self {
            case .controlOption: UInt32(controlKey | optionKey)
            case .controlShift: UInt32(controlKey | shiftKey)
            case .commandOption: UInt32(cmdKey | optionKey)
            case .commandShift: UInt32(cmdKey | shiftKey)
            case .controlCommand: UInt32(controlKey | cmdKey)
            }
        }
    }

    enum Key: String, CaseIterable {
        case enter = "↩", space = "空格", f6 = "F6", f7 = "F7", f8 = "F8", f9 = "F9", f10 = "F10"

        var keyCode: UInt32 {
            switch self {
            case .enter: UInt32(kVK_Return)
            case .space: UInt32(kVK_Space)
            case .f6: UInt32(kVK_F6)
            case .f7: UInt32(kVK_F7)
            case .f8: UInt32(kVK_F8)
            case .f9: UInt32(kVK_F9)
            case .f10: UInt32(kVK_F10)
            }
        }
    }

    var modifiers: Modifiers = .controlOption
    var key: Key = .enter
    var label: String { modifiers.symbol + key.rawValue }
    var stored: String { modifiers.rawValue + "." + key.rawValue }

    init() {}
    init?(stored: String) {
        let parts = stored.components(separatedBy: ".")
        guard parts.count == 2, let modifiers = Modifiers(rawValue: parts[0]), let key = Key(rawValue: parts[1]) else { return nil }
        self.modifiers = modifiers
        self.key = key
    }
}

/// Only reserves the shortcut while the floating window is open.
private final class CueHotKey {
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?
    private(set) var active: CueShortcut?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, opaque in
            guard let event, let opaque else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard read == noErr, identifier.signature == 0x53435545, identifier.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<CueHotKey>.fromOpaque(opaque).takeUnretainedValue().action()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func set(_ shortcut: CueShortcut?) -> Bool {
        if shortcut == active { return true }
        // Keep the current shortcut usable if the new combination is already taken.
        var replacement: EventHotKeyRef?
        if let shortcut {
            let id = EventHotKeyID(signature: 0x53435545, id: 1)
            guard handler != nil, RegisterEventHotKey(shortcut.key.keyCode, shortcut.modifiers.flags, id,
                                                      GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &replacement) == noErr else { return false }
        }
        if let key { UnregisterEventHotKey(key) }
        key = replacement
        active = shortcut
        return true
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private struct FloatingWindowLevel: NSViewRepresentable {
    final class Host: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.level = .floating
            window?.collectionBehavior.formUnion([.fullScreenAuxiliary, .canJoinAllSpaces])
        }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ nsView: Host, context: Context) {}
}

struct FloatingCueView: View {
    @EnvironmentObject private var store: SessionStore
    @AppStorage("floatingCueShortcut") private var savedShortcut = CueShortcut().stored
    @State private var hotKey: CueHotKey?
    @State private var selectedID: UUID?
    @State private var collapsed = false
    @State private var settingsOpen = false
    @State private var draft = CueShortcut()
    @State private var shortcutIssue: String?
    private var page: FloatingCuePage { FloatingCuePage(session: store.current, selectedID: selectedID) }

    var body: some View {
        let page = page
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("回答提示", systemImage: "text.bubble").font(.headline)
                Spacer()
                Toggle("自动提示", isOn: $store.automaticallySuggests).toggleStyle(.switch).controlSize(.small)
                Button {
                    collapsed.toggle()
                } label: {
                    Image(systemName: collapsed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(collapsed ? "展开提示内容" : "收起提示内容")
                .help("共享前可手动收起此窗口的题目与回答，再查看会议软件的共享预览。")
                Button {
                    draft = CueShortcut(stored: savedShortcut) ?? CueShortcut()
                    settingsOpen.toggle()
                } label: {
                    Image(systemName: "keyboard")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("设置生成快捷键")
                .help("设置生成快捷键")
                .popover(isPresented: $settingsOpen) { shortcutSettings }
            }
            if collapsed {
                Spacer()
                Text("提示内容已收起").foregroundStyle(.secondary)
                Spacer()
            } else {
                if let index = page.index {
                    HStack(spacing: 8) {
                        pageButton("上一段发言", icon: "chevron.up", key: .upArrow, id: page.neighbor(forward: false))
                        Text("\(index + 1) / \(page.turns.count)").font(.caption.monospacedDigit())
                            .accessibilityLabel("第 \(index + 1) 段对方发言，共 \(page.turns.count) 段")
                        pageButton("下一段发言", icon: "chevron.down", key: .downArrow, id: page.neighbor(forward: true))
                        Spacer()
                        if selectedID != nil && index != page.turns.count - 1 {
                            Button("回到最新") { selectedID = nil }.controlSize(.small)
                        }
                        pageButton("上一条回答", icon: "chevron.left", key: .leftArrow, id: page.neighbor(forward: false, answeredOnly: true))
                        pageButton("下一条回答", icon: "chevron.right", key: .rightArrow, id: page.neighbor(forward: true, answeredOnly: true))
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let question = page.question {
                            Text(question.text).font(.callout).foregroundStyle(.secondary)
                            if let cue = page.answer, !cue.text.isEmpty {
                                AnswerBody(text: cue.text).font(.title3).textSelection(.enabled)
                            } else if page.answer?.state == .generating {
                                ProgressView("正在生成…")
                            } else {
                                Text("尚无回答提示").foregroundStyle(.secondary)
                            }
                        } else {
                            Text("开始聆听后，对方的问题会显示在这里。").foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(page.question?.id)
                HStack {
                    Button(page.answer == nil ? "回答这段发言" : "重新生成回答") { requestSelected() }
                        .disabled(page.question == nil || page.answer?.state == .generating || store.current?.isExample == true)
                    if let shortcutIssue {
                        Button(shortcutIssue) { settingsOpen = true }.buttonStyle(.link).font(.caption)
                    } else if let shortcut = CueShortcut(stored: savedShortcut) {
                        Text(shortcut.label).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(16).frame(minWidth: 330, idealWidth: 390, minHeight: 200, idealHeight: 250)
            .background(FloatingWindowLevel())
            .onChange(of: store.current?.id) { _, _ in selectedID = nil }
            .onAppear {
                let registration = CueHotKey { requestSelected() }
                hotKey = registration
                if !registration.set(CueShortcut(stored: savedShortcut)) { shortcutIssue = "快捷键不可用，点此更换" }
            }
            .onDisappear { hotKey = nil }
    }

    private func pageButton(_ label: String, icon: String, key: KeyEquivalent, id: UUID?) -> some View {
        Button {
            if let id { selectedID = id == page.turns.last?.id ? nil : id }
        } label: {
            Image(systemName: icon).frame(width: 18)
        }
        .keyboardShortcut(key, modifiers: .option)
        .accessibilityLabel(label)
        .help(label)
        .disabled(id == nil)
        .controlSize(.small)
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("生成回答快捷键").font(.headline)
            HStack {
                Picker("修饰键", selection: $draft.modifiers) {
                    ForEach(CueShortcut.Modifiers.allCases, id: \.self) { Text($0.symbol).tag($0) }
                }
                Picker("按键", selection: $draft.key) {
                    ForEach(CueShortcut.Key.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Text("浮窗打开时可在会议中生成回答。点回浮窗后，⌥↑↓ 选发言，⌥←→ 翻回答。")
                .foregroundStyle(.secondary).font(.caption)
            if let shortcutIssue { Text(shortcutIssue).foregroundStyle(.orange).font(.caption) }
            HStack {
                Button("关闭快捷键") { applyShortcut(nil) }
                Spacer()
                Button("应用") { applyShortcut(draft) }.buttonStyle(.borderedProminent)
            }
        }.padding().frame(width: 315)
    }

    private func applyShortcut(_ shortcut: CueShortcut?) {
        guard hotKey?.set(shortcut) == true else {
            shortcutIssue = "快捷键不可用，请换一个组合"
            return
        }
        savedShortcut = shortcut?.stored ?? ""
        shortcutIssue = nil
        settingsOpen = false
    }

    private func requestSelected() {
        guard store.current?.isExample == false, let question = page.question else { return }
        store.requestCue(for: question.id)
    }
}
