import SwiftUI
import WebKit

/// Shows a page the model wrote. It may run its own scripts but reaches nothing outside itself.
struct WebPreview: NSViewRepresentable {
    let html: String

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: String?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if action.navigationType == .linkActivated, let url, ["http", "https"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
                return .cancel
            }
            return url?.scheme == "about" ? .allow : .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.shown != html else { return }
        context.coordinator.shown = html
        let html = html
        Task {
            // Without the rules nothing is shown: the page must not load from or report to the internet.
            guard let rules = await Self.offline() else { return }
            view.configuration.userContentController.removeAllContentRuleLists()
            view.configuration.userContentController.add(rules)
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    static func offline() async -> WKContentRuleList? {
        let rules = ["https?", "wss?", "ftp", "file"].map { scheme in
            #"{"trigger":{"url-filter":"^\#(scheme)://"},"action":{"type":"block"}}"#
        }
        return try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "offline", encodedContentRuleList: "[\(rules.joined(separator: ","))]")
    }
}
