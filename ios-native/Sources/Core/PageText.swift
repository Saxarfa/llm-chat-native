import Foundation

/// Текст веб-страницы без скриптов, меню и подвала — для чтения на самом телефоне (у ПК — `webreader.rs`).
struct PageText: Equatable {
    var title = ""
    var text = ""
    var date: String?

    private static let skipped: Set<String> = ["script", "style", "noscript", "svg", "nav", "footer", "header", "aside", "form",
                                               "template", "iframe", "button", "select"]
    private static let breaks: Set<String> = ["p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section", "article",
                                              "main", "blockquote", "pre", "ul", "ol", "table", "dt", "dd"]
    /// После этих — новая строка, но не абзац.
    private static let inline: Set<String> = ["br", "li", "tr"]
    /// У этих тегов нет закрывающей пары.
    private static let empty: Set<String> = ["br", "img", "meta", "link", "input", "hr", "source", "wbr", "col", "area", "base", "embed", "track"]

    static func parse(_ html: String) -> PageText {
        var page = PageText()
        var whole = Collector(), article = Collector()
        var skip: [String] = []
        var inArticle = 0
        var inTitle = false
        let chars = Array(html)
        var index = 0
        while index < chars.count {
            guard chars[index] == "<" else {
                let start = index
                while index < chars.count, chars[index] != "<" { index += 1 }
                let piece = entities(String(chars[start..<index]))
                if inTitle {
                    page.title += piece
                } else if skip.isEmpty {
                    whole.add(piece)
                    if inArticle > 0 { article.add(piece) }
                }
                continue
            }
            if matches(chars, index, "<!--") {
                index = find(chars, index + 4, "-->").map { $0 + 3 } ?? chars.count
                continue
            }
            guard let close = tagEnd(chars, index) else { break }
            let tag = String(chars[(index + 1)..<close])
            index = close + 1
            let closing = tag.hasPrefix("/")
            let name = String(tag.dropFirst(closing ? 1 : 0).prefix { $0.isLetter || $0.isNumber }).lowercased()
            guard !name.isEmpty else { continue }
            if name == "title" { inTitle = !closing && page.title.isEmpty }
            if name == "meta", page.date == nil { page.date = published(tag) }
            // Содержимое скриптов и стилей — не разметка: сразу к закрывающему тегу.
            if !closing, name == "script" || name == "style" {
                index = find(chars, index, "</\(name)").flatMap { tagEnd(chars, $0) }.map { $0 + 1 } ?? chars.count
                continue
            }
            if skipped.contains(name), !tag.hasSuffix("/") {
                if closing {
                    if let last = skip.lastIndex(of: name) { skip.removeSubrange(last...) }
                } else {
                    skip.append(name)
                }
            }
            if name == "article" || name == "main" { inArticle = max(0, inArticle + (closing ? -1 : 1)) }
            if breaks.contains(name), skip.isEmpty {
                let heading = !closing && name.count == 2 && name.first == "h" && name.last?.isNumber == true
                let mark = heading ? "# " : (!closing && name == "li" ? "- " : "")
                whole.newline(double: !inline.contains(name), mark: mark)
                if inArticle > 0 { article.newline(double: !inline.contains(name), mark: mark) }
            }
            if name == "td" || name == "th", closing, skip.isEmpty {
                whole.add(" | ")
                if inArticle > 0 { article.add(" | ") }
            }
        }
        page.title = page.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let main = article.text
        // Статья на странице есть и не пустая — остальное меню и ссылки.
        page.text = main.count >= 400 ? main : whole.text
        return page
    }

    /// Собирает текст: пробелы внутри строки схлопываются, пустых строк подряд не больше одной.
    private struct Collector {
        private var lines: [String] = []
        private var line = ""
        private var mark = ""

        mutating func add(_ piece: String) {
            line += piece
        }

        mutating func newline(double: Bool, mark next: String) {
            close()
            if double, let last = lines.last, !last.isEmpty { lines.append("") }
            if !next.isEmpty { mark = next }
        }

        private mutating func close() {
            let clean = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            line = ""
            guard !clean.isEmpty, clean.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            lines.append(mark + clean)
            mark = ""
        }

        var text: String {
            var copy = self
            copy.close()
            return copy.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func matches(_ chars: [Character], _ index: Int, _ text: String) -> Bool {
        let wanted = Array(text)
        guard index + wanted.count <= chars.count else { return false }
        for (offset, char) in wanted.enumerated() where chars[index + offset] != char { return false }
        return true
    }

    private static func find(_ chars: [Character], _ from: Int, _ text: String) -> Int? {
        let wanted = Array(text.lowercased())
        guard let first = wanted.first, from < chars.count else { return nil }
        var index = from
        while index + wanted.count <= chars.count {
            if chars[index] == first {
                var same = true
                for (offset, char) in wanted.enumerated() where chars[index + offset].lowercased() != String(char) {
                    same = false
                    break
                }
                if same { return index }
            }
            index += 1
        }
        return nil
    }

    /// Где кончается тег: «>» внутри кавычек — не конец.
    private static func tagEnd(_ chars: [Character], _ from: Int) -> Int? {
        var quote: Character?
        var index = from + 1
        while index < chars.count {
            let char = chars[index]
            if let open = quote {
                if char == open { quote = nil }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == ">" {
                return index
            }
            index += 1
        }
        return nil
    }

    private static let dateNames = ["article:published_time", "datepublished", "dc.date.issued", "pubdate"]

    /// Дата публикации из `<meta>`: «2026-12-03».
    private static func published(_ tag: String) -> String? {
        let lower = tag.lowercased()
        guard dateNames.contains(where: { lower.contains("\"\($0)\"") || lower.contains("'\($0)'") }),
              let range = lower.range(of: #"content\s*=\s*["'](\d{4}-\d{2}-\d{2})"#, options: .regularExpression) else { return nil }
        return String(lower[range].suffix(10))
    }

    private static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—",
                                                  "ndash": "–", "laquo": "«", "raquo": "»", "hellip": "…", "copy": "©", "reg": "®",
                                                  "euro": "€", "deg": "°", "times": "×", "middot": "·", "bull": "•", "rsquo": "’",
                                                  "lsquo": "‘", "ldquo": "“", "rdquo": "”", "bdquo": "„", "thinsp": " ", "shy": ""]

    /// Заменяет `&amp;`, `&#1076;` и подобное буквами.
    static func entities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            out += rest[..<start]
            let tail = rest[rest.index(after: start)...]
            guard let end = tail.prefix(12).firstIndex(of: ";"), let value = decode(String(tail[..<end])) else {
                out += "&"
                rest = tail
                continue
            }
            out += value
            rest = tail[tail.index(after: end)...]
        }
        return out + rest
    }

    private static func decode(_ name: String) -> String? {
        if let known = named[name.lowercased()] { return known }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }

    /// Текст страницы по кодировке из заголовка или из самой страницы.
    static func decode(_ data: Data, contentType: String) -> String {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        let name = charset(contentType) ?? charset(head)
        if let name, let encoding = encoding(name), let text = String(data: data, encoding: encoding) { return text }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) ?? String(decoding: data, as: UTF8.self)
    }

    private static func charset(_ text: String) -> String? {
        guard let range = text.range(of: #"charset\s*=\s*["']?[A-Za-z0-9_-]+"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[range].split(whereSeparator: { "=\"' ".contains($0) }).last.map(String.init)
    }

    private static func encoding(_ name: String) -> String.Encoding? {
        let code = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard code != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))
    }
}
