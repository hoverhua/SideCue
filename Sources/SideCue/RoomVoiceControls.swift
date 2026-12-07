import SwiftUI

struct RoomVoiceControls: View {
    @EnvironmentObject private var store: SessionStore
    let showsManualPicker: Bool

    private var capturing: Bool { store.isListening || store.isStarting || store.isFinishing }
    private var automatic: Bool { store.isListening ? store.usingAutomaticVoice : store.automaticVoiceReady }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if store.voiceEnrolling {
                    ProgressView().controlSize(.small)
                    Text("正在录入你的声音").font(.system(size: 13, weight: .semibold))
                    Spacer()
                } else {
                    Image(systemName: automatic ? "waveform.badge.checkmark" : "mic")
                        .font(.system(size: 14)).foregroundStyle(CuePalette.teal)
                    Text(automatic ? "自动区分发言人" : "手动区分发言人")
                        .font(.system(size: 13, weight: .semibold))
                    if !automatic && showsManualPicker {
                        SpeakerPicker(speaker: Binding(get: { store.roomSpeaker }, set: { store.setRoomSpeaker($0) }))
                    }
                    Spacer(minLength: 0)
                    if store.voiceAvailable {
                        if store.voiceEnrolled && (!capturing || (store.isListening && automatic)) {
                            Menu("发言人识别") {
                                if automatic {
                                    Button("使用手动模式") { store.setVoiceAutomaticEnabled(false) }
                                } else {
                                    Button("自动区分我和其他人") { store.setVoiceAutomaticEnabled(true) }
                                }
                                if !capturing { Button("忘记我的声音") { store.forgetVoice() } }
                            }.fixedSize()
                        } else if !store.voiceEnrolled && !capturing {
                            Button {
                                Task { await store.enrollVoice() }
                            } label: {
                                Label("识别我的声音", systemImage: "waveform")
                            }.buttonStyle(CueButtonStyle(.bordered))
                        }
                    }
                }
            }
            Text(detail).font(.system(size: 12)).foregroundStyle(CuePalette.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(CuePalette.subtle))
    }

    private var detail: String {
        if store.voiceEnrolling { return "请单独说话约 5 秒。可以说一说你今天准备讨论的话题。" }
        if automatic { return "你的发言标为「我」，其余人的发言标为「对方」。点击对话原文中的发言人可以更正。" }
        if store.voiceEnrolled { return "当前可手动选择发言人。你的声纹已保留，可以在下次聆听前开启自动识别。" }
        if store.voiceAvailable && !capturing {
            return "点击「识别我的声音」后请单独说话约 5 秒，言伴将通过本机声纹比对区分双方。也可在对话中手动切换。"
        }
        return "请在换人发言时切换麦克风归属。录入后也可点击发言人更正。"
    }
}
