import SwiftUI
import WebKit

/// Подсказки поиска Google под ответом Gemini, как `GoogleSuggestions.tsx`: HTML Google без изменений и без скриптов,
/// ссылки открываются в браузере.
struct GoogleSuggestions: View {
    let steps: [WebStep]

    var body: some View {
        let list = steps.compactMap(\.suggestions).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        ForEach(list, id: \.self) { SuggestionsFrame(html: $0) }
    }
}

private struct SuggestionsFrame: View {
    let html: String
    @State private var height: CGFloat

    init(html: String) {
        self.html = html
        _height = State(initialValue: SuggestionsWebView.heights[html] ?? 1)
    }

    var body: some View {
        SuggestionsWebView(html: html, height: $height).frame(height: height)
    }
}

private struct SuggestionsWebView: UIViewRepresentable {
    let html: String
    @Binding var height: CGFloat
    /// Измеренные высоты: полоса, созданная заново, сразу стоит в своём размере, и ряд значков под ней не прыгает.
    static var heights: [String: CGFloat] = [:]

    func makeCoordinator() -> Coordinator { Coordinator(html: html, height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.navigationDelegate = context.coordinator
        context.coordinator.load(view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let html: String
        private let height: Binding<CGFloat>

        init(html: String, height: Binding<CGFloat>) {
            self.html = html
            self.height = height
        }

        func load(_ view: WKWebView) {
            let head = "<!doctype html><meta name=\"viewport\" content=\"width=device-width\"><meta name=\"color-scheme\" content=\"light dark\">"
            view.loadHTMLString(head + "<style>body{margin:0}</style>" + html, baseURL: nil)
        }

        /// После долгого фона iOS закрывает страницу — полоса оставалась пустой.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Скрипты страницы выключены, запрос самого приложения выполняется.
            webView.evaluateJavaScript("document.body.offsetHeight") { [html, height] value, _ in
                guard let value = value as? NSNumber else { return }
                let measured = max(1, CGFloat(value.doubleValue))
                SuggestionsWebView.heights[html] = measured
                height.wrappedValue = measured
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            if url.scheme == "https" { UIApplication.shared.open(url) }
        }
    }
}
