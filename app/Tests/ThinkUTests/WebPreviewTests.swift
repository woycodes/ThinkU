import AppKit
import Network
import SwiftUI
import Testing
import WebKit
@testable import ThinkU

/// Counts connections to a local port.
private final class Door: @unchecked Sendable {
    private let lock = NSLock()
    private var knocks = 0
    private let listener = try! NWListener(using: .tcp, on: .any)
    var count: Int { lock.withLock { knocks } }

    func open() async -> UInt16 {
        listener.newConnectionHandler = { connection in
            self.lock.withLock { self.knocks += 1 }
            connection.cancel()
        }
        listener.start(queue: .global())
        while (listener.port?.rawValue ?? 0) == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        return listener.port!.rawValue
    }
}

@Test @MainActor func aPreviewedPageReachesNothingOutside() async throws {
    let door = Door()
    let port = await door.open()
    let base = "http://127.0.0.1:\(port)"
    let page = """
        <title>awal</title><img src="\(base)/a.png"><link rel=stylesheet href="\(base)/a.css"><iframe src="\(base)/f"></iframe>
        <script>document.title = 'jalan'; fetch('\(base)/x').catch(() => {}); navigator.sendBeacon('\(base)/b', 'x');
        new WebSocket('ws://127.0.0.1:\(port)'); setTimeout(() => { location.href = '\(base)/pindah' }, 300)</script>
        """
    // An ordinary web view does knock, so the count means something.
    let open = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    open.loadHTMLString(page, baseURL: nil)
    for _ in 0..<50 where door.count == 0 { try await Task.sleep(for: .milliseconds(100)) }
    #expect(door.count > 0)
    open.stopLoading()
    open.loadHTMLString("", baseURL: nil)
    try await Task.sleep(for: .seconds(1))
    let before = door.count

    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: WebPreview(html: page))
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.close() }
    func find(_ view: NSView) -> WKWebView? { view as? WKWebView ?? view.subviews.lazy.compactMap(find).first }
    for _ in 0..<50 where find(host)?.title != "jalan" { try await Task.sleep(for: .milliseconds(100)) }
    #expect(find(host)?.title == "jalan")
    try await Task.sleep(for: .seconds(1.5))
    #expect(door.count == before)
}
