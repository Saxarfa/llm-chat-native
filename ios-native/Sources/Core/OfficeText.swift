import Foundation

/// Текст документов Word и Excel: заголовки, списки и таблицы — в Markdown.
enum OfficeText {
    /// Текст DOCX; `nil` — это не документ Word.
    static func docx(_ data: Data) -> String? {
        guard let zip = ZipArchive(data), let body = zip.read("word/document.xml") else { return nil }
        let reader = WordReader()
        let parser = XMLParser(data: body)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        return reader.text
    }

    /// Листы XLSX таблицами; `nil` — это не книга Excel. Строк — до `rows` на лист.
    static func xlsx(_ data: Data, rows: Int = 2000) -> String? {
        guard let zip = ZipArchive(data), let book = zip.read("xl/workbook.xml") else { return nil }
        let sheets = NodeReader.read(book, names: ["sheet"])
        let links = zip.read("xl/_rels/workbook.xml.rels").map { NodeReader.read($0, names: ["Relationship"]) } ?? []
        var targets: [String: String] = [:]
        for link in links { if let id = link["Id"], let target = link["Target"] { targets[id] = target } }
        let shared = zip.read("xl/sharedStrings.xml").map(SharedReader.read) ?? []
        var parts: [String] = []
        for (index, sheet) in sheets.enumerated() {
            var path = targets[sheet["r:id"] ?? ""] ?? "worksheets/sheet\(index + 1).xml"
            path = path.hasPrefix("/") ? String(path.dropFirst()) : "xl/" + path
            guard let body = zip.read(path) else { continue }
            let table = SheetReader.read(body, shared: shared, limit: rows)
            guard !table.isEmpty else { continue }
            let text = table.map { $0.joined(separator: " | ") }.joined(separator: "\n")
            parts.append("## \(sheet["name"] ?? "Лист \(index + 1)")\n\(text)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// Номер столбца из адреса ячейки: «AB12» → 27.
    static func column(_ address: String) -> Int? {
        var value = 0
        for scalar in address.unicodeScalars {
            guard scalar.value >= 65, scalar.value <= 90 else { break }
            value = value * 26 + Int(scalar.value) - 64
            // Столько столбцов не бывает — файл испорчен.
            if value > 100_000 { return nil }
        }
        return value > 0 ? value - 1 : nil
    }

    private final class WordReader: NSObject, XMLParserDelegate {
        private var lines: [String] = []
        private var line = ""
        private var mark = ""
        private var collecting = false
        private var cells: [String] = []
        private var depth = 0

        var text: String { lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            switch name {
            case "w:t": collecting = true
            case "w:tab": line += "\t"
            case "w:br", "w:cr": line += "\n"
            case "w:pStyle":
                let style = (attributes["w:val"] ?? "").lowercased()
                if style.hasPrefix("heading"), let level = Int(style.dropFirst("heading".count)), (1...6).contains(level) {
                    mark = String(repeating: "#", count: level) + " "
                } else if style == "title" {
                    mark = "# "
                }
            case "w:numPr": if mark.isEmpty { mark = "- " }
            case "w:tbl": depth += 1
            case "w:tr": if depth == 1 { cells = [] }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { line += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "w:t": collecting = false
            case "w:p":
                let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                line = ""
                if depth > 0 {
                    // Абзацы ячейки — одной строкой.
                    if !clean.isEmpty { cell += (cell.isEmpty ? "" : " ") + clean.replacingOccurrences(of: "\n", with: " ") }
                } else if !clean.isEmpty {
                    lines.append(mark + clean)
                    if !mark.hasPrefix("-") { lines.append("") }
                }
                mark = ""
            case "w:tc":
                if depth == 1 {
                    cells.append(cell)
                    cell = ""
                }
            case "w:tr":
                if depth == 1, cells.contains(where: { !$0.isEmpty }) { lines.append(cells.joined(separator: " | ")) }
            case "w:tbl":
                depth = max(0, depth - 1)
                if depth == 0 { lines.append("") }
            default: break
            }
        }

        private var cell = ""
    }

    /// Атрибуты всех элементов с такими именами.
    private final class NodeReader: NSObject, XMLParserDelegate {
        private let names: Set<String>
        private var found: [[String: String]] = []

        private init(names: Set<String>) { self.names = names }

        static func read(_ data: Data, names: Set<String>) -> [[String: String]] {
            let reader = NodeReader(names: names)
            let parser = XMLParser(data: data)
            parser.delegate = reader
            parser.parse()
            return reader.found
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if names.contains(name) { found.append(attributes) }
        }
    }

    /// Общие строки книги.
    private final class SharedReader: NSObject, XMLParserDelegate {
        private var strings: [String] = []
        private var current = ""
        private var collecting = false
        /// Фонетические подписи в текст не входят.
        private var phonetic = false

        static func read(_ data: Data) -> [String] {
            let reader = SharedReader()
            let parser = XMLParser(data: data)
            parser.delegate = reader
            parser.parse()
            return reader.strings
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            switch name {
            case "si": current = ""
            case "t": collecting = !phonetic
            case "rPh": phonetic = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { current += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "t": collecting = false
            case "rPh": phonetic = false
            case "si": strings.append(current)
            default: break
            }
        }
    }

    /// Ячейки листа по строкам.
    private final class SheetReader: NSObject, XMLParserDelegate {
        private let shared: [String]
        private let limit: Int
        private var rows: [[String]] = []
        private var row: [String] = []
        private var column = 0
        private var kind = ""
        private var value = ""
        private var collecting = false

        private init(shared: [String], limit: Int) {
            self.shared = shared
            self.limit = limit
        }

        static func read(_ data: Data, shared: [String], limit: Int) -> [[String]] {
            let reader = SheetReader(shared: shared, limit: limit)
            let parser = XMLParser(data: data)
            parser.delegate = reader
            parser.parse()
            return reader.rows
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            switch name {
            case "row": row = []
            case "c":
                column = attributes["r"].flatMap(OfficeText.column) ?? row.count
                kind = attributes["t"] ?? ""
                value = ""
            case "v", "t": collecting = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { value += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "v", "t": collecting = false
            case "c":
                // Пустые ячейки до этой — пустыми столбцами (но не сотнями).
                while row.count < min(column, 200) { row.append("") }
                row.append(shown)
            case "row":
                while row.last?.isEmpty == true { row.removeLast() }
                if !row.isEmpty { rows.append(row) }
                if rows.count >= limit { parser.abortParsing() }
            default: break
            }
        }

        private var shown: String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            switch kind {
            case "s": return Int(text).flatMap { shared.indices.contains($0) ? shared[$0] : nil }?.replacingOccurrences(of: "\n", with: " ") ?? ""
            case "b": return text == "1" ? "ИСТИНА" : "ЛОЖЬ"
            default: return text
            }
        }
    }
}
