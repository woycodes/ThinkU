import AppKit
import SwiftUI

private func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
}

enum Theme {
    static let background = dynamic(0xFAFAF9, 0x1E1F22)
    static let sidebar = dynamic(0xF0F0EE, 0x17181A)
    static let surface = dynamic(0xFFFFFF, 0x2A2C30)
    static let bubble = dynamic(0xEDEEF2, 0x303238)
    static let border = dynamic(0xDFDFDC, 0x3A3C41)
    static let accent = dynamic(0x0F766E, 0x2DD4BF)
    static let yellow = dynamic(0xE5A800, 0xFFCC1A)
    static let width: CGFloat = 760
}
