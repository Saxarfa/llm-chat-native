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
        blocks(in: lines(unix(source)[...])).enumerated().map { MarkdownBlock(id: $0.offset, kind: $0.element.kind) }
    }

    /// Переводы строк Windows — как обычные.
    fileprivate static func unix(_ source: String) -> String {
        guard source.utf8.contains(13) else { return source }
        return source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    fileprivate static func lines(_ text: Substring) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(Substring($0)) }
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
            if let code = OpenCode(trimmed, line: line, item: item?.text) {
                if let item {
                    let row = MarkdownBlock.ListItem(id: 0, indent: 0, marker: item.marker, text: "")
                    kinds.append((kind: .list([row]), line: start))
                }
                var body: [String] = []
                index += 1
                while index < lines.count {
                    let row = lines[index]
                    index += 1
                    if code.isClosed(by: row) { break }
                    body.append(code.text(of: row))
                }
                kinds.append((kind: .code(language: code.language, text: body.joined(separator: "\n")), line: start))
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

            if startsTable(trimmed, in: lines, at: index) {
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count, let row = tableRow(lines[index], columns: header.count) {
                    rows.append(row)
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
                    } else if startsBlock(currentTrimmed) || !(current.hasPrefix(" ") || current.hasPrefix("\t"))
                                || startsTable(currentTrimmed, in: lines, at: index) {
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
                if startsTable(next, in: lines, at: index) { break }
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

    /// Начатый блок кода: чем он закроется и какой отступ в нём не часть кода.
    fileprivate struct OpenCode {
        private let fence: Fence
        private let margin: Int
        var language: String { fence.label }

        /// `item` — текст пункта списка, если строка — пункт: код начинается и прямо в нём.
        init?(_ trimmed: String, line: String, item: String?) {
            guard let fence = Fence(trimmed) ?? item.flatMap({ Fence($0) }) else { return nil }
            self.fence = fence
            margin = columns(line.prefix { $0 != fence.mark })
        }

        init?(_ line: String) {
            self.init(line.trimmingCharacters(in: .whitespaces), line: line, item: listItem(line)?.text)
        }

        func isClosed(by row: String) -> Bool {
            // Почти каждая строка кода начинается с другого знака — видно по первому байту.
            guard let first = row.utf8.first(where: { $0 != 0x20 && $0 != 0x09 }), first == fence.mark.asciiValue || first >= 0x80 else { return false }
            return fence.isClosed(by: row.trimmingCharacters(in: .whitespaces))
                && columns(row.prefix { $0 == " " || $0 == "\t" }) < margin + 4
        }

        func text(of row: String) -> String { margin == 0 ? row : dropping(margin, from: row) }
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
        guard let first = trimmed.first(where: { $0 != " " }), first == "-" || first == "*" || first == "_" else { return false }
        var count = 0
        for character in trimmed where character != " " {
            guard character == first else { return false }
            count += 1
        }
        return count >= 3
    }

    /// С этой строки начинается таблица: в ней есть черта, а под ней — строка-разделитель.
    private static func startsTable(_ trimmed: String, in lines: [String], at index: Int) -> Bool {
        trimmed.utf8.contains(0x7C) && index + 1 < lines.count && isTableSeparator(lines[index + 1])
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        guard line.utf8.contains(0x7C), line.utf8.contains(0x2D) else { return false }
        return line.trimmingCharacters(in: .whitespaces).allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    /// Ячейки строки таблицы, ровно `columns`; nil — таблица на ней кончилась.
    fileprivate static func tableRow(_ line: String, columns: Int) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.contains(0x7C) else { return nil }
        var cells = tableCells(trimmed)
        while cells.count < columns { cells.append("") }
        return cells.count == columns ? cells : Array(cells.prefix(columns))
    }

    private static func tableCells(_ trimmed: String) -> [String] {
        // Ни «\», ни «$» — нет ни экранированной черты, ни формулы.
        guard trimmed.utf8.contains(where: { $0 == 0x5C || $0 == 0x24 || $0 == 0x01 }) else {
            var text = Substring(trimmed)
            if text.first == "|" { text = text.dropFirst() }
            if text.last == "|" { text = text.dropLast() }
            return text.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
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

/// Разбор растущего текста живого ответа: заново разбирается только хвост. Дописанный текст меняет лишь последнюю
/// строку и добавляет новые, а блок смотрит не дальше строк следующего за ним блока (`MarkdownParser.blocks(in:)`),
/// поэтому блоки до предпоследнего остаются прежними. Код и таблица — один блок на весь свой объём: начатые, они
/// продолжаются с последней строки (`Open`), а кончившись, больше не разбираются. Результат совпадает с полным
/// `MarkdownParser.parse` (проверяет `MarkdownStreamTests`). Раньше живой ответ разбирался целиком ~30 раз в секунду, и
/// длинный ответ к концу тормозил (аудит 20.11.2026).
struct MarkdownStream {
    /// Код или таблица, которые ещё пишутся: последний блок и готовые строки.
    private struct Open {
        let block: Int
        /// Байт, с которого начинается первая строка, ещё не вошедшая в готовые.
        var place: Int
        /// nil — таблица.
        let code: MarkdownParser.OpenCode?
        var text = ""
        var count = 0
        var header: [String] = []
        var rows: [[String]] = []
    }

    /// Разобранный текст.
    private var text = ""
    /// В тексте встретился \r: дальше он весь приводится к обычным переводам строк.
    private var returns = false
    private var blocks: [MarkdownBlock] = []
    /// Где в `text` начинается каждый блок (байты UTF-8).
    private var offsets: [Int] = []
    /// Сколько первых блоков уже не изменится и с какого байта разбирать дальше.
    private var fixed = (count: 0, place: 0)
    private var open: Open?

    mutating func update(_ value: String) -> [MarkdownBlock] {
        var source = value
        source.makeContiguousUTF8()
        var grown = !returns && source.starts(withBytesOf: text)
        if returns || source.utf8.dropFirst(grown ? text.utf8.count : 0).contains(13) {
            source = MarkdownParser.unix(source)
            returns = true
            grown = source.starts(withBytesOf: text)
        }
        // Текст переписан заново, а не дописан.
        if !grown { clear() }
        text = source
        if open == nil { parse() } else { resume() }
        return blocks
    }

    mutating func reset() {
        clear()
        returns = false
    }

    private mutating func clear() {
        text = ""
        blocks = []
        offsets = []
        fixed = (0, 0)
        open = nil
    }

    private func rest(from place: Int) -> Substring { text[text.utf8.index(text.startIndex, offsetBy: place)...] }

    private mutating func keep(_ count: Int) {
        blocks.removeSubrange(count...)
        offsets.removeSubrange(count...)
    }

    private mutating func append(_ kind: MarkdownBlock.Kind, at place: Int) {
        blocks.append(MarkdownBlock(id: blocks.count, kind: kind))
        offsets.append(place)
    }

    /// Разбор с первого места, которое ещё может измениться.
    private mutating func parse() {
        keep(fixed.count)
        let lines = MarkdownParser.lines(rest(from: fixed.place))
        var starts: [Int] = []
        starts.reserveCapacity(lines.count)
        var place = fixed.place
        for line in lines {
            starts.append(place)
            place += line.utf8.count + 1
        }
        let found = MarkdownParser.blocks(in: lines)
        for block in found { append(block.kind, at: starts[block.line]) }
        guard let last = found.last else { return }

        // Первая строка кода (у таблицы — две) дописана: дальше блок только растёт, а всё до него решено.
        switch last.kind {
        case .code where last.line + 1 < lines.count:
            open = MarkdownParser.OpenCode(lines[last.line]).map { Open(block: blocks.count - 1, place: starts[last.line + 1], code: $0) }
        case .table(let header, _) where last.line + 2 < lines.count:
            open = Open(block: blocks.count - 1, place: starts[last.line + 2], code: nil, header: header)
        default:
            break
        }
        if open != nil {
            resume()
            return
        }
        settle(found, lines: lines)
    }

    /// Не изменятся блоки до предпоследнего, а кончившийся код или таблица — и предпоследний. Блоки одной строки (номер
    /// пункта и код в нём) меняются вместе и считаются за один.
    private mutating func settle(_ found: [(kind: MarkdownBlock.Kind, line: Int)], lines: [String]) {
        guard let last = found.last, let before = found.last(where: { $0.line < last.line }) else { return }
        let ended: Bool
        switch before.kind {
        case .code: ended = true
        // Строка, на которой таблица кончилась, ещё может оказаться её строкой, пока не дописана.
        case .table: ended = last.line + 1 < lines.count || lines[last.line - 1].trimmingCharacters(in: .whitespaces).isEmpty
        default: ended = false
        }
        let border = ended ? last.line : before.line
        guard let index = found.firstIndex(where: { $0.line == border }) else { return }
        let count = blocks.count - found.count + index
        fixed = (count, offsets[count])
    }

    /// Код или таблица продолжаются: готовые строки прибавляются по одной, последняя — ещё может измениться.
    private mutating func resume() {
        guard var now = open else { return }
        // Своя копия готовых строк в `open` заставила бы копировать их на каждой строке.
        open = nil
        keep(now.block + 1)
        var tail = rest(from: now.place)
        while let end = tail.utf8.firstIndex(of: 10) {
            let line = String(tail[..<end])
            let next = now.place + line.utf8.count + 1
            if let code = now.code {
                if code.isClosed(by: line) {
                    finish(now, at: next)
                    return
                }
                let row = code.text(of: line)
                if now.count == 0 { now.text = row } else { now.text += "\n" + row }
                now.count += 1
            } else if let row = MarkdownParser.tableRow(line, columns: now.header.count) {
                now.rows.append(row)
            } else {
                finish(now, at: now.place)
                return
            }
            now.place = next
            tail = tail[tail.utf8.index(after: end)...]
        }
        let line = String(tail)
        if let code = now.code {
            let closed = code.isClosed(by: line)
            let whole = closed ? now.text : now.count == 0 ? code.text(of: line) : now.text + "\n" + code.text(of: line)
            show(now, .code(language: code.language, text: whole))
        } else if let row = MarkdownParser.tableRow(line, columns: now.header.count) {
            show(now, .table(header: now.header, rows: now.rows + [row]))
        } else {
            show(now, .table(header: now.header, rows: now.rows))
            for block in MarkdownParser.blocks(in: [line]) { append(block.kind, at: now.place) }
        }
        open = now
    }

    private mutating func show(_ now: Open, _ kind: MarkdownBlock.Kind) {
        blocks[now.block] = MarkdownBlock(id: now.block, kind: kind)
    }

    /// Блок кончился: он и всё до него больше не меняются, остальное разбирается с `place`.
    private mutating func finish(_ now: Open, at place: Int) {
        if let code = now.code {
            show(now, .code(language: code.language, text: now.text))
        } else {
            show(now, .table(header: now.header, rows: now.rows))
        }
        fixed = (now.block + 1, place)
        parse()
    }
}

/// Конец растущего ответа без недописанной разметки, как `tidyTail` сайта (`agentPace.ts`): иначе «**», «[текст](https://…» и
/// строка таблицы стояли бы на экране сырыми и пропадали скачком, когда дописан закрывающий знак.
enum MarkdownTail {
    /// Меняется только последний блок; пустой не показывается вовсе.
    static func tidy(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard let last = blocks.last else { return blocks }
        let kind = tidy(last.kind)
        guard kind != last.kind else { return blocks }
        var shown = blocks
        shown.removeLast()
        if let kind { shown.append(MarkdownBlock(id: last.id, kind: kind)) }
        return shown
    }

    private static func tidy(_ kind: MarkdownBlock.Kind) -> MarkdownBlock.Kind? {
        switch kind {
        case .paragraph(let text):
            return lines(text).map { .paragraph($0) }
        case .quote(let text):
            return lines(text).map { .quote($0) }
        case .heading(let level, let text):
            let title = inline(text)
            return title.isEmpty ? nil : .heading(level: level, text: title)
        case .list(let items):
            guard let last = items.last else { return kind }
            var text = last.text
            // Маркер вложенного пункта, пока он без слов, приклеен к тексту этого.
            for mark in [" -", " *", " +"] where text.hasSuffix(mark) { text.removeLast(2) }
            text = inline(text)
            if text == last.text, !text.isEmpty, !isMarker(text) { return kind }
            let head = Array(items.dropLast())
            if text.isEmpty || isMarker(text) { return head.isEmpty ? nil : .list(head) }
            return .list(head + [MarkdownBlock.ListItem(id: last.id, indent: last.indent, marker: last.marker, text: text)])
        case .table(let header, let rows):
            guard let row = rows.last, let index = row.lastIndex(where: { !$0.isEmpty }) else { return kind }
            let cell = inline(row[index])
            guard cell != row[index] else { return kind }
            var shown = rows
            shown[rows.count - 1][index] = cell
            return .table(header: header, rows: shown)
        case .code(let language, let text):
            // Начатая закрывающая строка — не код, а строка без знаков ещё не нужна: иначе блок в конце укорачивался бы.
            var shown = Substring(text)
            let line = text.utf8.lastIndex(of: 10).map { text[text.utf8.index(after: $0)...] } ?? shown
            if let mark = line.first, mark == "`" || mark == "~", line.allSatisfy({ $0 == mark }) { shown.removeLast(line.count) }
            if shown.hasSuffix("\n") { shown.removeLast() }
            return shown.endIndex == text.endIndex ? kind : .code(language: language, text: String(shown))
        case .math, .image, .rule:
            return kind
        }
    }

    /// Строка таблицы ждёт разделителя под собой, а маркер — своих слов.
    private static func lines(_ text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        let rows = lines.reversed().prefix { $0.hasPrefix("|") }.count
        if rows == 1 || rows == 2 {
            lines.removeLast(rows)
        } else if let last = lines.last, isMarker(last) {
            lines.removeLast()
        }
        let shown = inline(lines.joined(separator: "\n"))
        return shown.isEmpty ? nil : shown
    }

    /// Начало пункта, заголовка, цитаты, черты или задачи без единого слова.
    private static func isMarker(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        if ["[", "[ ", "[ ]", "[x", "[x]", "[X", "[X]"].contains(text) { return true }
        guard let first = text.first, text.count <= 10 else { return false }
        if "-*_=~".contains(first) { return text.count <= 3 && text.allSatisfy { $0 == first } }
        if first == "+" { return text.count == 1 }
        if first == "#" { return text.count <= 6 && text.allSatisfy { $0 == "#" } }
        if first == ">" { return text.allSatisfy { $0 == ">" } }
        guard let end = text.last, end == "." || end == ")", text.count > 1 else { return false }
        return text.dropLast().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Незакрытые `**`, `*`, `~~` и код закрываются, от ссылки до конца её адреса видны только слова, картинка ждёт целиком.
    static func inline(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 0x2A || $0 == 0x60 || $0 == 0x5B || $0 == 0x7E }) else { return text }
        var signs = Array(text.unicodeScalars)
        // Знаки внутри формул — не разметка.
        for span in MathText.spans(in: text) {
            let start = text.unicodeScalars.distance(from: text.startIndex, to: span.range.lowerBound)
            let count = text.unicodeScalars.distance(from: span.range.lowerBound, to: span.range.upperBound)
            for index in start..<start + count { signs[index] = "x" }
        }
        let count = signs.count
        var hidden = Set<Int>()
        var end = count
        /// Открытые выделения: знак, сколько их и где они начались.
        var open: [(mark: Unicode.Scalar, count: Int, start: Int)] = []
        var ticks = 0
        var index = 0

        func run(_ start: Int) -> Int {
            var stop = start
            while stop < count, signs[stop] == signs[start] { stop += 1 }
            return stop - start
        }
        func isBlank(_ from: Int) -> Bool {
            from >= end || (from..<end).allSatisfy { hidden.contains($0) || signs[$0].properties.isWhitespace }
        }

        while index < end {
            let sign = signs[index]
            let before = index > 0 ? signs[index - 1] : nil
            if sign == "\\" {
                index += 2
            } else if sign == "`" {
                let length = run(index)
                var close = index + length
                while close < count {
                    guard signs[close] == "`" else { close += 1; continue }
                    let found = run(close)
                    if found == length { break }
                    close += found
                }
                if close < count {
                    index = close + length
                } else {
                    if isBlank(index + length) { end = index } else { ticks = length }
                    index = count
                }
            } else if sign == "[" {
                index = link(from: index, before: before)
            } else if sign == "*" || sign == "~" {
                let length = run(index)
                if length <= 3, sign == "*" || length == 2 { emphasis(at: index, length: length, before: before) }
                index += length
            } else {
                index += 1
            }
        }

        /// Конец ссылки или место, откуда читать дальше.
        func link(from start: Int, before: Unicode.Scalar?) -> Int {
            var close = start + 1
            while close < count, signs[close] != "]" {
                if signs[close] == "[" || signs[close] == "\n" { return start + 1 }
                close += 1
            }
            let picture = before == "!"
            // Номер источника — не ссылка: дописанный остаётся, недописанный ждёт скобки.
            let numbers = signs[(start + 1)..<close].allSatisfy { ("0"..."9").contains($0) || $0 == "," || $0 == ";" || $0 == " " }
            guard close < count else {
                if !picture, isWord(before) { return start + 1 }
                if picture { end = start - 1 } else if numbers { end = start } else { hidden.insert(start) }
                return picture || numbers ? count : start + 1
            }
            if close + 1 == count {
                if picture { end = start - 1 } else if !numbers, !isWord(before) { hidden.formUnion([start, close]) }
                return start + 1
            }
            guard signs[close + 1] == "(" else { return start + 1 }
            var depth = 0
            for place in (close + 1)..<count {
                if signs[place] == "\n" { return start + 1 }
                if signs[place] == "(" { depth += 1 }
                if signs[place] == ")" { depth -= 1 }
                if depth == 0 { return place + 1 }
            }
            if picture {
                end = start - 1
            } else {
                hidden.insert(start)
                end = close
            }
            return picture ? count : start + 1
        }

        func isWord(_ sign: Unicode.Scalar?) -> Bool {
            guard let sign else { return false }
            return sign.properties.isAlphabetic || sign.properties.numericType != nil
        }

        func emphasis(at start: Int, length: Int, before: Unicode.Scalar?) {
            let next = start + length < end ? signs[start + length] : nil
            let spaceBefore = before?.properties.isWhitespace ?? true, spaceAfter = next?.properties.isWhitespace ?? true
            let markBefore = !spaceBefore && !isWord(before), markAfter = !spaceAfter && !isWord(next)
            var left = length
            if !spaceBefore, !markBefore || spaceAfter || markAfter, let place = open.lastIndex(where: { $0.mark == signs[start] }) {
                if open[place].count <= left {
                    left -= open[place].count
                    open.removeSubrange(place...)
                } else if next == nil {
                    // Закрывающий знак пришёл не целиком.
                    end = start
                    return
                } else if open[place].count == 3 {
                    open[place].count -= left
                    open.removeSubrange((place + 1)...)
                    left = 0
                }
            }
            guard left > 0 else { return }
            if next == nil {
                // Начало выделения без слов; «5*» — просто знак.
                if left == length, length > 1 || spaceBefore || before.map({ "([{«„“\"'—–-/|*~".unicodeScalars.contains($0) }) == true { end = start }
            } else if !spaceAfter, !markAfter || spaceBefore || markBefore {
                open.append((signs[start], left, start))
            }
        }

        // Выделение, от которого осталось одно начало, не показывается.
        while let last = open.last, ticks == 0, isBlank(last.start + last.count) {
            end = min(end, last.start)
            open.removeLast()
        }
        guard end < count || !hidden.isEmpty || !open.isEmpty || ticks > 0 else { return text }
        var shown = String.UnicodeScalarView()
        for (place, sign) in text.unicodeScalars.prefix(end).enumerated() where !hidden.contains(place) { shown.append(sign) }
        guard !open.isEmpty || ticks > 0 else { return String(shown) }
        // Закрывающие знаки — сразу за последним словом: после пробела они не закрыли бы ничего.
        var blank = String.UnicodeScalarView()
        while let last = shown.last, last.properties.isWhitespace {
            blank.insert(shown.removeLast(), at: blank.startIndex)
        }
        shown.append(contentsOf: String(repeating: "`", count: ticks).unicodeScalars)
        for mark in open.reversed() { shown.append(contentsOf: String(repeating: Character(mark.mark), count: mark.count).unicodeScalars) }
        shown.append(contentsOf: blank)
        return String(shown)
    }
}

/// Длинный растущий текст кусками: дописанное меняет только последний, и заново раскладывается только он.
enum TextPieces {
    /// Режется по переводам строк, куски — не короче `size` байт. Склеенные через перевод строки, они дают тот же текст.
    static func split(_ text: String, size: Int = 1500) -> [String] {
        var pieces: [String] = []
        var start = text.startIndex
        while let from = text.utf8.index(start, offsetBy: size, limitedBy: text.endIndex), let end = text.utf8[from...].firstIndex(of: 10) {
            pieces.append(String(text[start..<end]))
            start = text.utf8.index(after: end)
        }
        pieces.append(String(text[start...]))
        return pieces
    }
}

extension String {
    /// Начинается с тех же байтов: одно сравнение памяти вместо перебора знаков.
    func starts(withBytesOf old: String) -> Bool {
        guard utf8.count >= old.utf8.count else { return false }
        let same = utf8.withContiguousStorageIfAvailable { new in
            old.utf8.withContiguousStorageIfAvailable { old in old.isEmpty || memcmp(new.baseAddress!, old.baseAddress!, old.count) == 0 }
        }
        return (same ?? nil) ?? utf8.starts(with: old.utf8)
    }
}
