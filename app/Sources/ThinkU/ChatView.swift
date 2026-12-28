import AppKit
import SwiftUI
import ThinkUKit

struct ChatView: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @Binding var showSidebar: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if state.items.isEmpty {
                // Like Claude: the prompt bar sits in the middle of an empty chat.
                Spacer()
                Text("Apa yang mau dikerjakan?").font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.ink)
                    .padding(.bottom, 24)
                bottom
                Text(state.currentChat?.workdir == nil ? "Pilih folder kerja lewat tombol + agar agent bisa membaca dan mengubah file." : " ")
                    .font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(state.items) { item in
                            MessageView(item: item, live: state.isRunning && item.id == state.items.last?.id)
                        }
                        if state.isRunning, case .user = state.items.last?.kind {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: Theme.width, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24).padding(.vertical, 16)
                }
                .defaultScrollAnchor(.bottom)
                .id(state.currentChat?.id)
                bottom
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await state.attach(urls) }
            return !urls.isEmpty
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { withAnimation(.snappy(duration: 0.2)) { showSidebar.toggle() } } label: {
                Image(systemName: "sidebar.left").foregroundStyle(Theme.muted).frame(width: 30, height: 28)
            }
            .buttonStyle(Ghost(radius: 8))
            .keyboardShortcut("\\")
            .help("Tampilkan atau sembunyikan riwayat")
            .accessibilityLabel("Riwayat")
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
            Button { state.panel = state.panel == nil ? .artifacts : nil } label: {
                Image(systemName: "sidebar.right").foregroundStyle(Theme.muted).frame(width: 30, height: 28)
            }
            .buttonStyle(Ghost(filled: state.panel != nil, radius: 8))
            .keyboardShortcut("\\", modifiers: [.command, .shift])
            .help("Panel kode, perubahan, dan file")
            .accessibilityLabel("Panel kode")
        }
        // Leaves room for the window buttons when the sidebar is away.
        .padding(.leading, showSidebar ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: 48)
    }

    private var bottom: some View {
        VStack(spacing: 10) {
            if let permission = state.pendingPermission { PermissionCard(permission: permission).id(permission.requestId) }
            if let banner = state.errorBanner { BannerView(banner: banner, showSettings: $showSettings) }
            PromptBar(showSettings: $showSettings)
        }
        .frame(maxWidth: Theme.width)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    private var title: String {
        state.chats.first { $0.id == state.currentChat?.id }?.title ?? "ThinkU"
    }
}

struct PermissionCard: View {
    @Environment(AppState.self) private var state
    let permission: Permission

    private var question: String {
        switch permission.name {
        case "run_command": "Izinkan menjalankan perintah ini?"
        case "write_file": "Izinkan menulis file ini?"
        case "edit_file": "Izinkan mengubah file ini?"
        case "read_file": "Izinkan membaca file ini?"
        case "search_files": "Izinkan mencari di folder ini? Hasilnya bisa memuat isi .env atau file di luar folder."
        case "external_directory": "Izinkan mengakses di luar folder kerja?"
        case "web": "Izinkan membuka alamat ini?"
        case "web_search": "Izinkan mencari di web? Kata kunci ini dikirim ke Exa."
        case "mcp": "Izinkan memakai alat MCP ini?"
        default: "Izinkan “\(permission.name)”?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(question, systemImage: "hand.raised").font(.system(size: 13, weight: .semibold))
            ScrollView {
                Text(permission.detail).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button { state.reply(allow: false) } label: { Text("Tolak").chip() }.buttonStyle(Ghost(filled: true))
                Button { state.reply(allow: true) } label: { Text("Izinkan").chip() }.buttonStyle(Solid())
            }
        }
        .foregroundStyle(Theme.ink)
        .card()
    }
}

struct BannerView: View {
    @Environment(AppState.self) private var state
    let banner: Banner
    @Binding var showSettings: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(banner.message)
                if banner.code == "ollama_down" {
                    Text("Buka Setting, bagian Server, untuk menjalankan Ollama, lalu tekan Coba lagi.")
                        .font(.callout).foregroundStyle(Theme.muted).textSelection(.enabled)
                }
            }
            Spacer()
            if banner.code == "ollama_down" {
                Button { showSettings = true } label: { Text("Setting").chip() }.buttonStyle(Ghost(filled: true))
            }
            if ["ollama_down", "model_missing", "out_of_memory", "other"].contains(banner.code) {
                Button { state.retry() } label: { Text("Coba lagi").chip() }.buttonStyle(Ghost(filled: true))
            }
            Button { state.errorBanner = nil } label: { Image(systemName: "xmark").frame(width: 26, height: 26) }
                .buttonStyle(Ghost())
                .accessibilityLabel("Tutup")
        }
        .foregroundStyle(Theme.ink)
        .card()
    }
}
