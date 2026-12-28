import Foundation
import PDFKit

/// Поиск в интернете и чтение страниц для модели телефона. По порядку: ПК (его настройки поиска), Tavily с телефона,
/// Википедия. Страницы читает ПК, без него — сам телефон по тем же правилам: только адреса из интернета.
struct PhoneWeb {
    /// Откуда искать.
    struct Settings {
        var api: APIClient?
        var provider = "searxng"
        var searxng = ""
        var tavily = ""
        var blacklist = ""
        var limit = 6

        init(api: APIClient?, shared: [String: Any]) {
            self.api = api
            provider = ChatConfig.text(shared["searchProvider"]) ?? "searxng"
            searxng = ChatConfig.text(shared["searxngUrl"]) ?? "http://127.0.0.1:8080"
            tavily = (shared["tavilyApiKey"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            blacklist = (shared["searchBlacklist"] as? String) ?? ""
            limit = min(8, max(3, (shared["searchMaxResults"] as? NSNumber)?.intValue ?? 6))
        }
    }

    /// Страница: заголовок, адрес, места по вопросу.
    struct Page {
        var title: String
        var url: String
        var content: String
        var date: String?
    }

    let settings: Settings
    private let silence = Silence()

    /// ПК замолчал посреди ответа: дальше его не ждут ни поиск, ни страницы. Одно на все копии.
    private final class Silence: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false

        var isOn: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        /// Нет связи или вышло время; отказ с кодом — это ответ, ПК на месте.
        func note(_ error: Error) {
            guard (error as? APIError)?.status == 0 else { return }
            lock.lock()
            stored = true
            lock.unlock()
        }
    }

    init(settings: Settings) { self.settings = settings }

    // MARK: - Поиск

    func search(_ query: String) async throws -> [WebHit] {
        var failure: Error?
        if let api = settings.api, !silence.isOn {
            do {
                return try await fromComputer(api, query)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                silence.note(error)
                failure = error
            }
        }
        if !settings.tavily.isEmpty {
            do {
                return try await fromTavily(query)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
            }
        }
        do {
            return try await fromWikipedia(query)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw failure ?? error
        }
    }

    private func fromComputer(_ api: APIClient, _ query: String) async throws -> [WebHit] {
        let body: [String: Any] = ["query": query, "provider": settings.provider, "searxng_url": settings.searxng,
                                   "tavily_api_key": settings.tavily, "blacklist": settings.blacklist, "limit": settings.limit]
        let json = try await api.json("/api/web/search", method: "POST", body: body, timeout: 20)
        return hits(json["results"])
    }

    private func fromTavily(_ query: String) async throws -> [WebHit] {
        var request = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["api_key": settings.tavily, "query": query, "max_results": settings.limit, "search_depth": "basic",
                                   "include_answer": false, "include_published_date": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await fetch(request, problem: "Поиск Tavily не выполнен. Проверьте ключ и подключение.")
        return hits(json["results"])
    }

    /// Википедия на языке вопроса: до трёх статей с началом текста.
    func fromWikipedia(_ query: String) async throws -> [WebHit] {
        let russian = query.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
        var parts = URLComponents(string: "https://\(russian ? "ru" : "en").wikipedia.org/w/api.php")!
        parts.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                            URLQueryItem(name: "generator", value: "search"), URLQueryItem(name: "gsrsearch", value: query),
                            URLQueryItem(name: "gsrlimit", value: "3"), URLQueryItem(name: "prop", value: "extracts|info"),
                            URLQueryItem(name: "exintro", value: "1"), URLQueryItem(name: "explaintext", value: "1"),
                            URLQueryItem(name: "exlimit", value: "3"), URLQueryItem(name: "inprop", value: "url")]
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 12
        request.setValue("LLMChat-iOS", forHTTPHeaderField: "User-Agent")
        let json = try await fetch(request, problem: "Поиск недоступен. Проверьте интернет.")
        let pages = ChatConfig.dict(ChatConfig.dict(json["query"])["pages"]).values.compactMap { $0 as? [String: Any] }
        return pages.sorted { Self.order($0) < Self.order($1) }.compactMap { page in
            guard let raw = page["fullurl"] as? String, let url = WebAddress.normalized(raw),
                  let text = page["extract"] as? String, !text.isEmpty else { return nil }
            return WebHit(title: (page["title"] as? String) ?? url, url: url, content: String(text.prefix(1800)))
        }
    }

    private static func order(_ page: [String: Any]) -> Int { (page["index"] as? NSNumber)?.intValue ?? 0 }

    private func hits(_ value: Any?) -> [WebHit] {
        ((value as? [[String: Any]]) ?? []).compactMap(WebHit.init(json:))
            .filter { !WebAddress.isBlocked($0.url, blacklist: settings.blacklist) }
    }

    private func fetch(_ request: URLRequest, problem: String) async throws -> [String: Any] {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(status: 0, message: problem) }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch let error as APIError {
            throw error
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw APIError(status: 0, message: problem)
        }
    }

    // MARK: - Чтение

    /// Сколько знаков страницы отдать и как долго её ждать.
    func read(_ url: String, focus: String, limit: Int, timeout: TimeInterval = 24) async throws -> Page {
        guard let address = WebAddress.normalized(url) else { throw APIError(status: 0, message: "Некорректный URL источника") }
        guard !WebAddress.isBlocked(address, blacklist: settings.blacklist) else {
            throw APIError(status: 0, message: "Источник исключён фильтром веб-поиска")
        }
        if let api = settings.api, !silence.isOn {
            do {
                // Длиннее 600 знаков ПК вопрос не примет.
                let body: [String: Any] = ["url": address, "focus": String(focus.prefix(500)), "limit": limit, "blacklist": settings.blacklist]
                let json = try await api.json("/api/web/read", method: "POST", body: body, timeout: timeout)
                let text = (json["content"] as? String) ?? ""
                guard !text.isEmpty else { throw APIError(status: 502, message: "Страница не содержит доступного текста") }
                return Page(title: ChatConfig.text(json["title"]) ?? address, url: ChatConfig.text(json["resolved_url"]) ?? address,
                            content: text, date: ChatConfig.text(json["published_date"]))
            } catch let error as APIError where error.status == 502 || error.status == 403 {
                // Сервер страницу пробовал — второй раз то же самое не пробуем.
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // ПК без этого запроса или без связи — читает сам телефон.
                silence.note(error)
            }
        }
        return try await readHere(address, focus: focus, limit: limit, timeout: timeout)
    }

    private func readHere(_ address: String, focus: String, limit: Int, timeout: TimeInterval) async throws -> Page {
        var target = address
        for _ in 0..<5 {
            guard let url = URL(string: target), let host = url.host else { throw APIError(status: 0, message: "Некорректный URL источника") }
            let open = await Task.detached(priority: .userInitiated) { WebAddress.resolvesPublicly(host) }.value
            guard open else { throw APIError(status: 0, message: "Локальные и служебные адреса недоступны для веб-поиска") }
            var request = URLRequest(url: url)
            request.timeoutInterval = min(timeout, 15)
            request.setValue("Mozilla/5.0 (compatible; LLMChat/2.0; public-page reader)", forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml,application/pdf,text/plain;q=0.9", forHTTPHeaderField: "Accept")
            let answer = try await PageLoader.load(request)
            if (300..<400).contains(answer.status), let clean = answer.location.flatMap({ WebAddress.redirect($0, from: url) }) {
                guard !WebAddress.isBlocked(clean, blacklist: settings.blacklist) else {
                    throw APIError(status: 0, message: "Источник перенаправил на исключённый домен")
                }
                target = clean
                continue
            }
            guard (200..<300).contains(answer.status) else {
                throw APIError(status: 0, message: "Источник недоступен (HTTP \(answer.status)); выбери другую страницу")
            }
            let current = target
            return try await Task.detached(priority: .userInitiated) {
                let page = try Self.page(answer.data, type: answer.type)
                return Page(title: page.title.isEmpty ? current : page.title, url: current,
                            content: PhoneSearch.evidence(page.text, focus: focus, limit: limit), date: page.date)
            }.value
        }
        throw APIError(status: 0, message: "Слишком много перенаправлений")
    }

    /// Текст страницы: HTML, простой текст или PDF (до 12 страниц).
    static func page(_ data: Data, type: String) throws -> PageText {
        let kind = type.lowercased()
        var page = PageText()
        if kind.contains("pdf") {
            guard let document = PDFDocument(data: data), !document.isLocked else { throw APIError(status: 0, message: "PDF защищён паролем") }
            page.title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? ""
            page.text = (0..<min(12, document.pageCount)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n\n")
        } else if kind.contains("html") {
            page = PageText.parse(PageText.decode(data, contentType: type))
        } else if kind.contains("text/plain") {
            page.text = PageText.decode(data, contentType: type)
        } else {
            throw APIError(status: 0, message: "Этот формат страницы не поддерживается (нужен HTML, текст или PDF)")
        }
        page.text = String(page.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80_000))
        let start = page.text.prefix(500).lowercased()
        let guarded = ["checking your browser", "verify you are human", "just a moment", "enable javascript and cookies"]
            .contains { start.contains($0) } && page.text.count < 1600
        guard page.text.count >= 80, !guarded else {
            throw APIError(status: 0, message: "Страница не содержит доступного текста или защищена проверкой браузера")
        }
        return page
    }
}

/// Загрузка одной страницы: без cookies и без перехода по адресам — каждый следующий адрес сперва проверяется. Ответ отдаётся,
/// только если соединение шло в интернет (`WebAddress.cameFromInternet`): страница домашней сети до модели не дойдёт.
final class PageLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Answer {
        var status = 0
        var type = ""
        var location: String?
        var data = Data()
    }

    private static let maxBytes = 2_000_000

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        // Вся страница целиком: сайт, который отдаёт по байту, ответ не задержит.
        configuration.timeoutIntervalForResource = 20
        return configuration
    }

    private let lock = NSLock()
    private let trusts: ([WebAddress.Connection]) -> Bool
    private var waiting: CheckedContinuation<Answer, Error>?
    private var task: URLSessionDataTask?
    private var cancelled = false
    // Дальше — только из очереди сессии: она последовательная, и сведения о соединении приходят раньше конца загрузки.
    private var answer = Answer()
    private var connections: [WebAddress.Connection] = []
    private var failure: APIError?

    /// `trusts` подменяют тесты: их сервер — на этой же машине.
    init(trusts: @escaping ([WebAddress.Connection]) -> Bool = WebAddress.cameFromInternet) {
        self.trusts = trusts
    }

    static func load(_ request: URLRequest) async throws -> Answer { try await PageLoader().load(request) }

    func load(_ request: URLRequest) async throws -> Answer {
        let session = URLSession(configuration: Self.configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiting = continuation
                let task = session.dataTask(with: request)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock()
            cancelled = true
            let task = self.task
            lock.unlock()
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            answer.status = http.statusCode
            answer.type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            answer.location = http.value(forHTTPHeaderField: "Location")
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, (200..<300).contains(answer.status) else { return }
        answer.data.append(data)
        if answer.data.count > Self.maxBytes {
            failure = APIError(status: 0, message: "Страница превышает лимит 2 МБ; выбери другой источник")
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        connections = metrics.transactionMetrics.map { WebAddress.Connection(address: $0.remoteAddress, proxy: $0.isProxyConnection) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let waiting = self.waiting
        self.waiting = nil
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled {
            waiting?.resume(throwing: CancellationError())
        } else if let failure {
            waiting?.resume(throwing: failure)
        } else if error != nil || answer.status == 0 {
            waiting?.resume(throwing: APIError(status: 0, message: "Источник не ответил; выбери другую страницу"))
        } else if !trusts(connections) {
            waiting?.resume(throwing: APIError(status: 0, message: "Локальные и служебные адреса недоступны для веб-поиска"))
        } else {
            waiting?.resume(returning: answer)
        }
    }
}
