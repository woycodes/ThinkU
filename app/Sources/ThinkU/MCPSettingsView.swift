import SwiftUI
import ThinkUKit

struct MCPSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var name = ""
    @State private var target = ""
    @State private var secrets = ""
    @State private var json = ""
    @State private var deleting: MCPServer?

    @State private var pastes = false

    var body: some View {
        SettingsPage(title: "MCP", about: "Server yang memberi AI alat tambahan, misalnya GitHub atau basis data. Setiap pemakaian alat tetap minta izin.") {
            if !state.mcp.isEmpty {
                SettingsGroup("Terpasang") {
                    ForEach(state.mcp) { server in row(server) }
                    Button { state.command(.listMCP) } label: { Text("Periksa lagi").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                }
            }
            Segments(value: $pastes, options: [(false, "Isi formulir"), (true, "Tempel JSON")])
            if pastes { paste } else { form }
        }
        .toggleStyle(RowSwitch())
        .confirmationDialog("Hapus server ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { server in
            Button("Hapus", role: .destructive) { state.command(.deleteMCP(name: server.name)) }
        } message: { server in
            Text("“\(server.name)” beserta kunci yang tersimpan akan dihapus dari ThinkU.")
        }
    }

    private func row(_ server: MCPServer) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { server.enabled }, set: { state.command(.setMCPEnabled(name: server.name, enabled: $0)) })) {
                HStack(spacing: 7) {
                    Circle().fill(color(server.status)).frame(width: 7, height: 7)
                    Text(server.name).fontWeight(.medium)
                    Text(label(server.status)).font(.caption).foregroundStyle(Theme.muted)
                }
                Text(server.target).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                if !server.error.isEmpty { Text(server.error).font(.caption).foregroundStyle(Theme.warning).lineLimit(3) }
            }
            TrashButton(help: "Hapus server") { deleting = server }
        }
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "connected": Theme.added
        case "checking", "pending", "disabled": Theme.muted
        default: Theme.warning
        }
    }

    private var form: some View {
        SettingsGroup("Tambah server", note: "Perintah dijalankan di Mac ini dengan hak akses Anda. Tambahkan hanya server yang Anda percaya.") {
            SettingsRow("Nama") { TextField("Nama", text: $name, prompt: .hint("github")).field().frame(width: 320) }
            SettingsRow("Perintah atau alamat") {
                TextField("Perintah atau alamat", text: $target, prompt: .hint("npx -y nama-paket, atau https://…")).field().frame(width: 320)
            }
            SettingsRow(isWeb ? "Header" : "Variabel", isWeb ? "Nama: nilai, satu per baris" : "NAMA=nilai, satu per baris") {
                TextField("Kunci", text: $secrets, prompt: .hint("Boleh kosong"), axis: .vertical).lineLimit(1...5).field().frame(width: 320)
            }
            HStack {
                Spacer()
                Button {
                    state.command(.addMCP(json: MCPServer.json(name: name, target: target, secrets: secrets)))
                    (name, target, secrets) = ("", "", "")
                } label: { Text("Tambah server").small() }
                    .buttonStyle(Solid())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || target.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var paste: some View {
        SettingsGroup("Tambah dari JSON", note: "Format yang sama dengan Claude Desktop. Tambahkan hanya server yang Anda percaya.") {
            TextField("JSON", text: $json, prompt: .hint(#"{"mcpServers": {…}}"#), axis: .vertical)
                .font(.system(size: 12, design: .monospaced)).lineLimit(6...12).field()
            HStack {
                Spacer()
                Button {
                    state.command(.addMCP(json: json))
                    json = ""
                } label: { Text("Tambah").small() }
                    .buttonStyle(Solid()).disabled(json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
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
