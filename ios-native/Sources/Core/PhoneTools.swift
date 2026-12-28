import Foundation

/// Инструмент модели телефона: имя, зачем он и какие у него параметры.
struct PhoneTool: Equatable {
    struct Parameter: Equatable {
        var name: String
        var about: String
        var required = true
    }

    var name: String
    var about: String
    var parameters: [Parameter]

    /// Описание в JSON — как его ждут модели ChatML (Qwen).
    var json: String {
        let fields = parameters.map { "\(Self.quote($0.name)): {\"type\": \"string\", \"description\": \(Self.quote($0.about))}" }.joined(separator: ", ")
        let needed = parameters.filter(\.required).map { Self.quote($0.name) }.joined(separator: ", ")
        return "{\"type\": \"function\", \"function\": {\"name\": \(Self.quote(name)), \"description\": \(Self.quote(about)), \"parameters\": {\"type\": \"object\", \"properties\": {\(fields)}, \"required\": [\(needed)]}}}"
    }

    /// Описание для Gemma 4 (`<|tool>declaration:…<tool|>`), параметры — по алфавиту, как в её шаблоне.
    var gemma: String {
        func text(_ value: String) -> String { "<|\"|>\(value)<|\"|>" }
        var out = "<|tool>declaration:\(name){description:\(text(about))"
        out += ",parameters:{"
        if !parameters.isEmpty {
            let fields = parameters.sorted { $0.name < $1.name }.map { "\($0.name):{description:\(text($0.about)),type:\(text("STRING"))}" }
            out += "properties:{" + fields.joined(separator: ",") + "},"
        }
        let needed = parameters.filter(\.required).map { text($0.name) }
        if !needed.isEmpty { out += "required:[" + needed.joined(separator: ",") + "]," }
        return out + "type:\(text("OBJECT"))}}<tool|>"
    }

    private static func quote(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes])) ?? Data()
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// Вызов инструмента из ответа модели.
struct PhoneToolCall: Equatable {
    var name: String
    var arguments: [String: String]
}

/// Как модель описывает и вызывает инструменты — по её шаблону чата. Незнакомый вид — без инструментов: модель, не
/// обученная им, вместо вызова пишет выдумку.
enum PhoneToolFormat: Equatable {
    /// Qwen 2.5 и 3, Hermes: `<tool_call>{"name": …, "arguments": {…}}</tool_call>`.
    case json
    /// Qwen 3.5 и Qwen Coder: `<tool_call><function=имя><parameter=ключ>значение</parameter></function></tool_call>`.
    case xml
    /// Gemma 4: `<|tool_call>call:имя{ключ:<|"|>значение<|"|>}<tool_call|>`.
    case gemma

    static func detect(_ template: String?) -> PhoneToolFormat? {
        guard let template else { return nil }
        if template.contains("<|tool_call>") { return .gemma }
        guard template.contains("<tool_call>") else { return nil }
        return template.contains("<function=") ? .xml : .json
    }

    /// Метка конца вызова: на ней движок останавливается. Служебные метки Gemma 4 движок пишет так же.
    static let open = "<tool_call>"
    static let close = "</tool_call>"

    /// Инструкция модели вместе с описанием инструментов — слово в слово как в её шаблоне.
    func instruction(_ system: String, tools: [PhoneTool]) -> String {
        guard !tools.isEmpty else { return system }
        switch self {
        case .gemma:
            return system.trimmingCharacters(in: .whitespacesAndNewlines) + tools.map(\.gemma).joined()
        case .json:
            let list = tools.map(\.json).joined(separator: "\n")
            let text = "# Tools\n\nYou may call one or more functions to assist with the user query.\n\nYou are provided with function signatures within <tools></tools> XML tags:\n<tools>\n\(list)\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>"
            return system.isEmpty ? text : system + "\n\n" + text
        case .xml:
            let list = tools.map(\.json).joined(separator: "\n")
            let text = "# Tools\n\nYou have access to the following functions:\n\n<tools>\n\(list)\n</tools>\n\nIf you choose to call a function ONLY reply in the following format with NO suffix:\n\n<tool_call>\n<function=example_function_name>\n<parameter=example_parameter_1>\nvalue_1\n</parameter>\n<parameter=example_parameter_2>\nThis is the value for the second parameter\nthat can span\nmultiple lines\n</parameter>\n</function>\n</tool_call>\n\n<IMPORTANT>\nReminder:\n- Function calls MUST follow the specified format: an inner <function=...></function> block must be nested within <tool_call></tool_call> XML tags\n- Required parameters MUST be specified\n- You may provide optional reasoning for your function call in natural language BEFORE the function call, but NOT after\n- If there is no function call available, answer the question like normal with your current knowledge and do not tell the user about function calls\n</IMPORTANT>"
            return system.isEmpty ? text : text + "\n\n" + system
        }
    }

    // MARK: - Вызов

    /// Что модель написала до вызова и сам вызов без меток; `nil` — вызова нет.
    static func split(_ output: String) -> (before: String, inner: String)? {
        guard let start = output.range(of: open) else { return nil }
        var inner = String(output[start.upperBound...])
        if let end = inner.range(of: close) { inner = String(inner[..<end.lowerBound]) }
        return (String(output[..<start.lowerBound]), inner)
    }

    private static let opening = Needle(open)

    /// То, что можно показать: незаконченная метка вызова — нет. Идёт по всему ответу ~30 раз в секунду, поэтому по байтам.
    static func visible(_ output: String) -> String {
        if let start = output.place(of: opening) { return String(output[..<start]) }
        // Метка могла прийти не целиком.
        let tail = Array(output.utf8.suffix(opening.bytes.count - 1))
        for length in stride(from: tail.count, to: 0, by: -1) where tail.suffix(length).elementsEqual(opening.bytes.prefix(length)) {
            return String(output[..<output.utf8.index(output.endIndex, offsetBy: -length)])
        }
        return output
    }

    /// Разбирает вызов в любом из трёх видов: модели иногда путают свой с чужим.
    static func parse(_ raw: String) -> PhoneToolCall? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return parseJSON(text) ?? parseXML(text) ?? parseGemma(text)
    }

    private static func plain(_ value: Any) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        case is NSNull: return nil
        default:
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    private static func parseJSON(_ text: String) -> PhoneToolCall? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let name = json["name"] as? String, !name.isEmpty else { return nil }
        var fields = (json["arguments"] ?? json["parameters"]) as? [String: Any]
        // Аргументы бывают строкой с JSON внутри.
        if fields == nil, let packed = (json["arguments"] ?? json["parameters"]) as? String {
            fields = (try? JSONSerialization.jsonObject(with: Data(packed.utf8))) as? [String: Any]
        }
        return PhoneToolCall(name: name, arguments: (fields ?? [:]).compactMapValues(plain))
    }

    private static func parseXML(_ text: String) -> PhoneToolCall? {
        guard let open = text.range(of: "<function="), let close = text[open.upperBound...].firstIndex(of: ">") else { return nil }
        let name = text[open.upperBound..<close].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var arguments: [String: String] = [:]
        var rest = text[text.index(after: close)...]
        while let start = rest.range(of: "<parameter="), let end = rest[start.upperBound...].firstIndex(of: ">") {
            let key = rest[start.upperBound..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = rest[rest.index(after: end)...]
            let stop = body.range(of: "</parameter>") ?? body.range(of: "</function>") ?? body.endIndex..<body.endIndex
            arguments[key] = body[..<stop.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            rest = body[stop.upperBound...]
        }
        return PhoneToolCall(name: name, arguments: arguments)
    }

    private static let mark = "<|\"|>"

    private static func parseGemma(_ text: String) -> PhoneToolCall? {
        guard let start = text.range(of: "call:"), let brace = text[start.upperBound...].firstIndex(of: "{") else { return nil }
        let name = text[start.upperBound..<brace].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var arguments: [String: String] = [:]
        var rest = text[text.index(after: brace)...]
        while let colon = rest.firstIndex(of: ":") {
            let key = rest[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: " \n\t,\"")).replacingOccurrences(of: mark, with: "")
            guard !key.isEmpty, !key.contains("}") else { break }
            let body = rest[rest.index(after: colon)...]
            if body.hasPrefix(mark) {
                let inner = body.dropFirst(mark.count)
                let end = inner.range(of: mark) ?? inner.endIndex..<inner.endIndex
                arguments[key] = String(inner[..<end.lowerBound])
                rest = inner[end.upperBound...]
            } else {
                let end = body.firstIndex { $0 == "," || $0 == "}" } ?? body.endIndex
                arguments[key] = body[..<end].trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\""))
                rest = body[end...]
            }
            guard let next = rest.firstIndex(where: { $0 != " " && $0 != "\n" }), rest[next] == "," else { break }
            rest = rest[rest.index(after: next)...]
        }
        return PhoneToolCall(name: name, arguments: arguments)
    }

    // MARK: - Ответ инструмента

    /// Продолжение хода модели с ответом инструмента: у Gemma 4 — в той же реплике (`prefix`), у остальных — следующими
    /// сообщениями.
    func follow(output: String, inner: String, call: PhoneToolCall, result: String, direct: Bool)
        -> (messages: [(role: String, content: String)], prefix: String) {
        // Ответ инструмента — чужой текст (страница, документ): своих меток в нём быть не должно.
        let result = PhoneMarkup.plain(self == .gemma ? result.replacingOccurrences(of: Self.mark, with: "\"") : result)
        switch self {
        case .gemma:
            let before = output.replacingOccurrences(of: "<think>", with: "<|channel>").replacingOccurrences(of: "</think>", with: "<channel|>")
            return ([], before + "<|tool_call>" + inner + "<tool_call|><|tool_response>response:\(call.name){value:\(Self.mark)\(result)\(Self.mark)}<tool_response|>")
        case .json, .xml:
            let head = direct ? PhoneChatFormat.thinkingOff : ""
            return ([("assistant", head + output + Self.open + inner + Self.close), ("user", "<tool_response>\n\(result)\n</tool_response>")], "")
        }
    }
}

/// Калькулятор для модели телефона: обычные выражения без выполнения кода.
enum PhoneCalculator {
    /// Итог или `nil`, если выражение не разобрать.
    static func evaluate(_ raw: String) -> Double? {
        var parser = Parser(raw)
        guard let value = parser.expression(), parser.atEnd, value.isFinite else { return nil }
        return value
    }

    /// Число без лишних нулей: «12000.5», «0.3333333333».
    static func text(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.10g", value)
    }

    private struct Parser {
        private let chars: [Character]
        private var place = 0
        private var depth = 0
        /// Запятая делит числа функции — «round(10/3, 2)»; в остальных местах она отделяет дробь — «12,5».
        private var commaSplits = false

        init(_ raw: String) {
            let text = raw.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "**", with: "^").lowercased()
                // Запятая с пробелом после неё дробь не отделяет: «max(1,5, 2)».
                .replacingOccurrences(of: ",\\s+", with: ";", options: .regularExpression)
            chars = text.filter { !$0.isWhitespace && $0 != "_" }.map { $0 }
        }

        var atEnd: Bool { place == chars.count }

        private func char(_ index: Int) -> Character? { index < chars.count ? chars[index] : nil }

        private func peek() -> Character? { char(place) }

        private mutating func take(_ wanted: Character) -> Bool {
            guard peek() == wanted else { return false }
            place += 1
            return true
        }

        mutating func expression() -> Double? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 128, var left = term() else { return nil }
            while true {
                if take("+") {
                    guard let right = term() else { return nil }
                    left += right
                } else if take("-") {
                    guard let right = term() else { return nil }
                    left -= right
                } else {
                    return left
                }
            }
        }

        private mutating func term() -> Double? {
            guard var left = unary() else { return nil }
            while true {
                if take("*") {
                    guard let right = unary() else { return nil }
                    left *= right
                } else if take("/") {
                    guard let right = unary(), right != 0 else { return nil }
                    left /= right
                } else if peek() == "(" || peek()?.isLetter == true {
                    // «2(3+1)» и «2pi».
                    guard let right = unary() else { return nil }
                    left *= right
                } else {
                    return left
                }
            }
        }

        private mutating func unary() -> Double? {
            depth += 1
            defer { depth -= 1 }
            // «-----5» и «2^2^2…» углубляются здесь, мимо скобок.
            guard depth < 128 else { return nil }
            if take("-") { return unary().map { -$0 } }
            if take("+") { return unary() }
            return power()
        }

        private mutating func power() -> Double? {
            guard var base = value() else { return nil }
            while take("!") {
                guard base >= 0, base == base.rounded(), base <= 170 else { return nil }
                base = base < 2 ? 1 : (2...Int(base)).reduce(1.0) { $0 * Double($1) }
            }
            while take("%") { base /= 100 }
            guard take("^") else { return base }
            guard let exponent = unary() else { return nil }
            return pow(base, exponent)
        }

        private mutating func value() -> Double? {
            if take("(") {
                let outer = commaSplits
                commaSplits = false
                defer { commaSplits = outer }
                guard let inner = expression(), take(")") else { return nil }
                return inner
            }
            var text = ""
            while let digit = peek(), digit.isNumber || digit == "." || (digit == "," && !commaSplits) {
                text.append(digit)
                place += 1
                // 1e6 и 2.5e-3.
                if peek() == "e", let next = char(place + 1) {
                    let sign = next == "-" || next == "+"
                    if next.isNumber || (sign && char(place + 2)?.isNumber == true) {
                        text += "e" + String(next)
                        place += 2
                    }
                }
            }
            if !text.isEmpty { return Self.number(text) }
            while let letter = peek(), letter.isLetter || (!text.isEmpty && letter.isNumber) {
                text.append(letter)
                place += 1
            }
            switch text {
            case "pi", "π": return .pi
            case "e": return M_E
            case "": return nil
            default: return function(text)
            }
        }

        /// Число с запятыми: «12,5», «1,234,567», «1,234.5», «1.234,5». «12,500» — и двенадцать с половиной, и двенадцать тысяч:
        /// такое не считается, модель запишет иначе.
        private static func number(_ text: String) -> Double? {
            guard text.contains(",") else { return Double(text) }
            let parts = text.components(separatedBy: "e")
            let body = parts[0], power = parts.count > 1 ? "e" + parts[1] : ""
            let mixed = body.contains(".")
            var whole = body, fraction = ""
            if mixed || body.filter({ $0 == "," }).count == 1 {
                guard let point = body.last(where: { $0 == "," || $0 == "." }) else { return nil }
                let halves = body.split(separator: point, omittingEmptySubsequences: false).map(String.init)
                guard halves.count == 2, !halves[1].isEmpty else { return nil }
                (whole, fraction) = (halves[0], "." + halves[1])
                if !mixed, halves[1].count == 3, (1...3).contains(whole.count), whole.first != "0" { return nil }
            }
            let groups = whole.split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
            guard groups.count == 1 || ((1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }) else { return nil }
            return Double(groups.joined() + fraction + power)
        }

        /// Делят ли числа этой функции точкой с запятой: тогда запятые в них — дробные, «max(1,5; 2)».
        private func splitsBySemicolon() -> Bool {
            var level = 0
            for char in chars[place...] {
                if char == "(" { level += 1 }
                if char == ")" { level -= 1 }
                if level < 0 { return false }
                if char == ";", level == 0 { return true }
            }
            return false
        }

        private mutating func function(_ name: String) -> Double? {
            guard take("(") else { return nil }
            let outer = commaSplits
            commaSplits = ["min", "max", "round", "log"].contains(name) && !splitsBySemicolon()
            defer { commaSplits = outer }
            var list: [Double] = []
            repeat {
                guard let item = expression() else { return nil }
                list.append(item)
            } while take(";") || (commaSplits && take(","))
            guard take(")"), let x = list.first else { return nil }
            switch name {
            case "min": return list.min()
            case "max": return list.max()
            case "round" where list.count == 2:
                guard abs(list[1]) <= 15, list[1] == list[1].rounded() else { return nil }
                let scale = pow(10, list[1])
                return (x * scale).rounded() / scale
            case "log" where list.count == 2:
                return x > 0 && list[1] > 0 && list[1] != 1 ? log(x) / log(list[1]) : nil
            case _ where list.count > 1: return nil
            case "sqrt": return x >= 0 ? x.squareRoot() : nil
            case "abs": return abs(x)
            case "round": return x.rounded()
            case "floor": return x.rounded(.down)
            case "ceil": return x.rounded(.up)
            case "ln": return x > 0 ? log(x) : nil
            case "log", "lg", "log10": return x > 0 ? log10(x) : nil
            case "log2": return x > 0 ? log2(x) : nil
            case "exp": return exp(x)
            case "sin": return sin(x)
            case "cos": return cos(x)
            case "tan", "tg": return tan(x)
            default: return nil
            }
        }
    }
}
