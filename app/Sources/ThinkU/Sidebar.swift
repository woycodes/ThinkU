import SwiftUI
import ThinkUKit

struct Sidebar: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @State private var renaming: ChatSummary?
    @State private var deleting: ChatSummary?
    @State private var title = ""
    @State private var collapsed: Set<String> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.name) { group in
                    header(group.name)
                    if !collapsed.contains(group.name) { branch(group.chats) }
                }
            }
            .padding(.horizontal, 12)
        }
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

    private func header(_ name: String) -> some View {
        Button {
            withAnimation(.snappy) { collapsed.formSymmetricDifference([name]) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.caption2)
                    .rotationEffect(.degrees(collapsed.contains(name) ? 0 : 90))
                Text(name).font(.caption).fontWeight(.semibold)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Chats of one group hanging off a trunk; the path to the open chat is lit.
    private func branch(_ chats: [ChatSummary]) -> some View {
        let selected = chats.firstIndex { $0.id == state.currentChat?.id }
        return ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
            Button {
                if chat.id != state.currentChat?.id { state.command(.openChat(chatId: chat.id)) }
            } label: {
                HStack(spacing: 0) {
                    BranchLines(last: index == chats.count - 1,
                                trunk: selected.map { index < $0 } ?? false,
                                elbow: index == selected)
                        .frame(width: 22)
                    HStack {
                        Text(chat.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if state.isRunning(chat.id) { ProgressView().controlSize(.mini) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(index == selected ? Theme.bubble : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Ganti nama…") { title = chat.title; renaming = chat }
                    .disabled(state.isRunning(chat.id))
                Button("Hapus…", role: .destructive) { deleting = chat }
            }
        }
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

private struct BranchLines: View {
    let last, trunk, elbow: Bool

    var body: some View {
        Canvas { context, size in
            let x: CGFloat = 8, middle = size.height / 2, radius: CGFloat = 7
            var turn = Path()
            turn.move(to: CGPoint(x: x, y: 0))
            turn.addLine(to: CGPoint(x: x, y: middle - radius))
            turn.addQuadCurve(to: CGPoint(x: x + radius, y: middle), control: CGPoint(x: x, y: middle))
            turn.addLine(to: CGPoint(x: size.width - 2, y: middle))
            var rest = Path()
            rest.move(to: CGPoint(x: x, y: middle - radius))
            rest.addLine(to: CGPoint(x: x, y: size.height))
            let lit = GraphicsContext.Shading.color(Theme.yellow)
            let dim = GraphicsContext.Shading.color(Theme.border)
            if !last { context.stroke(rest, with: trunk ? lit : dim, lineWidth: 1.5) }
            context.stroke(turn, with: elbow ? lit : dim, lineWidth: 1.5)
            if trunk {
                // The lit path passes through on its way to a chat further down.
                var through = Path()
                through.move(to: CGPoint(x: x, y: 0))
                through.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(through, with: lit, lineWidth: 1.5)
            }
        }
    }
}
