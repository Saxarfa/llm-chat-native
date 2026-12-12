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
                      let url = sources.first(where: { $0.id == number - 1 })?.url,
                      let range = Range(indices.count == 1 ? group.range : index.range, in: text) else { continue }
                links.append((range, url))
            }
        }
        return links
    }
}

/// Только публичные результаты двух веб-инструментов. Не интерпретируем произвольные события как ссылки.
struct WebStep: Identifiable, Equatable {
    let id: Int
    let title: String
    let detail: String
    let hits: [Hit]
    let links: [URL]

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
            guard let event = raw as? [String: Any], let name = event["name"] as? String,
                  name == "web_search" || name == "fetch_url",
                  let result = event["web_result"] as? [String: Any] else { return nil }
            let page = name == "fetch_url"
            let heading = ChatConfig.text(event[page ? "focus" : "query"]) ?? ChatConfig.text(result["query"])
                ?? (page ? "Чтение страницы" : "Веб-поиск")
            var details: [String] = []
            let providers = ["google": "Google", "chatgpt": "ChatGPT", "claude": "Claude"]
            if let provider = result["provider"] as? String, let label = providers[provider] { details.append(label) }
            if result["cached"] as? Bool == true { details.append("из кеша") }
            if result["excerpted"] as? Bool == true { details.append("выдержка") }
            if result["format"] as? String == "pdf" { details.append("PDF") }
            let hits = page ? [Hit(result, fallback: FeedSource.web(event["url"]), page: true)]
                : (result["results"] as? [[String: Any]] ?? []).map { Hit($0) }
            let links = (result["links"] as? [Any] ?? []).compactMap { FeedSource.web($0) }
            return WebStep(id: index, title: heading, detail: details.joined(separator: " · "), hits: hits, links: links)
        }
    }
}
