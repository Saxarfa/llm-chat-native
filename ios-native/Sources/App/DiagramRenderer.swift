import SwiftUI
import WebKit

/// Рисует схемы и рисунки ответа (`mermaid`, `svg`) тем же кодом, что сайт: `Resources/diagram.js` в невидимой странице.
/// Сети у страницы нет, в приложение возвращается только готовая картинка.
@MainActor
final class DiagramRenderer: NSObject, WKNavigationDelegate {
    static let shared = DiagramRenderer()

    struct Failure: Error {}

    private static let html = #"<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'"><body></body>"#
    /// Схема, над которой страница думает дольше, остаётся кодом.
    private static let patience: UInt64 = 15_000_000_000
    /// Страница с Mermaid занимает десятки мегабайт: без работы она закрывается.
    private static let rest: UInt64 = 30_000_000_000

    private var page: WKWebView?
    private var opened: CheckedContinuation<Void, Error>?
    private var last: Task<UIImage, Error>?
    private var closing: Task<Void, Never>?

    /// Ключ картинки и для ленты, и для просмотра (`ViewerItem.Source.attachment`).
    static func key(_ kind: DiagramKind, _ code: String, dark: Bool) -> String {
        "diagram:\(kind.rawValue):\(dark ? "dark" : "light"):\(code)"
    }

    /// Уже нарисованное: возврат к сессии не рисует заново и не дёргает ленту.
    static func ready(_ key: String) -> UIImage? { ImageStore.image(key + ":feed") }

    /// Значения нарисованных графиков: касание и таблица.
    private static var charts: [String: ChartValues] = [:]
    static func values(_ key: String) -> ChartValues? { charts[key] }

    /// Рисует по одной: страница общая.
    func draw(_ kind: DiagramKind, _ code: String, dark: Bool) async throws -> UIImage {
        let previous = last
        let task = Task { () throws -> UIImage in
            _ = await previous?.result
            let key = Self.key(kind, code, dark: dark)
            if let ready = Self.ready(key), kind != .chart || Self.charts[key] != nil { return ready }
            self.closing?.cancel()
            defer { self.closeLater() }
            let answer = try await self.ask(kind, code, dark: dark)
            let image = await Task.detached(priority: .userInitiated) { Self.decode(answer.png, width: answer.width, key: key) }.value
            guard let image else { throw Failure() }
            if let values = answer.values.flatMap({ try? JSONDecoder().decode(ChartValues.self, from: Data($0.utf8)) }) {
                if Self.charts.count > 100 { Self.charts.removeAll() }
                Self.charts[key] = values
            }
            return image
        }
        last = task
        return try await task.value
    }

    /// Картинка для ленты: в точках экрана — её настоящий размер, исходные байты остаются для просмотра.
    private nonisolated static func decode(_ text: String, width: Double, key: String) -> UIImage? {
        guard let data = Data(base64Encoded: text), let full = UIImage(data: data) else { return nil }
        ImageStore.put(data, key: key)
        let pixels = CGSize(width: full.size.width * full.scale, height: full.size.height * full.scale)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let side = max(pixels.width, pixels.height) * min(1, 1200 / pixels.width)
        guard let small = ImageStore.downsample(data, maxPixel: side)?.cgImage else { return nil }
        let image = UIImage(cgImage: small, scale: CGFloat(small.width) / CGFloat(width), orientation: .up)
        ImageStore.put(image, key: key + ":feed")
        return image
    }

    private struct Answer { let png: String; let width: Double; let values: String? }

    /// Ответ страницы или конец терпения — что раньше.
    @MainActor
    private final class Reply {
        private var waiting: CheckedContinuation<Answer, Error>?
        init(_ continuation: CheckedContinuation<Answer, Error>) { waiting = continuation }
        var open: Bool { waiting != nil }

        func finish(_ result: Result<Answer, Error>) {
            let current = waiting
            waiting = nil
            current?.resume(with: result)
        }
    }

    private func ask(_ kind: DiagramKind, _ code: String, dark: Bool) async throws -> Answer {
        let page = try await open()
        return try await withCheckedThrowingContinuation { continuation in
            let reply = Reply(continuation)
            let limit = Task {
                try? await Task.sleep(nanoseconds: Self.patience)
                guard !Task.isCancelled, reply.open else { return }
                close()
                reply.finish(.failure(Failure()))
            }
            page.callAsyncJavaScript("return await drawDiagram(kind, code, dark)",
                                     arguments: ["kind": kind.rawValue, "code": code, "dark": dark],
                                     in: nil, in: .page) { result in
                limit.cancel()
                reply.finish(result.flatMap { value in
                    guard let made = value as? [String: Any], let png = made["png"] as? String,
                          let width = (made["width"] as? NSNumber)?.doubleValue, width > 0 else { return .failure(Failure()) }
                    return .success(Answer(png: png, width: width, values: made["values"] as? String))
                })
            }
        }
    }

    // MARK: - Страница

    private func open() async throws -> WKWebView {
        if let page { return page }
        guard let file = Bundle.main.url(forResource: "diagram", withExtension: "js"),
              let script = await Task.detached(priority: .userInitiated, operation: { try? String(contentsOf: file, encoding: .utf8) }).value
        else { throw Failure() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let made = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 1000), configuration: configuration)
        made.navigationDelegate = self
        made.isUserInteractionEnabled = false
        made.accessibilityElementsHidden = true
        // Страница вне окна засыпает: она стоит под экраном приложения, её не видно.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        scenes.compactMap(\.keyWindow).first?.insertSubview(made, at: 0)
        page = made
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                opened = continuation
                made.loadHTMLString(Self.html, baseURL: nil)
            }
        } catch {
            close()
            throw error
        }
        return made
    }

    private func closeLater() {
        closing?.cancel()
        closing = Task {
            try? await Task.sleep(nanoseconds: Self.rest)
            if !Task.isCancelled { close() }
        }
    }

    private func close() {
        page?.navigationDelegate = nil
        page?.removeFromSuperview()
        page = nil
        finish(.failure(Failure()))
    }

    private func finish(_ result: Result<Void, Error>) {
        let waiting = opened
        opened = nil
        waiting?.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { close() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { close() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close() }
}
