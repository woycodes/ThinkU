import SwiftUI
import ThinkUKit

struct MCPSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var name = ""
    @State private var target = ""
    @State private var secrets = ""
    @State private var json = ""
    @State private var deleting: MCPServer?

    var body: some View {
        Form {
            Section("Server MCP") {
                if state.mcp.isEmpty {
                    Text("Server MCP memberi AI alat tambahan, misalnya GitHub atau basis data. Setiap pemakaian alat tetap minta izin.")
                        .foregroundStyle(.secondary)
                }
                ForEach(state.mcp) { server in
                    HStack {
                        Toggle(isOn: Binding(get: { server.enabled }, set: { state.command(.setMCPEnabled(name: server.name, enabled: $0)) })) {
                            Text(server.name)
                            Text(server.target).lineLimit(1).truncationMode(.middle)
                            Text(server.error.isEmpty ? label(server.status) : "\(label(server.status)): \(server.error)")
                                .foregroundStyle(["failed", "needs_auth"].contains(server.status) ? Theme.warning : Theme.muted)
                        }
                        Button { deleting = server } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Hapus server")
                    }
                }
                if !state.mcp.isEmpty { Button("Periksa lagi") { state.command(.listMCP) } }
            }
            Section("Tambah") {
                TextField("Nama", text: $name, prompt: Text("github"))
                TextField("Perintah atau alamat", text: $target, prompt: Text("npx -y nama-paket, atau https://…"))
                TextField(isWeb ? "Header (Nama: nilai)" : "Variabel (NAMA=nilai)", text: $secrets, prompt: Text("Satu per baris, boleh kosong"), axis: .vertical)
                    .lineLimit(1...5)
                Button("Tambah server") {
                    state.command(.addMCP(json: MCPServer.json(name: name, target: target, secrets: secrets)))
                    (name, target, secrets) = ("", "", "")
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || target.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("Perintah dijalankan di Mac ini dengan hak akses Anda. Tambahkan hanya server yang Anda percaya.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Tempel JSON") {
                TextField("JSON", text: $json, prompt: Text(#"{"mcpServers": {…}}"#), axis: .vertical)
                    .labelsHidden().font(.system(.callout, design: .monospaced)).lineLimit(3...8)
                Button("Tambah dari JSON") {
                    state.command(.addMCP(json: json))
                    json = ""
                }
                .disabled(json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Hapus server ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { server in
            Button("Hapus", role: .destructive) { state.command(.deleteMCP(name: server.name)) }
        } message: { server in
            Text("“\(server.name)” beserta kunci yang tersimpan akan dihapus dari ThinkU.")
        }
    }

    private var isWeb: Bool { target.hasPrefix("http") }

    private func label(_ status: String) -> String {
        switch status {
        case "connected": "Tersambung"
        case "checking", "pending": "Menyambung…"
        case "disabled": "Mati"
        case "needs_auth": "Perlu masuk. Isi token di header"
        default: "Gagal tersambung"
        }
    }
}
