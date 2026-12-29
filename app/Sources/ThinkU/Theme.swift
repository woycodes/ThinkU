import AppKit
import SwiftUI

private func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
}

/// Black and white, after the reactbits micro interactions; yellow only for the memory ring.
enum Theme {
    static let background = dynamic(0xFFFFFF, 0x0C0C0D)
    static let sidebar = dynamic(0xF6F6F5, 0x111113)
    static let surface = dynamic(0xF4F4F5, 0x19191B)
    static let raised = dynamic(0xE9E9EB, 0x242427)
    static let border = dynamic(0xE4E4E7, 0x29292D)
    static let line = dynamic(0xD4D4D8, 0x3A3A3F)
    static let ink = dynamic(0x141416, 0xF5F5F5)
    static let muted = dynamic(0x6E6E76, 0x8E8E95)
    static let yellow = dynamic(0xE5A800, 0xFFCC1A)
    static let warning = dynamic(0xC2410C, 0xFB923C)
    static let added = dynamic(0x15803D, 0x4ADE80)
    static let removed = dynamic(0xB91C1C, 0xF87171)
    static let codeKeyword = dynamic(0x7C3AED, 0xC4A7FF)
    static let codeString = dynamic(0x15803D, 0x9BD8A5)
    static let codeNumber = dynamic(0xB45309, 0xF5C272)
    static let width: CGFloat = 740
}

/// A flat button that only shows a background when hovered or `filled`.
struct Ghost: ButtonStyle {
    var filled = false
    var radius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        Hover(configuration: configuration, filled: filled, radius: radius)
    }

    private struct Hover: View {
        let configuration: Configuration
        let filled: Bool
        let radius: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .background(filled || (hovering && enabled) ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: radius))
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// The main action: ink on the background colour.
struct Solid: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration)
    }

    private struct Look: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundStyle(enabled ? Theme.background : Theme.muted)
                .background(enabled ? Theme.ink : Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

extension View {
    /// A label sized like the text buttons of the prompt bar.
    func chip() -> some View { padding(.horizontal, 10).frame(height: 32) }

    /// The inside of a popover list.
    func menu(width: CGFloat) -> some View {
        padding(8).frame(width: width).foregroundStyle(Theme.ink).presentationBackground(Theme.surface)
    }

    func card(radius: CGFloat = 16) -> some View {
        padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.border))
    }
}
