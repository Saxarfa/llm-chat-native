import Foundation

/// Блок ответа модели. Разбор свой и нестрогий: незакрытый блок кода или неполная
/// таблица не ломают остальной текст (это понадобится при потоковом выводе).
struct MarkdownBlock: Identifiable, Equatable {
    struct ListItem: Identifiable, Equatable {
        let id: Int
        let indent: Int
        let marker: String
        let text: String
    }

    enum Kind: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case code(language: String, text: String)
        case list([ListItem])
        case quote(String)
        case table(header: [String], rows: [[String]])
        /// Отдельная формула (`$$…$$`, `\[…\]`) — её LaTeX.
        case math(String)
        /// Картинка отдельной строкой: подпись и адрес.
        case image(caption: String, path: String)
        case rule
    }

    let id: Int
    let kind: Kind
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        return numbered(blocks(in: lines).map { $0.kind })
    }

    static func numbered(_ kinds: [MarkdownBlock.Kind]) -> [MarkdownBlock] {
        kinds.enumerated().map { MarkdownBlock(id: $0.offset, kind: $0.element) }
    }

    /// Блоки по порядку и номер строки, с которой начинается каждый. Разбор идёт только вперёд:
    /// блок зависит от своих строк и смотрит не дальше строк следующего за ним блока (на этом
    /// держится разбор по хвосту — `MarkdownStream`).
    static func blocks(in lines: [String]) -> [(kind: MarkdownBlock.Kind, line: Int)] {
        var kinds: [(kind: MarkdownBlock.Kind, line: Int)] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }
            let start = index

            // Код начинается и прямо в пункте списка («1. ```bash»): номер остаётся своей строкой, код — своим блоком.
            let item = listItem(line)
            if let fence = Fence(trimmed) ?? item.flatMap({ Fence($0.text) }) {
                if let item {
                    let row = MarkdownBlock.ListItem(id: 0, indent: 0, marker: item.marker, text: "")
                    kinds.append((kind: .list([row]), line: start))
                }
                let margin = columns(line.prefix { $0 != fence.mark })
                var body: [String] = []
                index += 1
                while index < lines.count {
                    let row = lines[index]
                    index += 1
                    if fence.isClosed(by: row.trimmingCharacters(in: .whitespaces)),
                       columns(row.prefix { $0 == " " || $0 == "\t" }) < margin + 4 { break }
                    body.append(dropping(margin, from: row))
                }
                kinds.append((kind: .code(language: fence.label, text: body.joined(separator: "\n")), line: start))
                continue
            }

            if let math = mathBlock(in: lines, at: index) {
                kinds.append((kind: .math(math.tex), line: start))
                index = math.end
                continue
            }

            if let heading = heading(trimmed) {
                kinds.append((kind: .heading(level: heading.level, text: heading.text), line: start))
                index += 1
                continue
            }

            if let picture = image(trimmed) {
                kinds.append((kind: .image(caption: picture.caption, path: picture.path), line: start))
                index += 1
                continue
            }

            if isRule(trimmed) {
                kinds.append((kind: .rule, line: start))
                index += 1
                continue
            }

            if trimmed.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) {
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    var cells = tableCells(rowLine)
                    while cells.count < header.count { cells.append("") }
                    rows.append(Array(cells.prefix(header.count)))
                    index += 1
                }
                kinds.append((kind: .table(header: header, rows: rows), line: start))
                continue
            }

            if trimmed.hasPrefix(">") {
                var body: [String] = []
                while index < lines.count {
                    let quoteLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard quoteLine.hasPrefix(">") else { break }
                    body.append(String(quoteLine.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                kinds.append((kind: .quote(body.joined(separator: "\n")), line: start))
                continue
            }

            if item != nil {
                var items: [(indent: Int, marker: String, text: String)] = []
                while index < lines.count {
                    let current = lines[index]
                    let currentTrimmed = current.trimmingCharacters(in: .whitespaces)
                    if let item = listItem(current), !isRule(currentTrimmed) {
                        guard Fence(item.text) == nil else { break }
                        items.append(item)
                        index += 1
                    } else if currentTrimmed.isEmpty {
                        // Пустая строка между пунктами списка не разрывает его.
                        var next = index + 1
                        while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                        guard next < lines.count, listItem(lines[next]) != nil,
                              !isRule(lines[next].trimmingCharacters(in: .whitespaces)) else { break }
                        index = next
                    } else if startsBlock(currentTrimmed) || !(current.hasPrefix(" ") || current.hasPrefix("\t")) {
                        break
                    } else {
                        // Продолжение пункта на следующей строке с отступом.
                        let last = items.removeLast()
                        items.append((last.indent, last.marker, last.text + " " + currentTrimmed))
                        index += 1
                    }
                }
                let base = items.map { $0.indent }.min() ?? 0
                let rows = items.enumerated().map { offset, item in
                    MarkdownBlock.ListItem(id: offset, indent: min((item.indent - base) / 2, 4),
                                           marker: item.marker, text: item.text)
                }
                kinds.append((kind: .list(rows), line: start))
                continue
            }

            var body: [String] = [trimmed]
            index += 1
            while index < lines.count {
                let next = lines[index].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || startsBlock(next) || listItem(lines[index]) != nil { break }
                if next.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) { break }
                body.append(next)
                index += 1
            }
            kinds.append((kind: .paragraph(body.joined(separator: "\n")), line: start))
        }

        return kinds
    }

    /// Ограждение кода. Закрывает его только строка из тех же знаков, не короче открывающей и без подписи: «```bash»
    /// внутри «````markdown» — часть кода.
    private struct Fence {
        let mark: Character
        let count: Int
        let label: String

        /// Кавычки в подписи — это строчный код целой строкой: «```npm install```».
        init?(_ trimmed: String) {
            guard let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
            let count = trimmed.prefix { $0 == mark }.count
            let label = trimmed.dropFirst(count)
            guard count >= 3, mark == "~" || !label.contains("`") else { return nil }
            self.mark = mark
            self.count = count
            self.label = label.trimmingCharacters(in: .whitespaces)
        }

        func isClosed(by trimmed: String) -> Bool {
            trimmed.allSatisfy { $0 == mark } && trimmed.count >= count
        }
    }

    /// Ширина начала строки: табуляция — четыре пробела.
    private static func columns(_ text: Substring) -> Int {
        text.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    /// Строка кода без отступа, с которым стоит само ограждение: в пункте списка он не часть кода.
    private static func dropping(_ margin: Int, from line: String) -> String {
        var left = margin
        return String(line.drop { character in
            guard left > 0, character == " " || character == "\t" else { return false }
            left -= character == "\t" ? 4 : 1
            return true
        })
    }

    /// Отдельная формула с этой строки и номер строки после неё. Пустая строка обрывает формулу: незакрытый `$$` не
    /// забирает остаток ответа, а разбор не смотрит дальше пустой строки. У последних строк ответа формула может быть
    /// ещё не дописана — тогда она тоже формула.
    private static func mathBlock(in lines: [String], at start: Int) -> (tex: String, end: Int)? {
        let first = lines[start].trimmingCharacters(in: .whitespaces)
        let close: String
        if first.hasPrefix("$$") {
            close = "$$"
        } else if first.hasPrefix("\\[") {
            close = "\\]"
        } else {
            return nil
        }
        let opening = String(first.dropFirst(2))
        if let end = opening.range(of: close) {
            // Формула в одной строке; с текстом после неё — обычный абзац.
            let tail = opening[end.upperBound...].trimmingCharacters(in: .whitespaces)
            let tex = opening[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !tex.isEmpty, tail.allSatisfy({ ".,;:".contains($0) }) else { return nil }
            return (tex, start + 1)
        }
        var body = [opening]
        var index = start + 1
        while index < lines.count {
            var line = lines[index].trimmingCharacters(in: .whitespaces)
            // Последняя строка может быть ещё не дописана — пустой она не считается.
            if line.isEmpty, index < lines.count - 1 { return nil }
            while let last = line.last, ".,;:".contains(last) { line.removeLast() }
            if line.hasSuffix(close) {
                body.append(String(line.dropLast(close.count)))
                index += 1
                break
            }
            body.append(lines[index])
            index += 1
        }
        let tex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (tex, index)
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        // Закрывающие решётки стоят после пробела; без него решётка — часть слова: «Введение в C#».
        let closing = rest.reversed().prefix { $0 == "#" }.count
        let text = rest.dropLast(closing)
        let title = text.last == " " || text.last == "\t" ? text : rest
        return (hashes.count, title.trimmingCharacters(in: .whitespaces))
    }

    /// `![подпись](адрес)` — вся строка целиком.
    private static func image(_ trimmed: String) -> (caption: String, path: String)? {
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let middle = trimmed.range(of: "](", options: .backwards) else { return nil }
        var path = String(trimmed[middle.upperBound...].dropLast())
        if path.hasPrefix("<"), path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
        guard !path.isEmpty, !path.contains(where: \.isWhitespace), !path.contains("(") else { return nil }
        return (String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<middle.lowerBound]), path)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") else { return false }
        return trimmed.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    private static func tableCells(_ trimmed: String) -> [String] {
        let placeholder = "\u{1}"
        var text = trimmed.replacingOccurrences(of: "\\|", with: placeholder)
        // Черта внутри формулы (`$|x|$`) столбцы не делит.
        for span in MathText.spans(in: text).reversed() where text[span.range].contains("|") {
            let formula = text[span.range].replacingOccurrences(of: "|", with: placeholder)
            text.replaceSubrange(span.range, with: formula)
        }
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.components(separatedBy: "|").map {
            $0.replacingOccurrences(of: placeholder, with: "|").trimmingCharacters(in: .whitespaces)
        }
    }

    private static func startsBlock(_ trimmed: String) -> Bool {
        Fence(trimmed) != nil || heading(trimmed) != nil || trimmed.hasPrefix(">") || isRule(trimmed)
            || trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") || image(trimmed) != nil
    }

    private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        var indent = 0
        for character in line {
            if character == " " { indent += 1 } else if character == "\t" { indent += 4 } else { break }
        }
        let body = line.drop { $0 == " " || $0 == "\t" }
        guard let first = body.first else { return nil }

        if first == "-" || first == "*" || first == "+" {
            let rest = body.dropFirst()
            guard rest.first == " " else { return nil }
            var text = String(rest).trimmingCharacters(in: .whitespaces)
            var marker = "•"
            if text.hasPrefix("[ ] ") {
                marker = "☐"
                text = String(text.dropFirst(4))
            } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
                marker = "☑"
                text = String(text.dropFirst(4))
            }
            return (indent, marker, text)
        }

        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let afterDigits = body.dropFirst(digits.count)
        guard let separator = afterDigits.first, separator == "." || separator == ")" else { return nil }
        let rest = afterDigits.dropFirst()
        guard rest.first == " " else { return nil }
        return (indent, "\(digits).", String(rest).trimmingCharacters(in: .whitespaces))
    }
}

/// Разбор растущего текста живого ответа: заново разбирается только хвост — с начала предпоследнего
/// блока. Дописанный текст меняет лишь последнюю строку и добавляет новые, а блок смотрит не дальше строк
/// следующего за ним блока (`MarkdownParser.blocks(in:)`). Поэтому блоки до предпоследнего остаются
/// прежними, и результат совпадает с полным `MarkdownParser.parse` (проверяет `MarkdownStreamTests`).
/// Раньше живой ответ разбирался целиком ~30 раз в секунду, и длинный ответ к концу тормозил (аудит 20.11.2026).
struct MarkdownStream {
    /// Разобранный текст.
    private var text = ""
    private var kinds: [MarkdownBlock.Kind] = []
    /// Где в `text` начинается каждый блок (байты UTF-8).
    private var offsets: [Int] = []

    mutating func update(_ source: String) -> [MarkdownBlock] {
        // Перевод строки \r сдвигает смещения — такой текст всегда разбираем целиком.
        if source.utf8.contains(13) {
            reset()
            return MarkdownParser.parse(source)
        }
        // Текст дописан, а не переписан заново: прежние блоки до предпоследнего остаются.
        let place = settled
        let grown = place > 0 && source.utf8.count >= text.utf8.count
            && source.utf8.starts(with: text.utf8)
        let keep = grown ? place : 0
        let base = grown ? offsets[keep] : 0
        let start = source.utf8.index(source.utf8.startIndex, offsetBy: base)
        let lines = source[start...].components(separatedBy: "\n")
        var lineOffsets: [Int] = []
        lineOffsets.reserveCapacity(lines.count)
        var position = base
        for line in lines {
            lineOffsets.append(position)
            position += line.utf8.count + 1
        }
        kinds.removeSubrange(keep...)
        offsets.removeSubrange(keep...)
        for block in MarkdownParser.blocks(in: lines) {
            kinds.append(block.kind)
            offsets.append(lineOffsets[block.line])
        }
        text = source
        return MarkdownParser.numbered(kinds)
    }

    /// Сколько блоков уже не изменится — все до предпоследнего. Блоки одной строки (номер пункта и код в нём)
    /// меняются вместе и считаются за один.
    private var settled: Int {
        var place = offsets.count
        for _ in 0..<2 where place > 0 {
            let line = offsets[place - 1]
            while place > 0, offsets[place - 1] == line { place -= 1 }
        }
        return place
    }

    mutating func reset() {
        text = ""
        kinds = []
        offsets = []
    }
}
