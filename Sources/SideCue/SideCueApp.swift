import SwiftUI
import AppKit

@main
struct SideCueApp: App {
    @NSApplicationDelegateAdaptor(SideCueDelegate.self) var delegate
    var body: some Scene {
        Window("SideCue 言伴", id: "workspace") {
            WorkspaceView()
                .environmentObject(delegate.store)
        }
        .defaultSize(width: 1190, height: 790)
        .windowResizability(.contentMinSize)
        .commands {
            ListeningCommands()
        }
        Window("言伴 · 悬浮提示", id: "floating-cue") {
            FloatingCueView().environmentObject(delegate.store)
        }
        .defaultSize(width: 390, height: 230)
        .windowResizability(.contentMinSize)
    }
}

private struct NewListeningSessionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var newListeningSession: (() -> Void)? {
        get { self[NewListeningSessionKey.self] }
        set { self[NewListeningSessionKey.self] = newValue }
    }
}

private struct ListeningCommands: Commands {
    @FocusedValue(\.newListeningSession) private var newListeningSession

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建对话") { newListeningSession?() }
                .keyboardShortcut("n")
                .disabled(newListeningSession == nil)
        }
    }
}

@MainActor
final class SideCueDelegate: NSObject, NSApplicationDelegate {
    let store = SessionStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }
}
