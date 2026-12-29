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
        state.effort = UserDefaults.standard.string(forKey: "effort").flatMap(Effort.init) ?? .medium
        state.showsProcess = UserDefaults.standard.object(forKey: "showsProcess") as? Bool ?? true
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
                .frame(minWidth: 820, minHeight: 480)
                .tint(Theme.ink)
                .onChange(of: session.state.selectedModel) { _, model in
                    UserDefaults.standard.set(model, forKey: "model")
                }
                .onChange(of: session.state.think) { _, think in UserDefaults.standard.set(think, forKey: "think") }
                .onChange(of: session.state.effort) { _, effort in UserDefaults.standard.set(effort.rawValue, forKey: "effort") }
                .onChange(of: session.state.showsProcess) { _, shows in UserDefaults.standard.set(shows, forKey: "showsProcess") }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Chat baru") { session.state.command(.newChat(workdir: nil)) }.keyboardShortcut("n")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Setting…") { session.state.settings = .server }.keyboardShortcut(",")
            }
        }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var state
    @AppStorage("panelWidth") private var panelWidth = 460.0
    /// Width when the current drag began.
    @State private var dragged: Double?
    @AppStorage("sidebar") private var showSidebar = true

    var body: some View {
        GeometryReader { window in
            // The chat keeps enough room to read and type.
            let room = window.size.width - (showSidebar ? 261 : 0) - 380
            HStack(spacing: 0) {
                if showSidebar {
                    Sidebar().frame(width: 260)
                    Rectangle().fill(Theme.border).frame(width: 1)
                }
                ChatView(showSidebar: $showSidebar)
                if state.panel != nil {
                    divider
                    SidePanel().frame(width: max(280, min(panelWidth, room)))
                }
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: Binding(get: { state.settings != nil }, set: { if !$0 { state.settings = nil } })) { SettingsView() }
    }

    private var divider: some View {
        Rectangle().fill(Theme.border).frame(width: 1)
            .overlay { Color.clear.frame(width: 9).contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragged ?? panelWidth
                        dragged = start
                        panelWidth = min(max(280, start - drag.translation.width), 1200)
                    }
                    .onEnded { _ in dragged = nil })
            }
            .zIndex(1)
    }
}
