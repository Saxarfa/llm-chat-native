import Foundation

/// Интерактивные примеры в ответах «Агента» (```visualize). Перенос `agentVisual.ts`, менять вместе с сайтом.
enum AgentVisual {
    static let limit = 512 * 1024
    static let defaultTitle = "Визуализация"
    private static let mark = "```visualize"

    struct Block: Equatable {
        let title: String
        let key: String?
        let html: String
        let closed: Bool

        /// Пример можно показать: блок дописан и не слишком велик.
        var ready: Bool { closed && !html.allSatisfy(\.isWhitespace) && html.utf16.count < AgentVisual.limit }
    }

    struct Revision: Equatable {
        let id: String
        let title: String
        let html: String
        let key: String?
    }

    /// Пример и все его версии: `at` — которая стоит в этом ответе.
    struct Entry: Equatable {
        let at: Int
        let versions: [Revision]
    }

    /// «id=plot График» → название и постоянное имя.
    static func identity(_ label: String) -> (title: String, key: String?) {
        var title = label.trimmingCharacters(in: .whitespaces), key: String?
        if let found = title.range(of: #"^id=[a-z0-9][a-z0-9_-]{0,63}(?:\s+|$)"#, options: [.regularExpression, .caseInsensitive]) {
            key = title[found].dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
            title = title[found.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return (title.isEmpty ? defaultTitle : String(title.prefix(120)), key)
    }

    /// Подпись строки, с которой начинается пример; `nil` — это обычный код.
    private static func label(_ line: String) -> String? {
        guard line.hasPrefix(mark) else { return nil }
        let rest = line.dropFirst(mark.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t", !rest.contains("`") else { return nil }
        return String(rest)
    }

    /// Примеры ответа по номерам блоков его разметки. Настоящий пример стоит с начала строки: в цитате, пункте списка и
    /// внутри другого блока кода это просто текст.
    static func blocks(_ text: String) -> [Int: Block] {
        guard text.contains(mark) else { return [:] }
        let lines = MarkdownParser.lines(MarkdownParser.unix(text)[...])
        var result: [Int: Block] = [:]
        for (number, block) in MarkdownParser.blocks(in: lines).enumerated() {
            guard case .code(_, let html) = block.kind, let label = label(lines[block.line]) else { continue }
            let (title, key) = identity(label)
            let end = block.line + 1 + html.utf8.split(separator: 10, omittingEmptySubsequences: false).count
            let closing = lines.indices.contains(end) ? lines[end] : ""
            let closed = closing.range(of: #"^ {0,3}`{3,}[ \t]*$"#, options: .regularExpression) != nil
            result[number] = Block(title: title, key: key, html: html, closed: closed)
        }
        return result
    }

    /// Место, с которого в идущем ответе пишется пример.
    static func start(in live: String) -> (place: String.Index, label: String)? {
        var from = live.startIndex
        while let found = live.range(of: mark, range: from..<live.endIndex) {
            from = found.upperBound
            // До начала строки — не больше трёх пробелов.
            var line = found.lowerBound
            while line > live.startIndex, live[live.index(before: line)] == " " { line = live.index(before: line) }
            guard line == live.startIndex || live[live.index(before: line)].isNewline,
                  live.distance(from: line, to: found.lowerBound) <= 3 else { continue }
            let rest = live[found.upperBound...].prefix { !$0.isNewline }
            guard rest.isEmpty || rest.first == " " || rest.first == "\t", !rest.contains("`") else { continue }
            return (line, String(rest))
        }
        return nil
    }

    static func size(_ height: Any?) -> Double? {
        guard let height = (height as? NSNumber)?.doubleValue, height.isFinite, height > 0 else { return nil }
        return max(64, min(800, height.rounded(.up)))
    }

    static func isEdit(_ words: String) -> Bool {
        let verbs = "улучши|добавь|измени|обнови|исправь|поменяй|доработай|убери|переделай"
        return words.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^(?:/skill visualize\s+)?(?:"# + verbs + #")(?:\s|[.,!]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Все примеры видимой ветки. Очистка контекста начинает имена заново.
    struct History {
        private var parsed: [String: (text: String, blocks: [Int: Block])] = [:]
        private var series: [[Revision]] = []
        private var named: [String: Int] = [:]
        private var previous: Int?
        /// Последняя просьба человека, пока она не исполнена примером.
        private var asked = ""

        init() {}

        /// Разобранные примеры ответа: длинный текст смотрится один раз.
        mutating func blocks(_ item: AgentItem) -> [Int: Block] {
            if let old = parsed[item.id], old.text == item.text { return old.blocks }
            let blocks = AgentVisual.blocks(item.text)
            parsed[item.id] = (item.text, blocks)
            return blocks
        }

        mutating func entries(_ items: [AgentItem]) -> [String: Entry] {
            var places: [String: (series: Int, at: Int)] = [:]
            (series, named, previous, asked) = ([], [:], nil, "")
            for item in items {
                if item.cleared { (named, previous, asked) = ([:], nil, "") }
                if item.kind == "user" { asked = item.text }
                guard item.kind == "text" else { continue }
                // Один пример на ответ — уговор навыка; несколько остаются сами по себе.
                let ready = blocks(item).values.filter(\.ready)
                guard ready.count == 1, let block = ready.first else { continue }
                let place = match(block.title, block.key) ?? series.count
                if place == series.count { series.append([]) }
                places[item.id] = (place, series[place].count)
                series[place].append(Revision(id: item.id, title: block.title, html: block.html, key: block.key))
                if let key = block.key { named[key] = place }
                previous = place
                asked = ""
            }
            return places.mapValues { Entry(at: $0.at, versions: series[$0.series]) }
        }

        /// Чья это новая версия. У прежних ответов имени нет: нужны просьба о правке и то же название.
        private func match(_ title: String, _ key: String?) -> Int? {
            if let key, let place = named[key] { return place }
            guard let previous, let last = series[previous].last, key == nil || last.key == nil,
                  title != AgentVisual.defaultTitle, last.title == title, AgentVisual.isEdit(asked) else { return nil }
            return previous
        }

        /// Подпись статуса, пока пишется пример.
        func pending(_ label: String) -> String {
            let (title, key) = AgentVisual.identity(label)
            return match(title, key) == nil ? "Создаю визуализацию" : "Обновляю визуализацию"
        }
    }

    // MARK: - Страница

    /// Страница примера: оболочка сайта со стилями и правилами (`tools/build_ios_visual.mjs`).
    static func page(_ html: String, dark: Bool) -> String? {
        guard let shell, let page = shell[dark ? "dark" : "light"], let mark = shell["body"], let place = page.range(of: mark) else { return nil }
        return page.replacingCharacters(in: place, with: html)
    }

    private static let shell: [String: String]? = {
        guard let file = Bundle.main.url(forResource: "visual", withExtension: "json"), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: String]
    }()
}
