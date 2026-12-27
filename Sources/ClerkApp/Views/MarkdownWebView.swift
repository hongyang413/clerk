import AppKit
import Observation
import SwiftUI
import WebKit

@MainActor
@Observable
final class MarkdownWebViewController {
    fileprivate weak var webView: WKWebView?

    func setFontScale(_ scale: Double) {
        let clamped = min(max(scale, 0.85), 1.40)
        webView?.evaluateJavaScript("window.clerkSetFontScale(\(clamped));", completionHandler: nil)
    }

    func find(_ query: String, completion: @escaping @MainActor (Int, Int) -> Void) {
        guard let webView else {
            completion(0, 0)
            return
        }
        guard let encoded = try? JSONEncoder().encode(query),
              let jsonLiteral = String(data: encoded, encoding: .utf8) else {
            completion(0, 0)
            return
        }
        webView.evaluateJavaScript("window.clerkFind(\(jsonLiteral));") { result, _ in
            let parsed = Self.parseFindResult(result)
            Task { @MainActor in
                completion(parsed.total, parsed.current)
            }
        }
    }

    func findStep(_ delta: Int, completion: @escaping @MainActor (Int, Int) -> Void) {
        guard let webView else {
            completion(0, 0)
            return
        }
        webView.evaluateJavaScript("window.clerkFindStep(\(delta));") { result, _ in
            let parsed = Self.parseFindResult(result)
            Task { @MainActor in
                completion(parsed.total, parsed.current)
            }
        }
    }

    func clearFind() {
        webView?.evaluateJavaScript("window.clerkClearFind();", completionHandler: nil)
    }

    private static func parseFindResult(_ result: Any?) -> (total: Int, current: Int) {
        guard let dict = result as? [String: Any] else { return (0, 0) }
        let total = (dict["total"] as? NSNumber)?.intValue ?? 0
        let current = (dict["current"] as? NSNumber)?.intValue ?? 0
        return (total, current)
    }
}

struct MarkdownWebView: NSViewRepresentable {
    let html: String
    let contentRevision: String
    let fontScale: Double
    let controller: MarkdownWebViewController
    let onSeekAudio: @MainActor (TimeInterval) -> Void
    let onSwitchTab: @MainActor (MarkdownPreviewTab) -> Void
    let onFinishLoad: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSeekAudio: onSeekAudio,
            onSwitchTab: onSwitchTab,
            onFinishLoad: onFinishLoad
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsBackForwardNavigationGestures = false
        controller.webView = webView

        context.coordinator.lastLoadedRevision = contentRevision
        context.coordinator.lastFontScale = fontScale
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        context.coordinator.onSeekAudio = onSeekAudio
        context.coordinator.onSwitchTab = onSwitchTab
        context.coordinator.onFinishLoad = onFinishLoad

        if context.coordinator.lastLoadedRevision != contentRevision {
            context.coordinator.lastLoadedRevision = contentRevision
            context.coordinator.lastFontScale = fontScale
            webView.loadHTMLString(html, baseURL: nil)
        } else if abs(context.coordinator.lastFontScale - fontScale) > 0.001 {
            context.coordinator.lastFontScale = fontScale
            controller.setFontScale(fontScale)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedRevision: String = ""
        var lastFontScale: Double = 1.0
        var onSeekAudio: @MainActor (TimeInterval) -> Void
        var onSwitchTab: @MainActor (MarkdownPreviewTab) -> Void
        var onFinishLoad: @MainActor () -> Void

        init(
            onSeekAudio: @escaping @MainActor (TimeInterval) -> Void,
            onSwitchTab: @escaping @MainActor (MarkdownPreviewTab) -> Void,
            onFinishLoad: @escaping @MainActor () -> Void
        ) {
            self.onSeekAudio = onSeekAudio
            self.onSwitchTab = onSwitchTab
            self.onFinishLoad = onFinishLoad
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFinishLoad()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if url.absoluteString == "about:blank", navigationAction.navigationType == .other {
                decisionHandler(.allow)
                return
            }

            if let scheme = url.scheme?.lowercased() {
                switch scheme {
                case "clerk-seek":
                    let rawSeconds = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if let seconds = Double(rawSeconds), seconds >= 0 {
                        onSeekAudio(seconds)
                    }
                    decisionHandler(.cancel)
                    return

                case "clerk-tab":
                    let target = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
                    if target == "dialogue" {
                        onSwitchTab(.dialogue)
                    } else if target == "summary" {
                        onSwitchTab(.summary)
                    }
                    decisionHandler(.cancel)
                    return

                case "http", "https", "mailto":
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return

                default:
                    decisionHandler(.cancel)
                    return
                }
            }

            decisionHandler(.cancel)
        }
    }
}
