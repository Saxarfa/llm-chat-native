import Foundation

/// Страница браузера «Агента», как её отдаёт `/api/agent/browser` (`AgentBrowserView` в `agentStream.ts`).
struct AgentBrowserPage: Equatable {
    struct Tab: Equatable, Identifiable {
        let id: String
        let title: String
        let shown: String
        let active: Bool

        /// Название вкладки, а без него — адрес (`browserTabLabel`).
        var label: String {
            let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return !words.isEmpty ? words : shown.isEmpty ? "Новая вкладка" : shown
        }
    }

    /// Последний щелчок модели: `number` растёт с каждым.
    struct Pointer: Equatable {
        let x: Double, y: Double
        let number: Int
    }

    var running = false
    var number = 0
    var url = ""
    var shown = ""
    var loading = false
    var back = false
    var forward = false
    var phone = false
    var width = 0.0
    var height = 0.0
    var tabs: [Tab] = []
    var pointer: Pointer?

    init(json: [String: Any]) {
        running = json["running"] as? Bool ?? false
        number = AgentText.int(json["seq"]) ?? 0
        url = json["url"] as? String ?? ""
        shown = json["shown"] as? String ?? ""
        loading = json["loading"] as? Bool ?? false
        back = json["back"] as? Bool ?? false
        forward = json["forward"] as? Bool ?? false
        phone = json["device"] as? String == "phone"
        width = Self.number(json["width"])
        height = Self.number(json["height"])
        tabs = ((json["tabs"] as? [[String: Any]]) ?? []).compactMap { tab in
            guard let id = tab["id"] as? String else { return nil }
            return Tab(id: id, title: tab["title"] as? String ?? "", shown: tab["shown"] as? String ?? "", active: tab["active"] as? Bool ?? false)
        }
        if let point = json["pointer"] as? [String: Any], let n = AgentText.int(point["n"]) {
            pointer = Pointer(x: Self.number(point["x"]), y: Self.number(point["y"]), number: n)
        }
    }

    private static func number(_ raw: Any?) -> Double { (raw as? NSNumber)?.doubleValue ?? 0 }

    /// Пустая вкладка: вместо картинки — страницы проекта.
    var blank: Bool { !running || url.isEmpty || url == "about:blank" }
}

/// Элемент страницы под пальцем.
struct AgentBrowserElement: Equatable {
    let selector: String
    let text: String
    let html: String

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let selector = json["selector"] as? String else { return nil }
        self.selector = selector
        text = json["text"] as? String ?? ""
        html = json["html"] as? String ?? ""
    }

    /// Слова для поля ввода (`elementWords`).
    func words(page: String) -> String {
        ["Элемент страницы\(page.isEmpty ? "" : " " + page): `\(selector)`", text.isEmpty ? "" : "«\(text)»",
         html.isEmpty ? "" : "`" + html.replacingOccurrences(of: "`", with: "'") + "`"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Щелчки, прокрутка и набор для страницы, в порядке, в котором их сделали.
enum AgentBrowserInput: Equatable {
    case click(x: Double, y: Double, count: Int)
    case wheel(x: Double, y: Double, dx: Double, dy: Double)
    case text(String)
    case enter, erase

    /// Ждущие вместе повороты колеса и буквы складываются в одно событие.
    static func add(_ next: AgentBrowserInput, to queue: inout [AgentBrowserInput]) {
        switch (queue.last, next) {
        case let (.wheel(_, _, dx, dy)?, .wheel(x, y, moreX, moreY)):
            queue[queue.count - 1] = .wheel(x: x, y: y, dx: dx + moreX, dy: dy + moreY)
        case let (.text(words)?, .text(more)):
            queue[queue.count - 1] = .text(words + more)
        default:
            queue.append(next)
        }
    }

    /// События сервера: у щелчка — подвод, нажатие и отпускание.
    var events: [[String: Any]] {
        switch self {
        case let .click(x, y, count):
            return [Self.mouse("move", x, y, "none", 0), Self.mouse("down", x, y, "left", count), Self.mouse("up", x, y, "left", count)]
        case let .wheel(x, y, dx, dy):
            return [Self.mouse("wheel", x, y, "none", 0, dx, dy)]
        case .text(let words):
            return [["type": "text", "text": words]]
        case .enter:
            return Self.key("Enter", 13, "\r")
        case .erase:
            return Self.key("Backspace", 8, "")
        }
    }

    private static func mouse(_ kind: String, _ x: Double, _ y: Double, _ button: String, _ clicks: Int, _ dx: Double = 0, _ dy: Double = 0) -> [String: Any] {
        ["type": "mouse", "kind": kind, "x": x, "y": y, "button": button, "clicks": clicks, "dx": dx, "dy": dy, "modifiers": 0]
    }

    private static func key(_ name: String, _ code: Int, _ text: String) -> [[String: Any]] {
        [true, false].map { down in
            ["type": "key", "down": down, "key": name, "code": name, "vk": code, "text": down ? text : "", "modifiers": 0] as [String: Any]
        }
    }
}
