import Foundation

/// Сведения к вопросу модели телефона: что вставить в запрос и что показать под ответом.
struct PhoneFindings: @unchecked Sendable {
    /// Блоки для запроса — по порядку.
    var blocks: [String] = []
    /// Источники и ход работы в формате сервера: их видно и на сайте.
    var sources: [[String: Any]] = []
    var events: [[String: Any]] = []

    mutating func add(_ other: PhoneFindings) {
        blocks += other.blocks
        sources += other.sources
        events += other.events
    }
}

/// Запись о шаге поиска — как `tool_events` сервера.
struct PhoneToolEvent {
    private var json: [String: Any]
    private let started = Date()

    init(_ name: String, initiator: String = "system", query: String? = nil, url: String? = nil) {
        json = ["id": "tool_" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16)),
                "name": name, "initiator": initiator, "status": "running", "started_at": Int(started.timeIntervalSince1970 * 1000)]
        if let query { json["query"] = String(query.prefix(600)) }
        if let url { json["url"] = String(url.prefix(2048)) }
    }

    func done(results: Int? = nil, characters: Int? = nil, error: String? = nil, web: [String: Any]? = nil) -> [String: Any] {
        var json = self.json
        let now = Date()
        json["status"] = error == nil ? "completed" : "error"
        json["ended_at"] = Int(now.timeIntervalSince1970 * 1000)
        json["duration_ms"] = Int(now.timeIntervalSince(started) * 1000)
        if let results { json["result_count"] = results }
        if let characters { json["characters"] = characters }
        if let error { json["error"] = String(error.prefix(500)) }
        if let web { json["web_result"] = web }
        return json
    }

    /// Выдача поиска для показа на сайте.
    static func search(_ query: String, _ hits: [WebHit]) -> [String: Any] {
        ["kind": "search", "cached": false, "query": query,
         "results": hits.prefix(10).enumerated().map { index, hit -> [String: Any] in
             var item: [String: Any] = ["url": hit.url, "title": hit.title, "snippet": hit.content, "citation": index + 1]
             if let date = hit.date { item["published_date"] = date }
             return item
         }]
    }

    static func page(_ page: PhoneWeb.Page) -> [String: Any] {
        var json: [String: Any] = ["kind": "page", "cached": false, "content": String(page.content.prefix(5500)), "excerpted": true,
                                   "url": page.url, "title": String(page.title.prefix(300)), "links": [String]()]
        if let date = page.date { json["published_date"] = date }
        return json
    }
}

/// Итог работы или её ошибка: одна неудача не прерывает остальные.
private func attempt<T>(_ work: () async throws -> T) async -> Result<T, Error> {
    do {
        return .success(try await work())
    } catch {
        return .failure(error)
    }
}

/// Веб-поиск модели телефона: решает, нужен ли он, ищет, читает страницы и готовит сведения к вопросу.
extension AppModel {
    /// Сколько всего времени можно потратить на сбор сведений.
    private static let findSeconds: TimeInterval = 90
    /// Сколько токенов найденного вставлять: больше — слишком долго читать.
    private static let findTokens = 3500

    /// Собирает сведения к вопросу: память, базы знаний, интернет. `free` — сколько токенов контекста свободно.
    func collectForPhone(_ id: String, model: String, question: String, upTo end: Int, free: PhoneRoom) async -> PhoneFindings {
        var all = await memoryRequest(id, model: model, question: question, upTo: end)
        // Просьба запомнить или забыть выполнена — искать по ней нечего.
        guard all.blocks.isEmpty, !Task.isCancelled else { return all }
        let facts = PhoneFacts.matchingBlock(phoneFacts(id, model: model), question: question)
        if !facts.isEmpty { all.blocks.append(facts) }
        let knowledge = await knowledgeForPhone(id, question: question, upTo: end, free: free)
        all.add(knowledge)
        guard !Task.isCancelled else { return PhoneFindings() }
        let left = PhoneRoom { max(0, await free.tokens() - knowledge.blocks.reduce(0) { $0 + PhoneContext.tokens($1) }) }
        all.add(await searchForPhone(id, model: model, question: question, upTo: end, free: left, first: all.sources.count + 1,
                                     answered: !knowledge.sources.isEmpty || phoneToolbox(id, model: model) != nil))
        return all
    }

    /// «Веб-поиск» этой сессии: «disabled», «auto» или «forced».
    func searchMode(_ id: String) -> String {
        ChatConfig.searchMode(chatMeta[id]?.overrides ?? [:], settings: settings)
    }

    /// Ищет в интернете, если вопросу это нужно. `first` — с какого номера идут источники; `answered` — в спорном случае искать не
    /// нужно: ответ уже нашёлся в базах знаний или модель сама вызовет поиск.
    func searchForPhone(_ id: String, model: String, question: String, upTo end: Int, free: PhoneRoom, first: Int = 1,
                        answered: Bool = false) async -> PhoneFindings {
        let mode = searchMode(id)
        guard mode != "disabled", preview == nil else { return PhoneFindings() }
        let decision: PhoneSearch.Decision = mode == "forced" ? .yes : PhoneSearch.decide(question)
        guard decision == .yes || (decision == .ask && !answered) else { return PhoneFindings() }
        let deadline = Date().addingTimeInterval(Self.findSeconds)
        let web = PhoneWeb(settings: PhoneWeb.Settings(api: await liveComputer(), shared: settings.shared))
        guard !Task.isCancelled else { return PhoneFindings() }
        var findings = PhoneFindings()
        var hits: [WebHit] = []

        let links = PhoneSearch.links(question)
        if links.isEmpty {
            setPhase(id, "Подготовка поискового запроса…")
            guard let queries = await searchQueries(id, model: model, question: question, upTo: end, must: decision == .yes),
                  !queries.isEmpty, !Task.isCancelled else { return PhoneFindings() }
            setPhase(id, "Поиск в интернете…")
            hits = await search(queries, web: web, events: &findings.events)
            // Ничего не нашлось — короче запрос, затем энциклопедия.
            if hits.isEmpty, !Task.isCancelled, Date() < deadline {
                let short = PhoneSearch.keywords(queries.joined(separator: " "))
                if !short.isEmpty, !queries.contains(short) { hits = await search([short], web: web, events: &findings.events) }
            }
            if hits.isEmpty, !Task.isCancelled, Date() < deadline {
                hits = (try? await web.fromWikipedia(queries[0])) ?? []
            }
        } else {
            hits = links.map { WebHit(title: $0, url: $0, content: "") }
        }
        guard !hits.isEmpty, !Task.isCancelled else {
            // О неудачном поиске модель должна знать: иначе ответит так, будто искала.
            if findings.events.contains(where: { $0["status"] as? String == "error" }) || links.isEmpty, !Task.isCancelled {
                findings.blocks = ["Поиск в интернете ничего не дал. Если без свежих сведений не ответить, скажи об этом прямо."]
            }
            return findings
        }
        let budget = min(Self.findTokens, max(400, await free.tokens() * 40 / 100))
        hits = await readPages(hits, id: id, web: web, focus: question, budget: budget, deadline: deadline, events: &findings.events)
        guard !Task.isCancelled else { return PhoneFindings() }
        // Прочитанное и ещё несколько выдержек: больше моделям телефона не переварить.
        let read = hits.filter(\.read)
        let shown = Array((read + hits.filter { !$0.read && !$0.content.isEmpty }.prefix(read.isEmpty ? 6 : 3)).prefix(6))
        guard !shown.isEmpty else {
            findings.blocks = ["Страницу по ссылке прочитать не удалось: \(hits.first?.problem ?? "нет ответа"). Скажи об этом."]
            return findings
        }
        let trimmed = PhoneSearch.trim(shown, budget: budget)
        findings.sources = trimmed.map(\.source)
        findings.blocks = [PhoneSearch.block(trimmed, today: PhoneSearch.today(), first: first)]
        return findings
    }

    func setPhase(_ id: String, _ phase: String) {
        if lives[id] != nil, lives[id]?.phase != phase { lives[id]?.phase = phase }
    }

    /// Что искать: спрашивает саму модель. `nil` — не спросили или остановили; пусто — поиск не нужен.
    private func searchQueries(_ id: String, model: String, question: String, upTo end: Int, must: Bool) async -> [String]? {
        let asked = (rawChats[id]?.messages ?? []).prefix(end).filter { ($0["role"] as? String) == "user" }.map { ($0["content"] as? String) ?? "" }
        let fallback = PhoneSearch.fallback(asked)
        var prompt = phonePrompt(id, model: model, upTo: end)
        // С картинкой модель спрашивать долго: её пришлось бы смотреть дважды.
        guard !prompt.pictured, let last = prompt.messages.indices.last else { return must ? [fallback] : [] }
        prompt.messages[last].content = PhoneSearch.request(question, today: PhoneSearch.today(), must: must)
        let thinking = (phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
        let sampling = PhoneSampling.service(maxTokens: 120, thinking: thinking, grammar: PhoneSearch.grammar(must: must))
        guard let answer = await phone.ask(session: id, messages: prompt.messages, sampling: sampling, background: false) else {
            return Task.isCancelled || lives[id]?.stopping == true ? nil : must ? [fallback] : []
        }
        return PhoneSearch.queries(answer.text) ?? (must ? [fallback] : [])
    }

    func search(_ queries: [String], web: PhoneWeb, events: inout [[String: Any]], initiator: String = "system") async -> [WebHit] {
        let started = queries.map { PhoneToolEvent("web_search", initiator: initiator, query: $0) }
        let answers = await withTaskGroup(of: (Int, Result<[WebHit], Error>).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask { (index, await attempt { try await web.search(query) }) }
            }
            var list: [(Int, Result<[WebHit], Error>)] = []
            for await item in group { list.append(item) }
            return list.sorted { $0.0 < $1.0 }
        }
        var lists: [[WebHit]] = []
        for (index, answer) in answers {
            switch answer {
            case .success(let hits):
                lists.append(hits)
                events.append(started[index].done(results: hits.count, web: PhoneToolEvent.search(queries[index], hits)))
            case .failure(let error):
                events.append(started[index].done(error: (error as? APIError)?.message ?? error.localizedDescription))
            }
        }
        return PhoneSearch.merge(lists)
    }

    /// Читает до `want` страниц, по столько сразу; неудачные заменяет следующими.
    func readPages(_ found: [WebHit], id: String, web: PhoneWeb, focus: String, budget: Int, deadline: Date, want: Int = 3,
                   initiator: String = "system", events: inout [[String: Any]]) async -> [WebHit] {
        var hits = PhoneSearch.diverse(found)
        setPhase(id, "Чтение найденных страниц…")
        // ~2,5 знака на токен: страница — не больше трети того, что пойдёт модели, с запасом на обрезку.
        let limit = max(1200, min(7000, budget * 5 / 4))
        var good = 0, offset = 0
        while good < want, offset < min(hits.count, want * 2), !Task.isCancelled {
            let left = deadline.timeIntervalSinceNow
            guard left > 2 else { break }
            let batch = Array(hits[offset..<min(hits.count, offset + want - good)])
            let started = batch.map { PhoneToolEvent("fetch_url", initiator: initiator, url: $0.url) }
            let some = good > 0
            let pages = await withTaskGroup(of: (Int, Result<PhoneWeb.Page, Error>?).self) { group in
                for (index, hit) in batch.enumerated() {
                    group.addTask {
                        (index, await attempt { try await web.read(hit.url, focus: focus, limit: limit, timeout: min(24, left)) })
                    }
                }
                // Дольше восьми секунд молчащую страницу не ждут, если другие уже прочитаны.
                group.addTask {
                    try? await Task.sleep(for: .seconds(8))
                    return (-1, nil)
                }
                var list: [Int: Result<PhoneWeb.Page, Error>] = [:]
                var late = false, read = some
                while list.count < batch.count, !(late && read), let (index, answer) = await group.next() {
                    guard let answer else {
                        late = true
                        continue
                    }
                    list[index] = answer
                    if case .success = answer { read = true }
                }
                group.cancelAll()
                return list
            }
            for index in batch.indices {
                let place = offset + index
                switch pages[index] ?? .failure(APIError(status: 0, message: "Источник не ответил.")) {
                case .success(let page):
                    hits[place].content = page.content
                    hits[place].read = true
                    if hits[place].title == hits[place].url { hits[place].title = String(page.title.prefix(300)) }
                    if hits[place].date == nil { hits[place].date = page.date }
                    good += 1
                    events.append(started[index].done(results: 1, characters: page.content.count, web: PhoneToolEvent.page(page)))
                case .failure(let error):
                    let text = (error as? APIError)?.message ?? error.localizedDescription
                    hits[place].problem = text
                    events.append(started[index].done(error: text))
                }
            }
            offset += batch.count
        }
        return hits
    }
}
