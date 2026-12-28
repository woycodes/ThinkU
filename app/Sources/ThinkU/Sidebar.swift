import SwiftUI
import ThinkUKit

/// Chat history as a branched menu: sections hang off a trunk and a bright line traces to the open chat.
struct Sidebar: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @State private var renaming: ChatSummary?
    @State private var deleting: ChatSummary?
    @State private var title = ""
    @State private var collapsed: Set<String> = []

    static let rowHeight: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Chat baru", icon: "square.and.pencil") { state.command(.newChat) }
                .padding(.top, 40)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groups, id: \.name) { group in
                        section(group.name, group.chats)
                    }
                }
                .padding(.top, 12)
                .padding(.horizontal, 10)
            }
            row("Setting", icon: "gearshape") { showSettings = true }
                .padding(.bottom, 10)
        }
        .background(Theme.sidebar)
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

    private func section(_ name: String, _ chats: [ChatSummary]) -> some View {
        let open = !collapsed.contains(name)
        let selected = chats.firstIndex { $0.id == state.currentChat?.id }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { collapsed.formSymmetricDifference([name]) }
            } label: {
                HStack {
                    Text(name).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected == nil ? Theme.muted : Theme.ink)
                    Spacer()
                    Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(open ? 0 : 180))
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
            }
            .buttonStyle(Ghost(radius: 8))

            if open {
                VStack(spacing: 0) {
                    ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
                        item(chat, selected: index == selected)
                    }
                }
                .padding(.leading, 26)
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        Trunk(rows: chats.count).stroke(Theme.line, lineWidth: 1.2)
                        if let selected {
                            Trace(end: Self.rowHeight * (CGFloat(selected) + 0.5))
                                .stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                                .animation(.snappy(duration: 0.3), value: selected)
                        }
                    }
                    .padding(.leading, 12)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func item(_ chat: ChatSummary, selected: Bool) -> some View {
        Button {
            if chat.id != state.currentChat?.id { state.command(.openChat(chatId: chat.id)) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "bubble.left").font(.system(size: 12))
                Text(chat.title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
                if state.isRunning(chat.id) { ProgressView().controlSize(.mini) }
            }
            .foregroundStyle(selected ? Theme.ink : Theme.muted)
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight - 4)
        }
        .buttonStyle(Ghost(filled: selected, radius: 9))
        .frame(height: Self.rowHeight)
        .contextMenu {
            Button("Ganti nama…") { title = chat.title; renaming = chat }
                .disabled(state.isRunning(chat.id))
            Button("Hapus…", role: .destructive) { deleting = chat }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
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
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18)
                Text(label).font(.system(size: 13, weight: .medium))
                Spacer()
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .buttonStyle(Ghost())
        .padding(.horizontal, 8)
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// Rounded elbow from the trunk into the row whose centre is at `middle`.
private func elbow(_ path: inout Path, middle: CGFloat) {
    let radius: CGFloat = 9
    path.addLine(to: CGPoint(x: 0, y: middle - radius))
    path.addQuadCurve(to: CGPoint(x: radius, y: middle), control: CGPoint(x: 0, y: middle))
    path.addLine(to: CGPoint(x: radius + 5, y: middle))
}

private struct Trunk: Shape {
    let rows: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for row in 0..<rows {
            let middle = Sidebar.rowHeight * (CGFloat(row) + 0.5)
            path.move(to: CGPoint(x: 0, y: row == 0 ? 0 : middle - Sidebar.rowHeight))
            elbow(&path, middle: middle)
        }
        return path
    }
}

/// The lit way from the section title down to the open chat.
private struct Trace: Shape {
    var end: CGFloat
    var animatableData: CGFloat {
        get { end }
        set { end = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        elbow(&path, middle: end)
        return path
    }
}
