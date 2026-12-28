import AppKit
import SwiftUI
import Testing
import ThinkUKit
@testable import ThinkU

/// Off screen, so it never takes the keyboard from whoever is using the Mac.
private final class Offscreen: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private final class Sent { var commands: [String] = [] }

/// Clicks down the whole history column with real mouse events and reports what reached the app.
@MainActor private func clickEverywhere(current: String) throws -> [String] {
    let sent = Sent()
    let state = AppState { command in
        let line = String(decoding: command.json(), as: UTF8.self)
        MainActor.assumeIsolated { sent.commands.append(line) }
    }
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let chats = [("c0", "null"), ("c1", "\"/kerja/web\""), ("c2", "null"), ("c3", "\"/kerja/api\"")]
        .map { "{\"id\":\"\($0.0)\",\"title\":\"Chat \($0.0)\",\"updated_at\":\(now),\"workdir\":\($0.1)}" }.joined(separator: ",")
    state.apply(try CoreEvent.decode(Data("{\"type\":\"chats\",\"chats\":[\(chats)]}".utf8)))
    state.apply(try CoreEvent.decode(Data("{\"type\":\"chat\",\"chat\":{\"id\":\"\(current)\",\"title\":\"x\",\"updated_at\":\(now),\"messages\":[]}}".utf8)))
    sent.commands = []

    NSApplication.shared.setActivationPolicy(.accessory)
    let window = Offscreen(contentRect: NSRect(x: -4000, y: -4000, width: 900, height: 600),
                           styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: RootView().environment(state).frame(width: 900, height: 600))
    window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
    window.orderFrontRegardless()
    defer { window.close() }
    func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    spin(1)
    var number = 0
    // Bottom up: clicking a section title folds what is below it, which has been clicked by then.
    for y in stride(from: CGFloat(360), to: 40, by: -9) {
        number += 1
        let point = NSPoint(x: 100, y: window.contentView!.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            spin(0.04)
        }
    }
    return sent.commands
}

@Test @MainActor func everyHistoryRowAnswersToTheMouse() throws {
    for current in ["c0", "c3"] {
        let commands = try clickEverywhere(current: current)
        for chat in ["c0", "c1", "c2", "c3"] where chat != current {
            #expect(commands.contains { $0.contains("open_chat") && $0.contains("\"\(chat)\"") }, "\(chat) tidak bisa diklik saat \(current) terbuka")
        }
    }
}
