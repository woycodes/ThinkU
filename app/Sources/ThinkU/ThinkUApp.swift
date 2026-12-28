import AppKit
import SwiftUI
import ThinkUKit

@MainActor
final class Session {
    let state: AppState
    private let client: CoreClient

    init() {
        let env = ProcessInfo.processInfo.environment["THINKU_CORE_PATH"].map { URL(fileURLWithPath: $0) }
        let bundled = Bundle.main.url(forAuxiliaryExecutable: "thinku-core")
        let client = CoreClient(executable: env ?? bundled ?? URL(fileURLWithPath: "/usr/bin/false"))
        let state = AppState { client.send($0) }
        client.onEvent = { state.apply($0) }
        client.onExit = { restarted in
            if restarted { state.coreRestarted() }
            state.errorBanner = Banner(chatId: nil, code: "core", message: restarted
                ? "Inti ThinkU berhenti dan sudah dijalankan ulang."
                : "Inti ThinkU tidak bisa dijalankan. Tutup lalu buka lagi aplikasinya.")
        }
        state.selectedModel = UserDefaults.standard.string(forKey: "model")
        state.think = UserDefaults.standard.object(forKey: "think") as? Bool ?? true
        state.engine = UserDefaults.standard.string(forKey: "engine") ?? "thinku"
        self.client = client
        self.state = state
        if client.launch() {
            state.start()
        } else {
            state.errorBanner = Banner(chatId: nil, code: "core", message: "thinku-core tidak ditemukan.")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when run outside an app bundle (`swift run`).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ThinkUApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session = Session()

    var body: some Scene {
        Window("ThinkU", id: "main") {
            RootView()
                .environment(session.state)
                .frame(minWidth: 760, minHeight: 480)
                .tint(Theme.accent)
                .onChange(of: session.state.selectedModel) { _, model in
                    UserDefaults.standard.set(model, forKey: "model")
                }
                .onChange(of: session.state.think) { _, think in UserDefaults.standard.set(think, forKey: "think") }
                .onChange(of: session.state.engine) { _, engine in UserDefaults.standard.set(engine, forKey: "engine") }
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Chat baru") { session.state.command(.newChat) }.keyboardShortcut("n")
            }
        }
    }
}

struct RootView: View {
    @State private var showSettings = false

    var body: some View {
        NavigationSplitView {
            Sidebar(showSettings: $showSettings)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            ChatView(showSettings: $showSettings)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }
}
