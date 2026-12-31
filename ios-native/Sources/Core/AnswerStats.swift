import Foundation

/// Строка «Статистики ответа» (`Stats` в `Messages.tsx`).
struct AnswerStat: Identifiable, Equatable {
    let title: String
    let value: String
    var id: String { title }
}

/// Токены, скорость и время ответа. Ответы модели телефона хранят те же числа под своими именами (`phoneMetrics`).
/// Денег здесь нет: цены скрыты (`Prices`).
enum AnswerStats {
    static func rows(message: [String: Any]) -> [AnswerStat] {
        let metrics = ChatConfig.dict(message["metrics"])
        guard !metrics.isEmpty else { return [] }
        if (metrics["device"] as? String) == "iphone" { return phone(metrics) }
        let old = int(metrics["statsVersion"]) != 2
        var rows: [AnswerStat] = []
        func add(_ title: String, _ value: String?) { if let value { rows.append(AnswerStat(title: title, value: value)) } }

        let content = (message["content"] as? String) ?? "", thoughts = (message["reasoning"] as? String) ?? ""
        var tokens = int(metrics["tokens"]), speed = double(metrics["speed"])
        var estimated = (metrics["estimated"] as? Bool) != false
        if old {
            // Старые записи считали не всё: числа восстанавливаются по тексту, как на сайте (`answerUsage`).
            add("Токены ответа", "≈ " + count(estimate(content)))
            if !thoughts.isEmpty { add("Рассуждения", "≈ " + count(estimate(thoughts))) }
            let length = content.utf16.count + thoughts.utf16.count
            if let known = tokens {
                let before = int(metrics["previousToolTokens"]) ?? 0
                if known < max(1, length / 20) {
                    tokens = max(estimate(content + thoughts), before)
                    speed = nil
                    estimated = true
                } else {
                    tokens = known + before
                }
            }
        } else {
            if let value = int(metrics["responseTokens"]) { add("Токены ответа", mark(metrics["responseEstimated"]) + count(value)) }
            if let value = int(metrics["reasoningTokens"]), value > 0 {
                add("Рассуждения", mark(metrics["reasoningEstimated"]) + count(value))
            }
        }
        let about = estimated ? "≈ " : ""
        if let tokens { add("Всего сгенерировано", about + count(tokens)) }
        if let speed, speed > 0 { add("Скорость", about + decimal(speed) + " ток/с") }
        if let value = double(metrics["duration"]) { add("Время", decimal(value) + " с") }
        if let value = double(metrics["ttft"]) { add("Первый токен", decimal(value, digits: 2) + " с") }
        if let value = int(metrics["promptTokens"]) {
            let size = int(metrics["contextSize"]).flatMap { $0 > 0 ? " / " + count($0) : nil } ?? ""
            add("Контекст запроса", mark(metrics["promptEstimated"]) + count(value) + size + " ток.")
        }
        let billing = ChatConfig.dict(metrics["billing"])
        if !billing.isEmpty {
            let mark = mark(billing["estimated"])
            if let value = int(billing["input"]) { add("Вход оплачен", mark + count(value)) }
            if let value = int(billing["cacheRead"]), value > 0 { add("Из кеша", mark + count(value)) }
            let written = (int(billing["cacheWrite5m"]) ?? 0) + (int(billing["cacheWrite1h"]) ?? 0)
            if written > 0 { add("В кеш", mark + count(written)) }
            if let value = int(billing["output"]) { add("Выход оплачен", mark + count(value)) }
            if let value = int(billing["webSearch"]), value > 0 { add("Веб-поиски", String(value)) }
        }
        ending(metrics, limit: (metrics["finishReason"] as? String) == "length").map { add("Завершение", $0) }
        return rows
    }

    private static func phone(_ metrics: [String: Any]) -> [AnswerStat] {
        var rows: [AnswerStat] = []
        if let value = int(metrics["tokens"]) { rows.append(AnswerStat(title: "Всего сгенерировано", value: count(value))) }
        if let value = double(metrics["tokens_per_second"]), value > 0 {
            rows.append(AnswerStat(title: "Скорость", value: decimal(value) + " ток/с"))
        }
        if let value = int(metrics["prompt_tokens"]) { rows.append(AnswerStat(title: "Контекст запроса", value: count(value) + " ток.")) }
        if let value = int(metrics["prompt_cached"]), value > 0 { rows.append(AnswerStat(title: "Из памяти модели", value: count(value))) }
        if let value = double(metrics["prompt_seconds"]) { rows.append(AnswerStat(title: "Чтение запроса", value: decimal(value) + " с")) }
        if let end = ending(metrics, limit: (metrics["stopped_by_limit"] as? Bool) == true) {
            rows.append(AnswerStat(title: "Завершение", value: end))
        }
        return rows
    }

    private static func ending(_ metrics: [String: Any], limit: Bool) -> String? {
        if (metrics["stopped"] as? Bool) == true { return "Остановлено" }
        if (metrics["finishReason"] as? String) == "content_filter" { return "Фильтр сервиса" }
        return limit ? "Лимит токенов" : nil
    }

    /// Оценка по тексту: у русских букв токены короче (`estimateTokens` сайта).
    static func estimate(_ text: String) -> Int {
        let length = text.utf16.count
        guard length > 0 else { return 0 }
        let russian = text.unicodeScalars.reduce(0) { sum, scalar in
            sum + ((0x0410...0x044F).contains(scalar.value) || scalar.value == 0x0401 || scalar.value == 0x0451 ? 1 : 0)
        }
        return max(1, Int((Double(russian) / 1.7 + Double(length - russian) / 3.7).rounded()))
    }

    private static func mark(_ raw: Any?) -> String { (raw as? Bool) == true ? "≈ " : "" }
    private static func int(_ raw: Any?) -> Int? { (raw as? NSNumber)?.intValue }
    private static func double(_ raw: Any?) -> Double? { (raw as? NSNumber)?.doubleValue }

    /// «1 048 576».
    static func count(_ value: Int) -> String {
        var digits = String(abs(value)), parts: [String] = []
        while digits.count > 3 {
            parts.insert(String(digits.suffix(3)), at: 0)
            digits.removeLast(3)
        }
        return (value < 0 ? "-" : "") + ([digits] + parts).joined(separator: "\u{00A0}")
    }

    /// «41,2»; у целых без дробной части, если точность не задана.
    static func decimal(_ value: Double, digits: Int? = nil) -> String {
        var text = String(format: "%.\(digits ?? 1)f", value)
        if digits == nil, text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: ",")
    }
}

/// Картинка из веб-поиска в ответе (`web_images`): сервер хранит её у себя, в тексте стоит ссылка на копию.
struct WebPicture: Equatable {
    let path: String
    let width: Int
    let height: Int
    let source: URL?
    let original: URL?

    init?(json: [String: Any]) {
        guard let id = ChatConfig.text(json["id"]), let chat = ChatConfig.text(json["chat_id"]) else { return nil }
        path = "/api/chats/\(chat)/web-images/\(id)"
        width = (json["width"] as? NSNumber)?.intValue ?? 0
        height = (json["height"] as? NSNumber)?.intValue ?? 0
        source = FeedSource.web(json["source_url"])
        original = FeedSource.web(json["image_url"])
    }

    static func list(_ raw: Any?) -> [WebPicture] {
        (raw as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(WebPicture.init(json:)) }
    }

    /// Загружается только сохранённая сервером копия: чужие адреса из ответа модели сами не открываются.
    static func isStored(_ path: String) -> Bool {
        path.range(of: "^/api/chats/[A-Za-z0-9_-]+/web-images/[A-Za-z0-9_-]+$", options: .regularExpression) != nil
    }

    /// Текст для буфера обмена: вместо внутренних ссылок — настоящие адреса (`webImageCopyText`).
    static func copyText(_ text: String, _ pictures: [WebPicture]) -> String {
        pictures.reduce(text) { result, item in
            guard let original = item.original else { return result }
            let source = item.source.map { "\n\n[Источник](<\($0.absoluteString)>)" } ?? ""
            return result.replacingOccurrences(of: "](\(item.path))", with: "](<\(original.absoluteString)>)" + source)
        }
    }
}

/// Действия с выделенным фрагментом ответа (`selectedText.ts`).
enum SelectedText {
    static let limit = 12_000
    private static let head = "Фрагмент из ответа:\n\n"
    private static let explain = "Объясни этот фрагмент понятными словами. Учитывай контекст нашего разговора."

    static func prompt(_ text: String, question: String = "") -> String {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
        return head + quote + "\n\n" + (asked.isEmpty ? explain : asked)
    }

    struct Question: Equatable {
        let fragment: String
        let question: String
        let explains: Bool
    }

    /// Обратное к `prompt` (`fragmentQuestion`): модель читает всё, а в ленте цитата и вопрос стоят отдельно.
    static func question(_ content: String) -> Question? {
        guard content.starts(withBytesOf: head) else { return nil }
        let lines = content.dropFirst(head.count).components(separatedBy: "\n")
        guard let end = lines.firstIndex(where: { !$0.hasPrefix(">") }), end > 0, lines[end].isEmpty else { return nil }
        let asked = lines[(end + 1)...].joined(separator: "\n")
        guard !asked.allSatisfy(\.isWhitespace) else { return nil }
        let fragment = lines[..<end].map { $0.hasPrefix("> ") ? $0.dropFirst(2) : $0.dropFirst() }.joined(separator: "\n")
        return Question(fragment: fragment, question: asked, explains: asked == explain)
    }

    /// Вопрос без цитаты: его и правят.
    static func words(_ content: String) -> String { question(content)?.question ?? content }

    /// Исправленный вопрос — с той же цитатой.
    static func edited(_ content: String, _ words: String) -> String {
        question(content).map { prompt($0.fragment, question: words) } ?? words
    }

    /// Вопрос одной строкой: очередь, закреплённое (`questionTitle`).
    static func title(_ content: String) -> String {
        guard let asked = question(content) else { return content }
        return asked.explains ? "Объяснить: " + asked.fragment : asked.question
    }

    /// Русских букв больше — перевод с русского, иначе с английского.
    static func isRussian(_ text: String) -> Bool {
        var russian = 0, latin = 0
        for scalar in text.lowercased().unicodeScalars {
            if (0x0430...0x044F).contains(scalar.value) || scalar.value == 0x0451 { russian += 1 }
            if (0x61...0x7A).contains(scalar.value) { latin += 1 }
        }
        return russian > latin
    }
}

/// Длинное в ленте сворачивается: код от 11 строк, вопрос длиннее 700 знаков или 10 строк (`questionText.ts`, `CodeBlock.tsx`).
enum LongText {
    static let codeLines = 10
    static let questionLines = 8

    static func lines(_ text: String) -> Int { text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 } }

    static func isLongQuestion(_ text: String) -> Bool {
        if text.utf16.count > 700 { return true }
        return lines(text) > 10
    }

    static func head(_ code: String) -> String {
        code.split(separator: "\n", maxSplits: codeLines, omittingEmptySubsequences: false).prefix(codeLines).joined(separator: "\n")
    }

    /// «42 строки».
    static func lineCount(_ count: Int) -> String {
        let tens = count % 100, ones = count % 10
        let word = (11...14).contains(tens) ? "строк" : ones == 1 ? "строка" : (2...4).contains(ones) ? "строки" : "строк"
        return "\(count) \(word)"
    }

    /// Большая вставка становится карточкой, а не текстом в поле (`pastedText.ts`).
    static func isLargePaste(_ text: String) -> Bool {
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        return count >= 1200 || (count >= 300 && lines(text) >= 12)
    }

    /// У набранного снимаются крайние пробелы, вставленное уходит как есть: в нём бывает код с отступами.
    static func compose(_ typed: String, pastes: [String]) -> String {
        ([typed.trimmingCharacters(in: .whitespacesAndNewlines)] + pastes)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }
}
