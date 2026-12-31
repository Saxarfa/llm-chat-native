import Observation
import SwiftUI
import WebKit

/// Страница одного примера «Агента». Сети, хранилища и переходов у неё нет, из неё приходит только высота или сбой.
@MainActor
@Observable
final class AgentVisualPage {
    private(set) var height: CGFloat?
    private(set) var failed = false
    private(set) var view: WKWebView?
    /// Пример развёрнут: его высота ленте не нужна.
    @ObservationIgnored var large = false
    @ObservationIgnored private var html = ""
    @ObservationIgnored private var dark = true
    @ObservationIgnored private var limit: Task<Void, Never>?
    @ObservationIgnored private var guardian: Guardian?
    /// Измеренные высоты: пример, созданный заново, сразу стоит в своём размере, и лента не прыгает.
    private static var heights: [String: CGFloat] = [:]

    static func known(_ html: String) -> CGFloat? { heights[html] }

    /// Страница та же — её состояние остаётся.
    func show(_ html: String, dark: Bool, again: Bool = false) {
        guard again || view == nil || html != self.html || dark != self.dark else { return }
        close()
        self.html = html
        self.dark = dark
        height = Self.heights[html]
        failed = false
        guard let page = AgentVisual.page(html, dark: dark) else {
            failed = true
            return
        }
        let guardian = Guardian(self)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(guardian, name: "visual")
        // Оболочка сайта сообщает размер родительской рамке; здесь родитель — сама страница.
        let relay = "addEventListener('message', e => { if (e.source === window && (e.data === 'error' || Number.isFinite(e.data))) webkit.messageHandlers.visual.postMessage(e.data) })"
        configuration.userContentController.addUserScript(WKUserScript(source: relay, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let made = WKWebView(frame: .zero, configuration: configuration)
        made.navigationDelegate = guardian
        made.isOpaque = false
        made.backgroundColor = .clear
        made.scrollView.backgroundColor = .clear
        made.scrollView.contentInsetAdjustmentBehavior = .never
        made.scrollView.scrollsToTop = false
        made.scrollView.bounces = false
        made.allowsLinkPreview = false
        self.guardian = guardian
        view = made
        made.loadHTMLString(page, baseURL: nil)
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, !self.measured else { return }
            self.fail()
        }
    }

    func restart() { show(html, dark: dark, again: true) }

    func close() {
        limit?.cancel()
        limit = nil
        measured = false
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "visual")
        view?.navigationDelegate = nil
        view?.stopLoading()
        view?.removeFromSuperview()
        if view != nil { view = nil }
        guardian = nil
    }

    @ObservationIgnored private var measured = false

    private func fail() {
        close()
        failed = true
    }

    fileprivate func heard(_ body: Any) {
        if body as? String == "error" { return fail() }
        guard let size = AgentVisual.size(body) else { return }
        measured = true
        limit?.cancel()
        guard !large else { return }
        let next = CGFloat(size)
        Self.heights[html] = next
        if height != next { height = next }
    }

    /// Память страницы забрала система.
    fileprivate func lost() { if measured { restart() } else { fail() } }

    /// Принимает сообщения и не пускает страницу никуда, кроме неё самой.
    private final class Guardian: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private weak var page: AgentVisualPage?
        private var loaded = false

        init(_ page: AgentVisualPage) { self.page = page }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            page?.heard(message.body)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let first = !loaded && action.navigationType == .other
            loaded = true
            decisionHandler(first ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { page?.lost() }
    }
}

/// Место для страницы: одна и та же стоит то в ленте, то на весь экран, поэтому пример не начинается заново.
struct AgentVisualHost: UIViewRepresentable {
    let view: WKWebView
    let scrolls: Bool

    final class Box: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.forEach { $0.frame = bounds }
        }
    }

    func makeUIView(context: Context) -> Box {
        let box = Box()
        box.clipsToBounds = true
        return box
    }

    func updateUIView(_ box: Box, context: Context) {
        if view.superview !== box {
            box.addSubview(view)
            box.setNeedsLayout()
        }
        view.scrollView.isScrollEnabled = scrolls
    }
}
