import AppKit
import SwiftUI
import ThinkUKit

struct SkillSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var deleting: SkillInfo?
    @State private var dropping = false

    var body: some View {
        SettingsPage(title: "Skill", about: "Petunjuk tambahan untuk AI, dari file .md. Panggil dengan / di kotak pesan.") {
            if !state.skills.isEmpty {
                SettingsGroup("Terpasang") {
                    ForEach(state.skills) { skill in
                        HStack(spacing: 10) {
                            Toggle(isOn: Binding(get: { skill.enabled }, set: { state.command(.setSkillEnabled(name: skill.name, enabled: $0)) })) {
                                Text(skill.name).fontWeight(.medium)
                                Text(skill.description).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                            }
                            TrashButton(help: "Hapus skill") { deleting = skill }
                        }
                    }
                }
            }
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down").font(.system(size: 22, weight: .light))
                Text("Seret file .md atau folder berisi SKILL.md ke sini").multilineTextAlignment(.center)
                Button(action: choose) { Text("Pilih file…").small() }.buttonStyle(Ghost(filled: true, radius: 8)).foregroundStyle(Theme.ink)
            }
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity).padding(.vertical, 26)
            .background(dropping ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        }
        .toggleStyle(RowSwitch())
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach { state.command(.installSkill(path: $0.path)) }
            return !urls.isEmpty
        } isTargeted: { dropping = $0 }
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
