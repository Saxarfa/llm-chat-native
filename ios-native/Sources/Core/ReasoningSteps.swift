import Foundation

/// Один шаг рассуждения: короткий заголовок (если модель его написала) и текст.
struct ReasoningStep: Identifiable, Equatable {
    let id: Int
    let heading: String?
    let body: String
}

/// Делит текст рассуждений на шаги для раскрытого блока (вариант B из макета, выбран пользователем
/// 16.11.2026): абзацы через пустую строку; заголовок — первая строка вида `**Заголовок**` или `## Заголовок`
/// (так пишут Gemini и многие локальные модели), отдельная строка-заголовок относится к следующему абзацу.
/// Нет абзацев и заголовков — один шаг без заголовка, он показывается обычным текстом.
enum ReasoningSteps {
    static func parse(_ text: String) -> [ReasoningStep] {
        var list = List()
        for chunk in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") { list.add(chunk) }
        return list.steps
    }

    /// Шаги, набранные по абзацам.
    fileprivate struct List {
        private var ready: [ReasoningStep] = []
        /// Заголовок отдельным абзацем: ждёт следующего текста.
        private var pending: String?

        var steps: [ReasoningStep] {
            guard let pending else { return ready }
            return ready + [ReasoningStep(id: ready.count, heading: pending, body: "")]
        }

        mutating func add(_ raw: String) {
            let chunk = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chunk.isEmpty else { return }
            let (heading, body) = split(chunk)
            if let heading, body.isEmpty {
                ready = steps
                pending = heading
                return
            }
            ready.append(ReasoningStep(id: ready.count, heading: heading ?? pending, body: body))
            pending = nil
        }
    }

    /// Первая строка абзаца как заголовок и остаток.
    private static func split(_ chunk: String) -> (heading: String?, body: String) {
        // Заголовок начинается с «**» или «#»: остальное на строки не делится.
        guard chunk.hasPrefix("**") || chunk.hasPrefix("#") else { return (nil, chunk) }
        let lines = chunk.components(separatedBy: "\n")
        let first = lines[0].trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if first.hasPrefix("**"), first.hasSuffix("**"), first.count > 4 {
            return (String(first.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces), rest)
        }
        if first.hasPrefix("#") {
            let title = first.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return (title, rest) }
        }
        return (nil, chunk)
    }
}

/// Рассуждения, которые ещё пишутся: абзацы до последней пустой строки уже не изменятся, и на каждый кусок заново делится
/// только хвост. Прежде раскрытые рассуждения делились целиком: 20 тысяч знаков — больше кадра на каждое событие.
struct ReasoningStream {
    private var text = ""
    private var done = ReasoningSteps.List()
    /// Байт, с которого начинается ещё не законченный абзац.
    private var place = 0

    mutating func update(_ value: String) -> [ReasoningStep] {
        var source = value.utf8.contains(13) ? value.replacingOccurrences(of: "\r\n", with: "\n") : value
        source.makeContiguousUTF8()
        if !source.starts(withBytesOf: text) { self = ReasoningStream() }
        let bytes = source.utf8
        func index(_ offset: Int) -> String.Index { bytes.index(bytes.startIndex, offsetBy: offset) }
        // Последний перевод строки прежнего текста мог стать пустой строкой.
        var next = index(max(place, text.utf8.count - 1))
        while let first = bytes[next...].firstIndex(of: 10) {
            next = bytes.index(after: first)
            guard next < bytes.endIndex, bytes[next] == 10 else { continue }
            done.add(String(source[index(place)..<first]))
            next = bytes.index(after: next)
            place = bytes.distance(from: bytes.startIndex, to: next)
        }
        text = source
        var shown = done
        shown.add(String(source[index(place)...]))
        return shown.steps
    }
}
