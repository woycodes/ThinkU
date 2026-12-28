import AppKit
import SwiftUI
import ThinkUKit

struct ChatView: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool

    var body: some View {
        VStack(spacing: 0) {
            if state.items.isEmpty {
                Spacer()
                Text("Apa yang mau dikerjakan?").font(.system(size: 28, weight: .semibold))
                Text("Pilih folder kerja lewat tombol + agar agent bisa membaca dan mengubah file.")
                    .foregroundStyle(.secondary).padding(.top, 4)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(state.items) { item in
                            MessageView(item: item, live: state.isRunning && item.id == state.items.last?.id)
                        }
                        if state.isRunning, case .user = state.items.last?.kind {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: Theme.width, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(20)
                }
                .defaultScrollAnchor(.bottom)
                .id(state.currentChat?.id)
            }
            VStack(spacing: 10) {
                if let permission = state.pendingPermission { PermissionCard(permission: permission).id(permission.requestId) }
                if let banner = state.errorBanner { BannerView(banner: banner, showSettings: $showSettings) }
                PromptBar(showSettings: $showSettings)
            }
            .frame(maxWidth: Theme.width)
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationSubtitle(state.currentChat?.workdir.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Tanpa folder kerja")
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
        default: "Izinkan membaca di luar folder kerja?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question, systemImage: "hand.raised.fill").font(.headline)
            ScrollView {
                Text(permission.detail).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Tolak") { state.reply(allow: false) }
                Button("Izinkan") { state.reply(allow: true) }.buttonStyle(.borderedProminent)
            }
        }
        .card()
    }
}

struct BannerView: View {
    @Environment(AppState.self) private var state
    let banner: Banner
    @Binding var showSettings: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(banner.message)
                if banner.code == "ollama_down" {
                    Text("Buka Setelan, bagian Server, untuk menjalankan Ollama, lalu tekan Coba lagi.")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if banner.code == "ollama_down" { Button("Setelan") { showSettings = true } }
            if ["ollama_down", "model_missing", "out_of_memory", "other"].contains(banner.code) {
                Button("Coba lagi") { state.retry() }
            }
            Button { state.errorBanner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .card()
    }
}

extension View {
    func card() -> some View {
        padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border))
    }
}
