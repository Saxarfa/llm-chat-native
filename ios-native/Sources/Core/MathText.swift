import Foundation

/// Часть разобранной формулы (LaTeX).
indirect enum MathNode: Equatable {
    /// Вид знака: от него зависят пробелы вокруг.
    enum Role: Equatable {
        case ordinary, binary, relation, open, close, punctuation
    }

    /// `italic` — латинская буква-переменная.
    case symbol(String, Role, italic: Bool)
    /// Слова (`\text`) и имена функций. `bold` — `\mathbf`, `\textbf`.
    case text(String, bold: Bool)
    case function(String)
    /// Знак, которому в отдельной формуле пределы ставятся сверху и снизу (∑, ∏, lim).
    case large(String)
    case space(String)
    case row([MathNode])
    case fraction([MathNode], [MathNode], bar: Bool)
    case root(index: [MathNode], body: [MathNode])
    case script(base: [MathNode], sub: [MathNode], sup: [MathNode])
    case fence(left: String, body: [MathNode], right: String)
    case grid([[[MathNode]]], leading: Bool)
}

/// Кусок формулы одним начертанием. `rise` и `scale` — подъём и размер в долях размера текста (индексы, степени).
struct MathRun: Equatable {
    var text: String
    var rise: Double = 0
    var scale: Double = 1
    var italic = false
    var bold = false
}

/// Формулы в тексте ответа: где они (`spans`) и как их показать строкой (`runs`). Правила про доллар — как на сайте
/// (`frontend/src/markdownMath.ts`): цена «$5» — не формула.
enum MathText {
    struct Span: Equatable {
        /// Место вместе с ограничителями.
        let range: Range<String.Index>
        let tex: String
    }

    /// Формулы `$…$`, `$$…$$`, `\(…\)`, `\[…\]` вне кода и адресов ссылок.
    static func spans(in text: String) -> [Span] {
        // Ни «$», ни «\» — формул нет: байты перебираются в десятки раз быстрее, чем ищутся строки.
        guard text.utf8.contains(where: { $0 == 0x24 || $0 == 0x5C }),
              text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return [] }
        var result: [Span] = []
        var index = text.startIndex
        var previous: Character?
        while index < text.endIndex {
            let character = text[index]
            let rest = text[index...]
            if character == "`" {
                // Код: до такой же череды кавычек.
                let ticks = String(rest.prefix { $0 == "`" })
                let inside = rest.index(index, offsetBy: ticks.count)
                let end = closingTicks(ticks.count, in: text, from: inside) ?? inside
                index = end
                previous = "`"
                continue
            }
            if rest.hasPrefix("](") || rest.hasPrefix("http://") || rest.hasPrefix("https://") {
                let link = rest.hasPrefix("](")
                index = rest.firstIndex { $0.isWhitespace || (link && $0 == ")") } ?? text.endIndex
                previous = " "
                continue
            }
            if let found = span(at: index, in: text, previous: previous) {
                result.append(found)
                index = found.range.upperBound
                previous = "$"
                continue
            }
            if character == "\\" {
                // Экранированный знак (`\$`) формулу не открывает.
                index = text.index(after: index)
                if index < text.endIndex {
                    previous = text[index]
                    index = text.index(after: index)
                }
                continue
            }
            if character == "$" {
                let dollars = rest.prefix { $0 == "$" }
                index = dollars.endIndex
                previous = "$"
                continue
            }
            previous = character
            index = text.index(after: index)
        }
        return result
    }

    private static func closingTicks(_ count: Int, in text: String, from start: String.Index) -> String.Index? {
        var index = start
        while let tick = text[index...].firstIndex(of: "`") {
            let run = text[tick...].prefix { $0 == "`" }
            if run.count == count { return run.endIndex }
            index = run.endIndex
        }
        return nil
    }

    private static func span(at start: String.Index, in text: String, previous: Character?) -> Span? {
        let rest = text[start...]
        for (open, close) in [("$$", "$$"), ("\\(", "\\)"), ("\\[", "\\]")] where rest.hasPrefix(open) {
            let inside = text.index(start, offsetBy: 2)
            guard let end = closing(close, in: text, from: inside) else { return nil }
            let tex = text[inside..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tex.isEmpty, open == "$$" || !plainBrackets(tex, block: open == "\\[") else { return nil }
            return Span(range: start..<text.index(end, offsetBy: 2), tex: tex)
        }
        guard rest.first == "$", mayBegin(at: start, in: text, previous: previous) else { return nil }
        let inside = text.index(after: start)
        guard inside < text.endIndex else { return nil }
        let padded = text[inside].isWhitespace
        var from = inside
        while let end = closing("$", in: text, from: from) {
            let next = text.index(after: end)
            let digitAfter = next < text.endIndex && text[next].isNumber
            let spaceBefore = end > inside && text[text.index(before: end)].isWhitespace
            let tex = text[inside..<end]
            if !tex.allSatisfy(\.isWhitespace), !digitAfter, spaceBefore == padded,
               !padded || (tex.contains(where: texSigns.contains) && tex.allSatisfy(\.isASCII)) {
                return Span(range: start..<next, tex: tex.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            // Следующий доллар начинает своё: этот стоял сам по себе (`$HOME, $PATH и $x$`).
            if spaceBefore, next < text.endIndex, !text[next].isWhitespace, mayBegin(at: end, in: text, previous: " ") {
                return nil
            }
            from = next
        }
        return nil
    }

    private static let texSigns: Set<Character> = ["\\", "^", "_", "=", "+", "*", "/", "<", ">", "{", "}", "|"]

    /// Доллар после латинской буквы или цифры («US$», «100$») или перед ценой — деньги.
    private static func mayBegin(at start: String.Index, in text: String, previous: Character?) -> Bool {
        if let previous, previous.isASCII, previous.isLetter || previous.isNumber { return false }
        return !currency(text[text.index(after: start)...])
    }

    /// `\(…\)` и `\[…\]` в Markdown — ещё и обычные скобки: слова, номер источника, пустой флажок.
    private static func plainBrackets(_ inside: String, block: Bool) -> Bool {
        if inside.hasPrefix("$") || inside.hasSuffix("$") { return true }
        guard !inside.contains(where: texSigns.contains) else { return false }
        guard block else { return !inside.allSatisfy(\.isASCII) }
        return inside.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || ".,;:!?…–—-".contains($0) }
    }

    /// Закрывающий ограничитель: не экранированный и в том же абзаце.
    private static func closing(_ mark: String, in text: String, from start: String.Index) -> String.Index? {
        var index = start
        while index < text.endIndex {
            if text[index...].hasPrefix(mark) { return index }
            if text[index...].hasPrefix("\n\n") || text[index] == "`" { return nil }
            index = text.index(after: index)
            // Знак после обратной черты — часть команды (`\$`, `\\`).
            if text[text.index(before: index)] == "\\", index < text.endIndex {
                index = text.index(after: index)
            }
        }
        return nil
    }

    /// После доллара стоит цена («5», «1,50», «10–20»), а не формула (`2x$`, `2 + 2$`). `text` — с первого знака
    /// после доллара.
    private static func currency(_ text: Substring) -> Bool {
        guard let first = text.first, first.isASCII, first.isNumber else { return false }
        // Отдельная строка: у `Substring` якорь `^` считался бы от начала всего текста.
        let head = String(text.prefix(80))
        guard let amount = head.range(of: #"^\d+(?:[.,]\d+)*(?:[–—-]\d+(?:[.,]\d+)*)?"#, options: .regularExpression) else {
            return false
        }
        let suffix = String(head[amount.upperBound...].drop { $0.isWhitespace })
        if suffix.hasPrefix("$") { return false }
        for pattern in [#"^[+=^_/{\\<>-]"#, #"^\*(?!\*)\s*[\dA-Za-z\\({]"#, #"^[a-zA-Z](?=[\s$^_+*=/])"#]
        where suffix.range(of: pattern, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    static func parse(_ tex: String) -> [MathNode] {
        var parser = MathParser(tex)
        return parser.parse()
    }

    // MARK: - Строкой

    /// Формула одной строкой: дроби через «/», корни через «√», индексы и степени — настоящие. `continued` — слева уже
    /// стоит часть формулы: знак в начале двуместный.
    static func runs(_ nodes: [MathNode], continued: Bool = false) -> [MathRun] {
        var writer = MathWriter(continued: continued)
        writer.write(nodes, rise: 0, scale: 1, bold: false)
        return writer.runs
    }

    /// Формула текстом без начертаний — для выделения и чтения вслух.
    static func plain(_ tex: String) -> String {
        runs(parse(tex)).map { $0.rise == 0 ? $0.text : shifted($0.text, up: $0.rise > 0) }.joined()
    }

    /// Текст, где вместо каждой формулы — её вид без начертаний.
    static func replacingFormulas(in text: String) -> String {
        var result = text
        for span in spans(in: text).reversed() { result.replaceSubrange(span.range, with: plain(span.tex)) }
        return result
    }

    /// Степень или индекс знаками Unicode; чего там нет — через `^` и `_`.
    static func shifted(_ text: String, up: Bool) -> String {
        let table = up ? superscripts : subscripts
        let mapped = text.compactMap { table[$0] }
        if mapped.count == text.count { return String(mapped) }
        return (up ? "^" : "_") + (text.count == 1 ? text : "(" + text + ")")
    }

    private static let superscripts = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()ni∘′", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ°′"))
    private static let subscripts = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()aeoxhklmnpstijruv", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼᵣᵤᵥ"))
}

/// Собирает формулу в строку.
private struct MathWriter {
    private(set) var runs: [MathRun] = []
    /// Что стоит слева: от этого зависит, двуместный ли знак и нужен ли пробел. `function` — имя функции,
    /// `fraction` — дробь через «/», nil — начало.
    private enum Left { case ordinary, operation, open, function, fraction }
    private var left: Left?

    init(continued: Bool) {
        left = continued ? .ordinary : nil
    }

    mutating func write(_ nodes: [MathNode], rise: Double, scale: Double, bold: Bool) {
        for node in nodes { write(node, rise: rise, scale: scale, bold: bold) }
    }

    private mutating func append(_ text: String, rise: Double, scale: Double, italic: Bool = false, bold: Bool) {
        guard !text.isEmpty else { return }
        if let last = runs.last, last.rise == rise, last.scale == scale, last.italic == italic, last.bold == bold {
            runs[runs.count - 1].text += text
        } else {
            runs.append(MathRun(text: text, rise: rise, scale: scale, italic: italic, bold: bold))
        }
    }

    private mutating func write(_ node: MathNode, rise: Double, scale: Double, bold: Bool) {
        // В индексах пробелов вокруг знаков нет.
        let small = scale < 1
        func spaced(_ text: String) -> String { small ? text : " " + text + " " }
        switch node {
        case .symbol(let text, let role, let italic):
            switch role {
            case .ordinary:
                gap(small: small, rise: rise, scale: scale, bold: bold)
                append(text, rise: rise, scale: scale, italic: italic, bold: bold)
                left = .ordinary
            case .binary:
                let unary = left == nil || left == .operation || left == .open
                append(unary ? text : spaced(text), rise: rise, scale: scale, bold: bold)
                left = unary ? .open : .operation
            case .relation:
                append(left == nil ? text + (small ? "" : " ") : spaced(text), rise: rise, scale: scale, bold: bold)
                left = .operation
            case .open:
                if left == .fraction { gap(small: small, rise: rise, scale: scale, bold: bold) }
                append(text, rise: rise, scale: scale, bold: bold)
                left = .open
            case .close:
                append(text, rise: rise, scale: scale, bold: bold)
                left = .ordinary
            case .punctuation:
                append(small ? text : text + " ", rise: rise, scale: scale, bold: bold)
                left = .open
            }
        case .text(let text, let strong):
            if left == .function || left == .fraction { gap(small: small, rise: rise, scale: scale, bold: bold) }
            append(text, rise: rise, scale: scale, bold: bold || strong)
            left = .ordinary
        case .function(let name):
            if left == .ordinary || left == .function || left == .fraction { thin(rise: rise, scale: scale, bold: bold) }
            append(name, rise: rise, scale: scale, bold: bold)
            left = .function
        case .large(let sign):
            if left == .ordinary || left == .function || left == .fraction { thin(rise: rise, scale: scale, bold: bold) }
            append(sign, rise: rise, scale: scale, bold: bold)
            left = .function
        case .space(let text):
            append(text, rise: rise, scale: scale, bold: bold)
            if left == .function || left == .fraction { left = .ordinary }
        case .row(let nodes):
            write(nodes, rise: rise, scale: scale, bold: bold)
        case .fraction(let top, let bottom, let bar):
            if left == .ordinary || left == .function || left == .fraction { thin(rise: rise, scale: scale, bold: bold) }
            part(top, wrapped: bar && !MathWriter.simple(top, product: true), rise: rise, scale: scale, bold: bold)
            append(bar ? "/" : "; ", rise: rise, scale: scale, bold: bold)
            part(bottom, wrapped: bar && !MathWriter.simple(bottom, product: false), rise: rise, scale: scale, bold: bold)
            left = .fraction
        case .root(let index, let body):
            gap(small: small, rise: rise, scale: scale, bold: bold)
            if !index.isEmpty {
                part(index, wrapped: false, rise: rise + 0.33 * scale, scale: scale * 0.7, bold: bold)
            }
            append("√", rise: rise, scale: scale, bold: bold)
            part(body, wrapped: !MathWriter.simple(body, product: false), rise: rise, scale: scale, bold: bold)
            left = .ordinary
        case .script(let base, let sub, let sup):
            write(base, rise: rise, scale: scale, bold: bold)
            let after = left
            if !sub.isEmpty { part(sub, wrapped: false, rise: rise - 0.14 * scale, scale: scale * 0.7, bold: bold) }
            if !sup.isEmpty { part(sup, wrapped: false, rise: rise + 0.33 * scale, scale: scale * 0.7, bold: bold) }
            left = after
        case .fence(let open, let body, let close):
            gap(small: small, rise: rise, scale: scale, bold: bold)
            append(open, rise: rise, scale: scale, bold: bold)
            left = .open
            write(body, rise: rise, scale: scale, bold: bold)
            append(close, rise: rise, scale: scale, bold: bold)
            left = .ordinary
        case .grid(let rows, _):
            for (number, row) in rows.enumerated() {
                if number > 0 { append("; ", rise: rise, scale: scale, bold: bold) }
                for (column, cell) in row.enumerated() {
                    if column > 0 { append(" ", rise: rise, scale: scale, bold: bold) }
                    left = nil
                    write(cell, rise: rise, scale: scale, bold: bold)
                }
            }
            left = .ordinary
        }
    }

    /// Самостоятельная часть (числитель, индекс): знаки в ней считаются с начала.
    private mutating func part(_ nodes: [MathNode], wrapped: Bool, rise: Double, scale: Double, bold: Bool) {
        if wrapped { append("(", rise: rise, scale: scale, bold: bold) }
        left = nil
        write(nodes, rise: rise, scale: scale, bold: bold)
        if wrapped { append(")", rise: rise, scale: scale, bold: bold) }
    }

    /// Тонкий пробел после имени функции и после дроби.
    private mutating func gap(small: Bool, rise: Double, scale: Double, bold: Bool) {
        if left == .function || left == .fraction { thin(rise: rise, scale: scale, bold: bold) }
    }

    private mutating func thin(rise: Double, scale: Double, bold: Bool) {
        append("\u{2009}", rise: rise, scale: scale, bold: bold)
    }

    /// Можно ли писать часть дроби или корня без скобок: одно число, буква, слово; `product` — ещё и произведение.
    private static func simple(_ nodes: [MathNode], product: Bool) -> Bool {
        guard product || nodes.count <= 1 else { return false }
        return nodes.allSatisfy { node in
            switch node {
            case .symbol(_, let role, _): return role == .ordinary
            case .text: return true
            case .fence: return true
            case .row(let inner): return simple(inner, product: product)
            case .script(let base, _, _): return simple(base, product: product)
            default: return false
            }
        }
    }
}

/// Разбор LaTeX. Нестрогий: незнакомая команда показывается как есть, незакрытая скобка закрывается в конце.
struct MathParser {
    private let source: [Character]
    private var position = 0
    private var depth = 0
    /// Глубже вложенность не разбирается: защита стека от испорченного ответа.
    private static let maxDepth = 30

    init(_ tex: String) {
        source = Array(tex)
    }

    mutating func parse() -> [MathNode] {
        var result: [MathNode] = []
        while position < source.count {
            let before = position
            result += row()
            // Лишняя `}`, `&` или `\right`: пропускаем и идём дальше.
            if position < source.count, position == before || stops() { skipStop() }
        }
        return result
    }

    private var current: Character? { position < source.count ? source[position] : nil }

    /// Команда на текущем месте, не сдвигаясь: имя без обратной черты.
    private func peekCommand() -> String? {
        guard current == "\\", position + 1 < source.count else { return nil }
        var end = position + 1
        guard Self.latin(source[end]) else { return String(source[end]) }
        while end < source.count, Self.latin(source[end]) { end += 1 }
        return String(source[(position + 1)..<end])
    }

    private static func latin(_ character: Character) -> Bool {
        character.isASCII && character.isLetter
    }

    private mutating func takeCommand() -> String {
        guard let name = peekCommand() else {
            position += 1
            return ""
        }
        position += 1 + name.count
        return name
    }

    /// Здесь кончается ряд: `}`, `&`, `\\`, `\right`, `\end`.
    private func stops() -> Bool {
        guard let current else { return true }
        if current == "}" || current == "&" { return true }
        guard let name = peekCommand() else { return false }
        return name == "\\" || name == "right" || name == "end" || name == "cr"
    }

    private mutating func skipStop() {
        guard let current else { return }
        if current == "\\" {
            let name = takeCommand()
            if name == "right" { _ = delimiter() }
            if name == "end" { _ = rawGroup() }
        } else {
            position += 1
        }
    }

    private mutating func skipSpaces() {
        while let current, current.isWhitespace { position += 1 }
    }

    private mutating func row() -> [MathNode] {
        guard depth < Self.maxDepth else {
            position = source.count
            return []
        }
        depth += 1
        defer { depth -= 1 }
        var result: [MathNode] = []
        while true {
            skipSpaces()
            guard !stops() else { return result }
            if current == "^" || current == "_" {
                attachScript(to: &result)
            } else {
                result += atom()
            }
        }
    }

    private mutating func attachScript(to nodes: inout [MathNode]) {
        let upper = current == "^"
        position += 1
        let value = argument()
        var base: [MathNode] = [], sub: [MathNode] = [], sup: [MathNode] = []
        if let last = nodes.popLast() {
            // Вторая степень подряд (`x^a^b`, ошибка в LaTeX) дописывается к первой: вложенность не растёт.
            if case .script(let inner, let low, let high) = last {
                (base, sub, sup) = (inner, low, high)
            } else {
                base = [last]
            }
        }
        // Градус: `20^\circ`.
        if upper, value == [.symbol("∘", .binary, italic: false)] {
            sup += [.symbol("∘", .ordinary, italic: false)]
        } else if upper {
            sup += value
        } else {
            sub += value
        }
        nodes.append(.script(base: base, sub: sub, sup: sup))
    }

    /// Аргумент команды: группа в `{}` или один знак.
    private mutating func argument() -> [MathNode] {
        skipSpaces()
        guard let character = current else { return [] }
        if character == "{" { return group() }
        guard !stops(), depth < Self.maxDepth else { return [] }
        if character.isNumber {
            position += 1
            return [.symbol(String(character), .ordinary, italic: false)]
        }
        depth += 1
        defer { depth -= 1 }
        return atom()
    }

    private mutating func group() -> [MathNode] {
        position += 1
        var result = row()
        // Внутри группы `&` и `\\` вне таблицы ничего не значат.
        while let character = current, character != "}" {
            let before = position
            skipStop()
            result += row()
            if position == before { break }
        }
        if current == "}" { position += 1 }
        return result
    }

    /// Содержимое `{…}` без разбора.
    private mutating func rawGroup() -> String {
        skipSpaces()
        guard current == "{" else {
            guard let character = current else { return "" }
            position += 1
            return String(character)
        }
        position += 1
        var level = 1
        var text = ""
        while let character = current {
            position += 1
            if character == "\\", let next = current {
                position += 1
                text += "\\" + String(next)
                continue
            }
            if character == "{" { level += 1 }
            if character == "}" {
                level -= 1
                if level == 0 { break }
            }
            text.append(character)
        }
        return text
    }

    /// Слова из `\text{…}`: экранированные знаки и формулы внутри показываются обычным текстом.
    private static func words(_ raw: String) -> String {
        var text = raw
        for mark in ["%", "$", "&", "#", "_", "{", "}"] {
            text = text.replacingOccurrences(of: "\\" + mark, with: mark)
        }
        return text.replacingOccurrences(of: "~", with: " ")
    }

    /// Необязательный аргумент `[…]`.
    private mutating func optional() -> String? {
        skipSpaces()
        guard current == "[", let end = source[position...].firstIndex(of: "]") else { return nil }
        let text = String(source[(position + 1)..<end])
        position = end + 1
        return text
    }

    /// Скобка после `\left`, `\right`, `\big…`: пустая строка — «.».
    private mutating func delimiter() -> String {
        skipSpaces()
        guard let character = current else { return "" }
        if character == "\\" {
            let name = takeCommand()
            return MathSymbols.delimiters[name] ?? MathSymbols.all[name]?.0 ?? ""
        }
        position += 1
        switch character {
        case ".": return ""
        case "<": return "⟨"
        case ">": return "⟩"
        default: return String(character)
        }
    }

    private mutating func atom() -> [MathNode] {
        guard let character = current else { return [] }
        if character == "{" {
            let inner = group()
            // Одинокий знак в скобках — без пробелов вокруг: десятичная запятая `2{,}7`.
            if inner.count == 1, case .symbol(let text, _, let italic) = inner[0] {
                return [.symbol(text, .ordinary, italic: italic)]
            }
            return [.row(inner)]
        }
        if character == "\\" { return command() }
        position += 1
        if character.isNumber {
            var text = String(character)
            while let next = current {
                let decimal = (next == "." || next == ",") && position + 1 < source.count && source[position + 1].isNumber
                guard next.isNumber || decimal else { break }
                text.append(next)
                position += 1
            }
            return [.symbol(text, .ordinary, italic: false)]
        }
        if Self.latin(character) { return [.symbol(String(character), .ordinary, italic: true)] }
        switch character {
        case "+": return [.symbol("+", .binary, italic: false)]
        case "-", "−": return [.symbol("−", .binary, italic: false)]
        case "*": return [.symbol("∗", .binary, italic: false)]
        case "×", "·", "÷", "±": return [.symbol(String(character), .binary, italic: false)]
        case "=", "<", ">", "≤", "≥", "≈", "≠", "→", "∈", ":":
            return [.symbol(String(character), .relation, italic: false)]
        case "(", "[": return [.symbol(String(character), .open, italic: false)]
        case ")", "]": return [.symbol(String(character), .close, italic: false)]
        case ",", ";": return [.symbol(String(character), .punctuation, italic: false)]
        case "'", "’": return [.symbol("′", .ordinary, italic: false)]
        case "~": return [.space(" ")]
        case "$": return []
        default: return [.symbol(String(character), .ordinary, italic: false)]
        }
    }

    private mutating func command() -> [MathNode] {
        let name = takeCommand()
        switch name {
        case "": return []
        case "frac", "dfrac", "tfrac", "cfrac":
            let top = argument()
            return [.fraction(top, argument(), bar: true)]
        case "binom", "dbinom", "tbinom":
            let top = argument()
            return [.fence(left: "(", body: [.fraction(top, argument(), bar: false)], right: ")")]
        case "sqrt":
            let index = optional().map { MathText.parse($0) } ?? []
            return [.root(index: index, body: argument())]
        case "text", "textrm", "textnormal", "textit", "textsf", "mbox", "mathrm", "mathsf", "mathtt", "texttt", "rm", "ce":
            if name == "rm" { return [] }
            return [.text(Self.words(rawGroup()), bold: false)]
        case "textbf":
            return [.text(Self.words(rawGroup()), bold: true)]
        case "mathbf", "boldsymbol", "bm", "pmb":
            let value = argument()
            return [.text(MathText.runs(value).map(\.text).joined(), bold: true)]
        case "operatorname":
            if current == "*" { position += 1 }
            return [.function(Self.words(rawGroup()))]
        case "mathit", "mathnormal", "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "boxed", "cancel",
             "mathop", "mathbin", "mathrel", "mathord", "underbrace", "overbrace", "phantom", "smash":
            // Оформление, которого в строке нет: содержимое идёт следующей группой как есть.
            if name == "phantom" { _ = rawGroup() }
            return []
        case "mathbb", "mathcal", "mathscr", "mathfrak":
            return [.symbol(MathSymbols.alphabet(rawGroup(), style: name), .ordinary, italic: false)]
        case "color":
            _ = rawGroup()
            return []
        case "textcolor", "colorbox":
            _ = rawGroup()
            return [.row(argument())]
        case "label", "nonumber", "notag", "hline", "vspace", "hspace":
            if name == "label" || name == "vspace" || name == "hspace" { _ = rawGroup() }
            return []
        case "tag":
            return [.space("   "), .text("(" + Self.words(rawGroup()) + ")", bold: false)]
        case "overset", "stackrel":
            let top = argument()
            return [.script(base: argument(), sub: [], sup: top)]
        case "underset":
            let bottom = argument()
            return [.script(base: argument(), sub: bottom, sup: [])]
        case "xrightarrow", "xleftarrow":
            _ = optional()
            let arrow = name == "xrightarrow" ? "⟶" : "⟵"
            return [.script(base: [.symbol(arrow, .relation, italic: false)], sub: [], sup: argument())]
        case "pmod":
            return [.space(" "), .text("(mod ", bold: false), .row(argument()), .text(")", bold: false)]
        case "bmod", "mod":
            return [.symbol("mod", .binary, italic: false)]
        case "not":
            let value = argument()
            guard case .symbol(let text, let role, _)? = value.first else { return value }
            return [.symbol(MathSymbols.negated[text] ?? text + "\u{338}", role, italic: false)]
        case "left":
            return [fence()]
        case "middle":
            return [.symbol(delimiter(), .ordinary, italic: false)]
        case "big", "Big", "bigg", "Bigg", "bigl", "Bigl", "biggl", "Biggl", "bigr", "Bigr", "biggr", "Biggr", "bigm", "Bigm":
            let mark = delimiter()
            let role: MathNode.Role = ["(", "[", "{", "⟨", "⌊", "⌈"].contains(mark) ? .open
                : [")", "]", "}", "⟩", "⌋", "⌉"].contains(mark) ? .close : .ordinary
            return [.symbol(mark, role, italic: false)]
        case "begin":
            return environment(rawGroup())
        default:
            break
        }
        if let mark = MathSymbols.accents[name] { return accent(mark, all: name == "overline" || name == "underline") }
        if let space = MathSymbols.spaces[name] { return [.space(space)] }
        if let sign = MathSymbols.large[name] { return [.large(sign)] }
        if MathSymbols.functions.contains(name) { return [.function(name)] }
        if let symbol = MathSymbols.all[name] { return [.symbol(symbol.0, symbol.1, italic: false)] }
        if let mark = MathSymbols.delimiters[name] {
            let role: MathNode.Role = MathSymbols.openers.contains(name) ? .open
                : MathSymbols.closers.contains(name) ? .close : .ordinary
            return [.symbol(mark, role, italic: false)]
        }
        // Экранированный знак (`\%`) — сам знак, незнакомая команда — как написана.
        guard let first = name.first, Self.latin(first) else { return [.symbol(name, .ordinary, italic: false)] }
        return [.text("\\" + name, bold: false)]
    }

    private mutating func accent(_ mark: String, all: Bool) -> [MathNode] {
        let value = argument()
        let text = MathText.runs(value).map(\.text).joined()
        guard !text.isEmpty else { return [] }
        let marked: String
        if all {
            marked = text.map { $0 == " " ? " " : String($0) + mark }.joined()
        } else {
            marked = String(text.prefix(1)) + mark + String(text.dropFirst())
        }
        let italic = text.count == 1 && Self.latin(text[text.startIndex])
        return [.symbol(marked, .ordinary, italic: italic)]
    }

    private mutating func fence() -> MathNode {
        let open = delimiter()
        var body = row()
        while let character = current, peekCommand() != "right" {
            // `&`, `\\` внутри скобок пропускаются; `}` и `\end` закрывают то, что снаружи.
            guard character == "&" || peekCommand() == "\\" || peekCommand() == "cr" else { break }
            skipStop()
            body += row()
        }
        var close = ""
        if peekCommand() == "right" {
            _ = takeCommand()
            close = delimiter()
        }
        return .fence(left: open, body: body, right: close)
    }

    private mutating func environment(_ name: String) -> [MathNode] {
        let kind = name.hasSuffix("*") ? String(name.dropLast()) : name
        if kind == "array" || kind == "alignedat" || kind == "alignat" { _ = rawGroup() }
        var rows: [[[MathNode]]] = [[]]
        while position < source.count {
            let before = position
            let cell = row()
            rows[rows.count - 1].append(cell)
            guard let character = current else { break }
            if character == "&" {
                position += 1
            } else if let command = peekCommand(), command == "\\" || command == "cr" {
                _ = takeCommand()
                // Отступ после `\\`: `\\[4pt]`.
                if current == "[" { _ = optional() }
                rows.append([])
            } else if peekCommand() == "end" {
                _ = takeCommand()
                _ = rawGroup()
                break
            } else if character == "}" {
                break
            } else {
                skipStop()
            }
            if position == before { break }
        }
        // Пустая последняя строка (`\\` перед `\end`).
        if let last = rows.last, last.allSatisfy(\.isEmpty) { rows.removeLast() }
        guard !rows.isEmpty else { return [] }
        let aligned = ["cases", "aligned", "align", "alignedat", "alignat", "split", "dcases", "rcases"].contains(kind)
        let grid = MathNode.grid(rows, leading: aligned)
        switch kind {
        case "pmatrix": return [.fence(left: "(", body: [grid], right: ")")]
        case "bmatrix": return [.fence(left: "[", body: [grid], right: "]")]
        case "Bmatrix": return [.fence(left: "{", body: [grid], right: "}")]
        case "vmatrix": return [.fence(left: "|", body: [grid], right: "|")]
        case "Vmatrix": return [.fence(left: "‖", body: [grid], right: "‖")]
        case "cases", "dcases": return [.fence(left: "{", body: [grid], right: "")]
        case "rcases": return [.fence(left: "", body: [grid], right: "}")]
        default: return [grid]
        }
    }
}

/// Знаки LaTeX.
enum MathSymbols {
    static let all: [String: (String, MathNode.Role)] = {
        var table: [String: (String, MathNode.Role)] = [:]
        func add(_ role: MathNode.Role, _ list: String) {
            for pair in list.split(separator: " ") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { table[String(parts[0])] = (String(parts[1]), role) }
            }
        }
        add(.ordinary, "alpha=α beta=β gamma=γ delta=δ epsilon=ϵ varepsilon=ε zeta=ζ eta=η theta=θ vartheta=ϑ iota=ι kappa=κ lambda=λ mu=μ nu=ν xi=ξ omicron=ο pi=π varpi=ϖ rho=ρ varrho=ϱ sigma=σ varsigma=ς tau=τ upsilon=υ phi=ϕ varphi=φ chi=χ psi=ψ omega=ω")
        add(.ordinary, "Gamma=Γ Delta=Δ Theta=Θ Lambda=Λ Xi=Ξ Pi=Π Sigma=Σ Upsilon=Υ Phi=Φ Psi=Ψ Omega=Ω")
        add(.ordinary, "infty=∞ partial=∂ nabla=∇ hbar=ℏ hslash=ℏ ell=ℓ Re=ℜ Im=ℑ aleph=ℵ wp=℘ emptyset=∅ varnothing=∅ forall=∀ exists=∃ nexists=∄ neg=¬ lnot=¬ top=⊤ bot=⊥ angle=∠ triangle=△ square=□ degree=° prime=′ dagger=† ddagger=‡ checkmark=✓ imath=ı jmath=ȷ ldots=… dots=… dotsc=… dotsb=⋯ cdots=⋯ vdots=⋮ ddots=⋱ odot=⊙ star=⋆ bullet=• S=§ P=¶ euro=€ pounds=£ therefore=∴ because=∵ blacksquare=■ Box=□ clubsuit=♣ diamondsuit=♢ heartsuit=♡ spadesuit=♠")
        add(.binary, "times=× cdot=· div=÷ pm=± mp=∓ ast=∗ circ=∘ oplus=⊕ ominus=⊖ otimes=⊗ oslash=⊘ cup=∪ cap=∩ setminus=∖ wedge=∧ land=∧ vee=∨ lor=∨ sqcup=⊔ sqcap=⊓ uplus=⊎ amalg=⨿ bigtriangleup=△")
        add(.relation, "leq=≤ le=≤ leqslant=≤ geq=≥ ge=≥ geqslant=≥ neq=≠ ne=≠ approx=≈ equiv=≡ sim=∼ simeq=≃ cong=≅ propto=∝ ll=≪ gg=≫ lesssim=≲ gtrsim=≳ prec=≺ succ=≻ preceq=⪯ succeq=⪰ in=∈ notin=∉ ni=∋ subset=⊂ supset=⊃ subseteq=⊆ supseteq=⊇ subsetneq=⊊ mid=∣ nmid=∤ parallel=∥ perp=⊥ models=⊨ vdash=⊢ dashv=⊣ asymp=≍ doteq=≐ triangleq=≜ coloneqq=≔ to=→ rightarrow=→ leftarrow=← gets=← leftrightarrow=↔ Rightarrow=⇒ Leftarrow=⇐ Leftrightarrow=⇔ implies=⟹ impliedby=⟸ iff=⟺ longrightarrow=⟶ longleftarrow=⟵ longleftrightarrow=⟷ Longrightarrow=⟹ Longleftarrow=⟸ Longleftrightarrow=⟺ mapsto=↦ longmapsto=⟼ hookrightarrow=↪ hookleftarrow=↩ rightharpoonup=⇀ rightleftharpoons=⇌ uparrow=↑ downarrow=↓ updownarrow=↕ Uparrow=⇑ Downarrow=⇓ nearrow=↗ searrow=↘ swarrow=↙ nwarrow=↖ rightsquigarrow=⇝ colon=:")
        return table
    }()

    static let large: [String: String] = [
        "sum": "∑", "prod": "∏", "coprod": "∐", "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "bigotimes": "⨂",
        "bigvee": "⋁", "bigwedge": "⋀", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "lim": "lim", "limsup": "lim sup", "liminf": "lim inf", "max": "max", "min": "min", "sup": "sup", "inf": "inf",
        "argmax": "arg max", "argmin": "arg min",
    ]

    /// Пределы у интегралов стоят справа и в отдельной формуле.
    static let integrals: Set<String> = ["∫", "∬", "∭", "∮"]

    static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth", "tg", "ctg",
        "arctg", "log", "ln", "lg", "exp", "det", "dim", "ker", "deg", "gcd", "hom", "arg", "Pr",
    ]

    static let spaces: [String: String] = [
        ",": "\u{2009}", ":": "\u{2005}", ">": "\u{2005}", ";": "\u{2004}", " ": " ", "quad": "\u{2003}",
        "qquad": "\u{2003}\u{2003}", "!": "", "thinspace": "\u{2009}", "enspace": "\u{2002}", "space": " ",
    ]

    static let accents: [String: String] = [
        "hat": "\u{302}", "widehat": "\u{302}", "bar": "\u{304}", "overline": "\u{305}", "underline": "\u{332}",
        "vec": "\u{20D7}", "overrightarrow": "\u{20D7}", "dot": "\u{307}", "ddot": "\u{308}", "tilde": "\u{303}",
        "widetilde": "\u{303}", "check": "\u{30C}", "breve": "\u{306}", "acute": "\u{301}", "grave": "\u{300}",
        "mathring": "\u{30A}",
    ]

    static let delimiters: [String: String] = [
        "{": "{", "}": "}", "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]", "langle": "⟨", "rangle": "⟩",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "|": "‖", "Vert": "‖", "vert": "|", "lvert": "|",
        "rvert": "|", "lVert": "‖", "rVert": "‖", "backslash": "\\",
    ]
    static let openers: Set<String> = ["{", "lbrace", "lbrack", "langle", "lfloor", "lceil", "lvert", "lVert"]
    static let closers: Set<String> = ["}", "rbrace", "rbrack", "rangle", "rfloor", "rceil", "rvert", "rVert"]

    static let negated: [String: String] = [
        "=": "≠", "∈": "∉", "<": "≮", ">": "≯", "≤": "≰", "≥": "≱", "⊂": "⊄", "⊆": "⊈", "≡": "≢", "∼": "≁", "≈": "≉",
        "∃": "∄", "∥": "∦", "∣": "∤", "→": "↛", "⇒": "⇏",
    ]

    private static let doubleStruck: [Character: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "H": "ℍ", "E": "𝔼", "F": "𝔽", "D": "𝔻", "K": "𝕂",
        "1": "𝟙",
    ]
    private static let script: [Character: String] = [
        "B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ",
    ]
    private static let fraktur: [Character: String] = ["C": "ℭ", "H": "ℌ", "I": "ℑ", "R": "ℜ", "Z": "ℨ"]

    /// Буквы ажурного, рукописного и готического начертаний — отдельные знаки Unicode.
    static func alphabet(_ text: String, style: String) -> String {
        text.map { character -> String in
            switch style {
            case "mathbb":
                return doubleStruck[character] ?? String(character)
            case "mathfrak":
                return fraktur[character] ?? shifted(character, upper: 0x1D504, lower: 0x1D51E)
            default:
                return script[character] ?? shifted(character, upper: 0x1D49C, lower: nil)
            }
        }.joined()
    }

    private static func shifted(_ character: Character, upper: UInt32, lower: UInt32?) -> String {
        guard let value = character.asciiValue else { return String(character) }
        var code: UInt32?
        if (65...90).contains(value) { code = upper + UInt32(value) - 65 }
        if (97...122).contains(value), let lower { code = lower + UInt32(value) - 97 }
        guard let code, let scalar = Unicode.Scalar(code) else { return String(character) }
        return String(Character(scalar))
    }
}
