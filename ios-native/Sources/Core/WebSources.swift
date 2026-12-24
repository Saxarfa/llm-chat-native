import Foundation

/// Ссылки сопоставляются по исходному индексу источника, а не по позиции после отсева битых записей.
enum Citations {
    private static let groups = try? NSRegularExpression(pattern: #"\[[0-9]+(?:\s*[,;]\s*[0-9]+)*\]"#)
    private static let numbers = try? NSRegularExpression(pattern: #"[0-9]+"#)

    static func links(in text: String, sources: [FeedSource]) -> [(Range<String.Index>, URL)] {
        guard !sources.isEmpty, text.contains("["), let groups, let numbers else { return [] }
        var links: [(Range<String.Index>, URL)] = []
        for group in groups.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let indices = numbers.matches(in: text, range: group.range)
            for index in indices {
                guard let digits = Range(index.range, in: text), let number = Int(text[digits]), number > 0,
                      let url = sources.first(where: { $0.id == number - 1 })?.link,
                      let range = Range(indices.count == 1 ? group.range : index.range, in: text) else { continue }
                links.append((range, url))
            }
        }
        return links
    }
}

/// Шаг ответа: веб-поиск, чтение страницы, память, база знаний, история (`tool_events`). Ссылки берутся только из
/// публичных результатов двух веб-инструментов, произвольные события как ссылки не читаются.
struct WebStep: Identifiable, Equatable {
    let id: Int
    let title: String
    let detail: String
    let hits: [Hit]
    let links: [URL]
    /// Что это за инструмент (`toolLabel` сайта).
    var label = ""
    /// Чем кончилось: причина ошибки, «Остановлено» или сколько найдено.
    var note = ""
    var failed = false
    var web = true

    struct Hit: Equatable {
        let title: String
        let url: URL?
        let text: String
        let date: String?

        init(_ raw: [String: Any], fallback: URL? = nil, page: Bool = false) {
            url = FeedSource.web(raw["resolved_url"]) ?? FeedSource.web(raw["url"]) ?? fallback
            let name = ChatConfig.text(raw["title"]) ?? url?.host ?? "Страница"
            if let citation = raw["citation"] as? Int, citation > 0 {
                title = "[\(citation)] \(name)"
            } else {
                title = name
            }
            text = ChatConfig.text(raw[page ? "content" : "snippet"]) ?? ""
            date = ChatConfig.text(raw["published_date"])
        }
    }

    static func list(_ value: Any?) -> [WebStep] {
        ((value as? [Any]) ?? []).enumerated().compactMap { index, raw in
            guard let event = raw as? [String: Any], let name = event["name"] as? String else { return nil }
            let web = name == "web_search" || name == "fetch_url"
            guard web, let result = event["web_result"] as? [String: Any] else { return plain(event, name: name, web: web, id: index) }
            let page = name == "fetch_url"
            let heading = ChatConfig.text(event[page ? "focus" : "query"]) ?? ChatConfig.text(result["query"])
                ?? (page ? "Чтение страницы" : "Веб-поиск")
            var details: [String] = []
            let providers = ["google": "Google", "chatgpt": "ChatGPT", "openai": "OpenAI", "claude": "Claude"]
            if let provider = result["provider"] as? String, let label = providers[provider] { details.append(label) }
            if result["cached"] as? Bool == true { details.append("из кеша") }
            if result["excerpted"] as? Bool == true { details.append("выдержка") }
            if result["format"] as? String == "pdf" { details.append("PDF") }
            let hits = page ? [Hit(result, fallback: FeedSource.web(event["url"]), page: true)]
                : (result["results"] as? [[String: Any]] ?? []).map { Hit($0) }
            let links = (result["links"] as? [Any] ?? []).compactMap { FeedSource.web($0) }
            let failed = event["status"] as? String == "error"
            return WebStep(id: index, title: heading, detail: details.joined(separator: " · "), hits: hits, links: links,
                           label: label(name), note: failed ? outcome(event, name: name) : "", failed: failed)
        }
    }

    /// Шаг без показанных результатов: не вышедший поиск, память, база знаний, история. Картинки стоят в ответе сами.
    private static func plain(_ event: [String: Any], name: String, web: Bool, id: Int) -> WebStep? {
        guard let status = event["status"] as? String, ["completed", "error", "cancelled", "stopped"].contains(status),
              name != "generate_image", name != "edit_image" else { return nil }
        let label = label(name)
        let subject = ChatConfig.text(event["query"]) ?? ChatConfig.text(event["url"])
        return WebStep(id: id, title: subject ?? label, detail: subject == nil ? "" : label, hits: [], links: [], label: label,
                       note: outcome(event, name: name), failed: status == "error", web: web)
    }

    private static func outcome(_ event: [String: Any], name: String) -> String {
        switch event["status"] as? String {
        case "error": return ChatConfig.text(event["error"]) ?? "Ошибка"
        case "cancelled", "stopped": return "Остановлено"
        default:
            guard let count = (event["result_count"] as? NSNumber)?.intValue else { return "" }
            return (name == "remember_memory" || name == "forget_memory" ? "Изменений: " : "Найдено: ") + String(count)
        }
    }

    static func label(_ name: String) -> String {
        switch name {
        case "web_search": return "Поиск в интернете"
        case "fetch_url": return "Чтение источника"
        case "show_web_image": return "Сохранение иллюстрации"
        case "search_knowledge": return "Поиск в базе знаний"
        case "read_knowledge": return "Чтение документа"
        case "remember_chat_note": return "Заметка этого чата"
        case "read_chat_history": return "Чтение истории чата"
        case "remember_memory": return "Сохранение в память"
        case "forget_memory": return "Удаление из памяти"
        case "calculate": return "Вычисление"
        default: return "Выполнение инструмента"
        }
    }

    /// Подпись всех шагов вместе — когда источников у ответа нет.
    static func heading(_ steps: [WebStep]) -> String {
        if steps.allSatisfy(\.web) { return steps.allSatisfy(\.failed) ? "Не удалось выполнить поиск" : "Веб-поиск" }
        let labels = Set(steps.map(\.label))
        return labels.count == 1 ? labels.first ?? "Ход ответа" : "Ход ответа"
    }
}
