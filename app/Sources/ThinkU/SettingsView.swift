import AppKit
import SwiftUI
import ThinkUKit

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: SkillInfo?

    var body: some View {
        VStack(alignment: .leading) {
            Form {
                Section("Skill") {
                    if state.skills.isEmpty {
                        Text("Seret file .md atau folder berisi SKILL.md ke sini.").foregroundStyle(.secondary)
                    }
                    ForEach(state.skills) { skill in
                        HStack {
                            Toggle(isOn: Binding(get: { skill.enabled }, set: { state.command(.setSkillEnabled(name: skill.name, enabled: $0)) })) {
                                Text(skill.name)
                                Text(skill.description).lineLimit(2)
                            }
                            Button { deleting = skill } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    Button("Pasang skill…", action: choose)
                }
                Section("Panjang konteks per model") {
                    ForEach(state.models) { model in
                        Picker(model.name, selection: Binding(get: { model.numCtx }, set: { state.command(.setNumCtx(model: model.name, numCtx: $0)) })) {
                            ForEach([8192, 16384, 32768, 65536, 131072], id: \.self) { Text("\($0 / 1024)k").tag($0) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let banner = state.errorBanner { Text(banner.message).foregroundStyle(.orange) }
                Spacer()
                Button("Selesai") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 540, height: 480)
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach { state.command(.installSkill(path: $0.path)) }
            return !urls.isEmpty
        }
        .confirmationDialog("Hapus skill ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { skill in
            Button("Hapus permanen", role: .destructive) { state.command(.deleteSkill(name: skill.name)) }
        } message: { skill in
            Text("Skill “\(skill.name)” akan dihapus dari ThinkU.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Pasang"
        if panel.runModal() == .OK {
            panel.urls.forEach { state.command(.installSkill(path: $0.path)) }
        }
    }
}
