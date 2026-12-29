import SwiftUI

/// Everything on one settings page, under its title.
struct SettingsPage<Content: View>: View {
    let title: String
    let about: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 20, weight: .semibold))
                    Text(about).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 28)
        }
        .font(.system(size: 13))
    }
}

/// Rows in one rounded box, with lines between them.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        (self.title, self.note) = (title, note)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted) }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 14) }
                        row.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
            if let note { Text(note).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// A name and explanation at the left, a control at the right.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control

    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) {
        (self.title, self.detail) = (title, detail)
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control.layoutPriority(1)
        }
        .frame(minHeight: 26)
    }
}

/// A switch at the right edge of its row; its label may have a second line.
struct RowSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) { configuration.label }
            Spacer(minLength: 8)
            knob(configuration.isOn)
        }
        .contentShape(Rectangle())
        .onTapGesture { if enabled { configuration.isOn.toggle() } }
        .opacity(enabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }

    /// The system's own switch looks almost the same on and off in black and white.
    private func knob(_ isOn: Bool) -> some View {
        Capsule().fill(isOn ? Theme.ink : Theme.line).frame(width: 30, height: 18)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(isOn ? Theme.background : Theme.muted).frame(width: 14, height: 14).padding(2)
            }
            .animation(.snappy(duration: 0.15), value: isOn)
    }
}

/// A small word in a rounded box.
struct Badge: View {
    let text: String
    var color = Theme.muted

    init(_ text: String, color: Color = Theme.muted) { (self.text, self.color) = (text, color) }

    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Buttons of which one is on.
struct Segments<Value: Hashable>: View {
    @Binding var value: Value
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option, title in
                Button { value = option } label: {
                    Text(title).lineLimit(1).fixedSize().foregroundStyle(value == option ? Theme.ink : Theme.muted).padding(.horizontal, 12).frame(height: 26)
                }
                .buttonStyle(Ghost(filled: value == option, radius: 7))
                .accessibilityAddTraits(value == option ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
    }
}

/// An empty list, and what to do about it.
struct Nothing: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 24, weight: .light))
            Text(text).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .foregroundStyle(Theme.muted)
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

struct TrashButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "trash").foregroundStyle(Theme.muted).frame(width: 26, height: 26) }
            .buttonStyle(Ghost(radius: 7)).help(help).accessibilityLabel(help)
    }
}

extension Text {
    /// An example inside an empty field.
    static func hint(_ text: String) -> Text { Text(text).foregroundStyle(Theme.muted) }
}

extension View {
    /// A text field in its own box.
    func field() -> some View {
        textFieldStyle(.plain).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
    }

    /// A button label of the settings.
    func small() -> some View { font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 11).frame(height: 26) }
}
