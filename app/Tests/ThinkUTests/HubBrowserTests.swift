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

/// Finds a model with the mouse and presses its first download button.
@Test @MainActor func aModelCanBeOpenedAndDownloadedWithTheMouse() async throws {
    let sent = Sent()
    let state = AppState { command in
        let line = String(decoding: command.json(), as: UTF8.self)
        MainActor.assumeIsolated { sent.commands.append(line) }
    }
    state.settings = .models
    state.browsesHub = true
    NSApplication.shared.setActivationPolicy(.accessory)
    let window = Offscreen(contentRect: NSRect(x: -4000, y: -4000, width: 820, height: 600),
                           styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: SettingsView().environment(state).ignoresSafeArea())
    window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
    window.orderFrontRegardless()
    defer { window.close() }
    func click(_ x: CGFloat, _ y: CGFloat) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.contentView!.frame.height - y), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            try await Task.sleep(for: .milliseconds(40))
        }
    }
    func event(_ json: String) throws { state.apply(try CoreEvent.decode(Data(json.utf8))) }

    try await Task.sleep(for: .seconds(1))
    #expect(sent.commands.contains { $0.contains("search_hub") }, "browser harus langsung mencari")
    try event(#"{"type":"hub","request":1,"models":[{"id":"u/X-GGUF","downloads":1,"likes":2,"params":3,"context_length":4096,"tools":true,"vision":false,"gated":false,"updated":"2026-12-01"}],"next":null,"error":null}"#)
    try await Task.sleep(for: .milliseconds(500))
    for y in stride(from: CGFloat(240), to: 330, by: 15) where !sent.commands.contains(where: { $0.contains("hub_files") }) {
        try await click(450, y)
    }
    #expect(sent.commands.contains { $0.contains("hub_files") && $0.contains("u/X-GGUF") }, "baris model tidak bisa dibuka")
    try event(#"{"type":"hub_files","id":"u/X-GGUF","files":[{"tag":"Q4_K_M","size_bytes":5}],"error":null}"#)
    try await Task.sleep(for: .milliseconds(500))
    for y in stride(from: CGFloat(320), to: 480, by: 10) where state.pulls.isEmpty {
        for x in [CGFloat(715), 730, 745] where state.pulls.isEmpty { try await click(x, y) }
    }
    #expect(sent.commands.contains { $0.contains("pull_model") && $0.contains("hf.co/u/X-GGUF:Q4_K_M") }, "tombol unduh tidak bekerja")
}
