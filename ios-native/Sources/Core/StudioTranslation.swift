import Foundation

/// Выбор переводчика не меняет модель чата. Google без серверного ключа открывается только
/// по явному нажатию «Открыть Google», без автоматической отправки промпта во внешнее приложение.
struct StudioTranslation {
    static let google = "google-translate"
    let options: [Choice]
    let initial: String
    let googleCloud: Bool

    init(json: [String: Any], models: [ModelOption], preferred: String?, active: String) {
        var list = [Choice(Self.google, "Google Переводчик")]
        var seen: Set<String> = [Self.google, "", "local-model"]
        for raw in json["models"] as? [[String: Any]] ?? [] {
            guard let id = raw["id"] as? String, seen.insert(id).inserted else { continue }
            list.append(Choice(id, raw["name"] as? String ?? id))
        }
        for model in models where model.group != .phone && !ChatParameters.isNano(model.id) && seen.insert(model.id).inserted {
            list.append(Choice(model.id, model.name))
        }
        options = list
        googleCloud = json["google_translate"] as? Bool == true
        let choices: [String?] = [preferred, json["default_model"] as? String, active, list.dropFirst().first?.id]
        initial = choices.compactMap { $0 }.first { value in list.contains { $0.id == value } } ?? Self.google
    }

    func web(_ translator: String) -> Bool { translator == Self.google && !googleCloud }

    static func limit(web: Bool) -> Int { web ? 5000 : 12000 }

    static func googleURL(_ prompt: String, source: String = "ru", target: String = "en") -> URL? {
        var url = URLComponents(string: "https://translate.google.com/")
        url?.queryItems = [URLQueryItem(name: "sl", value: source), URLQueryItem(name: "tl", value: target),
                           URLQueryItem(name: "text", value: prompt), URLQueryItem(name: "op", value: "translate")]
        let query = url?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        url?.percentEncodedQuery = query
        return url?.url
    }

    struct Request: Equatable {
        let prompt: String
        let translator: String
        /// «Переводчик» просит обычный перевод (`text`) в любую сторону, перевод промпта — теги на английском (`prompt`).
        var mode = "prompt"
        var source = "ru"
        var target: String { source == "ru" ? "en" : "ru" }

        func body(settings: ServerSettings, serverURL: URL?) -> [String: Any] {
            var result: [String: Any] = ["mode": mode, "source": source, "target": target,
                                         "model": translator, "text": prompt]
            if translator != StudioTranslation.google {
                result["settings"] = ChatConfig.connection(settings.shared, serverURL: serverURL)
            }
            return result
        }
    }
}
