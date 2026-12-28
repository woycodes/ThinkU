import SwiftUI
import ThinkUKit

struct Sidebar: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @State private var renaming: ChatSummary?
    @State private var deleting: ChatSummary?
    @State private var title = ""

    var body: some View {
        List(selection: selection) {
            ForEach(groups, id: \.name) { group in
                Section(group.name) {
                    ForEach(group.chats) { chat in
                        Text(chat.title).lineLimit(1).tag(chat.id)
                            .contextMenu {
                                Button("Ganti nama…") { title = chat.title; renaming = chat }
                                    .disabled(state.isRunning(chat.id))
                                Button("Hapus…", role: .destructive) { deleting = chat }
                            }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .safeAreaInset(edge: .top) {
            row("Chat baru", icon: "plus.circle.fill") { state.command(.newChat) }
        }
        .safeAreaInset(edge: .bottom) {
            row("Skill & Setelan", icon: "gearshape") { showSettings = true }
        }
        .alert("Ganti nama chat", isPresented: present($renaming), presenting: renaming) { chat in
            TextField("Nama", text: $title)
            Button("Simpan") { state.command(.renameChat(chatId: chat.id, title: title)) }
            Button("Batal", role: .cancel) {}
        }
        .confirmationDialog("Hapus chat ini?", isPresented: present($deleting), presenting: deleting) { chat in
            Button("Hapus permanen", role: .destructive) { state.command(.deleteChat(chatId: chat.id)) }
        } message: { chat in
            Text("“\(chat.title)” tidak bisa dikembalikan.")
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { state.currentChat?.id }, set: { id in
            if let id, id != state.currentChat?.id { state.command(.openChat(chatId: id)) }
        })
    }

    private var groups: [(name: String, chats: [ChatSummary])] {
        let calendar = Calendar.current
        func name(_ chat: ChatSummary) -> String {
            let date = Date(timeIntervalSince1970: Double(chat.updatedAt) / 1000)
            return calendar.isDateInToday(date) ? "Hari ini" : calendar.isDateInYesterday(date) ? "Kemarin" : "Sebelumnya"
        }
        return ["Hari ini", "Kemarin", "Sebelumnya"].compactMap { group in
            let chats = state.chats.filter { name($0) == group }
            return chats.isEmpty ? nil : (group, chats)
        }
    }

    private func row(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.sidebar)
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
