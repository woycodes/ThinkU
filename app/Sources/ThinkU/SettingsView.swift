import SwiftUI
import ThinkUKit

struct SettingsView: View {
    @Environment(AppState.self) private var state
    /// Server settings being edited; kept here so changing pages or closing cannot drop them unnoticed.
    @State private var draft: ServerSettings?
    @State private var asking = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(spacing: 0) {
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let banner = state.errorBanner { notice(banner) }
                if changed { applyBar }
            }
            .background(Theme.background)
            .overlay(alignment: .topTrailing) {
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }
                    .buttonStyle(Ghost(radius: 8)).foregroundStyle(Theme.muted)
                    .keyboardShortcut(.cancelAction)
                    .help("Tutup").accessibilityLabel("Tutup")
                    .padding(14)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 820, height: 600)
        .onChange(of: state.server?.settings, initial: true) { _, saved in draft = saved }
        .confirmationDialog("Setelan server belum diterapkan", isPresented: $asking) {
            Button("Terapkan dan jalankan ulang") { apply(); state.settings = nil }
            Button("Buang perubahan", role: .destructive) { state.settings = nil }
        }
    }

    private var changed: Bool { draft != nil && draft != state.server?.settings }

    private func close() {
        if changed { asking = true } else { state.settings = nil }
    }

    private func apply() {
        if let draft { state.command(.setServer(draft)) }
    }

    @ViewBuilder private var page: some View {
        switch state.settings ?? .server {
        case .server: ServerSettingsView(draft: $draft)
        case .models: ModelSettingsView()
        case .skills: SkillSettingsView()
        case .mcp: MCPSettingsView()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Setting").font(.system(size: 15, weight: .semibold)).padding(.horizontal, 10).padding(.bottom, 14)
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                let isOpen = (state.settings ?? .server) == tab
                Button { state.settings = tab } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tab.title)
                            Text(summary(tab)).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 44)
                }
                .buttonStyle(Ghost(filled: isOpen))
                .accessibilityAddTraits(isOpen ? .isSelected : [])
            }
            Spacer()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).padding(.top, 24).padding(.bottom, 12)
        .frame(width: 190)
        .background(Theme.sidebar)
    }

    private func summary(_ tab: SettingsTab) -> String {
        switch tab {
        case .server: return state.server.map { ServerSettingsView.label($0.status) } ?? "Memeriksa…"
        case .models:
            if state.move != nil { return "Memindahkan…" }
            let running = state.pulls.count { $0.failure == nil }
            return running > 0 ? "Mengunduh \(running)" : "\(state.models.count) terpasang"
        case .skills: return "\(state.skills.count { $0.enabled }) aktif"
        case .mcp: return "\(state.mcp.count { $0.enabled }) aktif"
        }
    }

    private func notice(_ banner: Banner) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            Text(banner.message).lineLimit(3).textSelection(.enabled)
            Spacer()
            Button { state.errorBanner = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20) }
                .buttonStyle(Ghost(radius: 6)).accessibilityLabel("Tutup pesan")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.surface)
    }

    private var applyBar: some View {
        HStack(spacing: 8) {
            Text("Setelan server berubah. Server dijalankan ulang saat diterapkan.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            Spacer()
            Button { draft = state.server?.settings } label: { Text("Batalkan").small() }.buttonStyle(Ghost(filled: true, radius: 8))
            Button(action: apply) { Text("Terapkan").small() }.buttonStyle(Solid())
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

private extension SettingsTab {
    var title: String {
        switch self {
        case .server: "Server"
        case .models: "Model"
        case .skills: "Skill"
        case .mcp: "MCP"
        }
    }

    var icon: String {
        switch self {
        case .server: "server.rack"
        case .models: "cpu"
        case .skills: "wand.and.stars"
        case .mcp: "puzzlepiece.extension"
        }
    }
}
