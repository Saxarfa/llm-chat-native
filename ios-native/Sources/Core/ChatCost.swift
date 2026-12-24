import Foundation

/// Цены скрыты по желанию пользователя, как на сайте (`showPrices.ts`); журнал и периоды на сервере работают.
enum Prices {
    static var shown: Bool { false }
}

/// Стоимость сессии (`GET /api/chats/{id}/cost`, `server-rs/src/billing.rs`, с 22.11.2026): журнал токенов облачных
/// моделей и цены по периодам, которые пользователь задаёт на сайте («Подключение → Цены моделей»; в коде цен нет,
/// без периода запрос стоит $0). Перенос `modelPrices.ts` сайта: деньги (`money`), токены коротко (`compactTokens`),
/// части цены (`chatParts`). Менять вместе с сайтом.
struct ChatCost: Equatable {
    /// Части цены, как `priceFields`/`partNames` сайта.
    enum Part: String, CaseIterable {
        case input, output, cacheRead, cacheWrite5m, cacheWrite1h, webSearch

        var title: String {
            switch self {
            case .input: return "Вход"
            case .output: return "Выход"
            case .cacheRead: return "Чтение из кеша"
            case .cacheWrite5m: return "Запись в кеш"
            case .cacheWrite1h: return "Запись в кеш, 1 ч"
            case .webSearch: return "Веб-поиск"
            }
        }
    }

    /// Часть цены за всю сессию: токены (у веб-поиска — запросы) и деньги.
    struct Line: Equatable, Identifiable {
        let part: Part
        let amount: Double
        let cost: Double
        var id: String { part.rawValue }
    }

    struct ModelCost: Equatable, Identifiable {
        let model: String
        let total: Double
        /// Запросов к модели в журнале (ответы, подсказки, сжатие контекста, поисковые запросы).
        let requests: Int
        /// Сколько из них без цены (для модели нет периода цены на их момент).
        let unpriced: Int
        let tokens: [Part: Double]
        var id: String { model }
    }

    /// Одна запись журнала или группа в локальном времени. Стоимость уже рассчитана сервером
    /// с учётом действовавшего на тот момент периода; по текущей цене её не пересчитываем.
    struct Point: Equatable {
        let start: Date
        var requests = 0
        var answers = 0
        var tokens: [Part: Double] = [:]
        var costs: [Part: Double] = [:]
        var total: Double { costs.values.reduce(0, +) }
        var lines: [Line] { ChatCost.lines(tokens, costs) }
    }

    private let requests: [Point]
    var answers: Int { requests.reduce(0) { $0 + $1.answers } }

    func buckets(minutes: Int, calendar: Calendar = .current) -> [Point] {
        guard minutes > 0 else { return requests }
        let span = Double(minutes) * 60
        var points: [Point] = []
        for entry in requests {
            let shift = Double(calendar.timeZone.secondsFromGMT(for: entry.start))
            let local = entry.start.timeIntervalSince1970 + shift
            let start = Date(timeIntervalSince1970: floor(local / span) * span - shift)
            if points.last?.start != start { points.append(Point(start: start)) }
            let i = points.count - 1
            points[i].requests += 1
            points[i].answers += entry.answers
            for part in Part.allCases {
                points[i].tokens[part, default: 0] += entry.tokens[part] ?? 0
                points[i].costs[part, default: 0] += entry.costs[part] ?? 0
            }
        }
        return points
    }

    let total: Double
    let tokens: [Part: Double]
    /// По убыванию суммы, как отдаёт сервер.
    let models: [ModelCost]
    /// Части, где что-то потрачено, — дорогие выше.
    let lines: [Line]

    init(json: [String: Any]) {
        total = ChatParameters.number(json["total"]) ?? 0
        tokens = Self.parts(json["tokens"])
        var sums: [Part: Double] = [:]
        var list: [ModelCost] = []
        var points: [Point] = []
        for item in (json["models"] as? [[String: Any]]) ?? [] {
            let entries = (item["entries"] as? [[String: Any]]) ?? []
            for entry in entries {
                let costs = Self.parts(entry["cost"])
                let ms = ChatParameters.number(entry["createdAt"]) ?? 0
                points.append(Point(start: Date(timeIntervalSince1970: ms / 1000), requests: 1,
                                    answers: entry["kind"] as? String == "answer" ? 1 : 0,
                                    tokens: Self.parts(entry["tokens"]), costs: costs))
                for (part, amount) in costs { sums[part, default: 0] += amount }
            }
            list.append(ModelCost(model: (item["model"] as? String) ?? "",
                                  total: ChatParameters.number(item["total"]) ?? 0,
                                  requests: entries.count,
                                  unpriced: Int(ChatParameters.number(item["unpriced"]) ?? 0),
                                  tokens: Self.parts(item["tokens"])))
        }
        models = list
        requests = points.sorted { $0.start < $1.start }
        lines = Self.lines(tokens, sums)
    }

    private static func lines(_ spent: [Part: Double], _ sums: [Part: Double]) -> [Line] {
        Part.allCases
            .map { Line(part: $0, amount: spent[$0] ?? 0, cost: sums[$0] ?? 0) }
            .filter { $0.amount > 0 || $0.cost > 0 }
            .sorted { $0.cost > $1.cost }
    }

    private static func parts(_ value: Any?) -> [Part: Double] {
        let raw = ChatConfig.dict(value)
        var result: [Part: Double] = [:]
        for part in Part.allCases { result[part] = ChatParameters.number(raw[part.rawValue]) ?? 0 }
        return result
    }

    /// Токены вместе — вход, выход и кеш (`tokenTotal` сайта); веб-поиск — запросы, а не токены.
    static func tokenTotal(_ tokens: [Part: Double]) -> Double {
        [Part.input, .output, .cacheRead, .cacheWrite5m, .cacheWrite1h].reduce(0) { $0 + (tokens[$1] ?? 0) }
    }

    // MARK: - Формат (как `modelPrices.ts`)

    private static func formatter(minimum: Int, maximum: Int) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        formatter.roundingMode = .halfUp
        formatter.minimumFractionDigits = minimum
        formatter.maximumFractionDigits = maximum
        return formatter
    }

    /// Приблизительный итог у поля ввода — единственное место с округлением до цента.
    static func cents(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return "$" + (formatter(minimum: 2, maximum: 2).string(from: NSNumber(value: rounded)) ?? String(rounded))
    }

    /// Деньги без округления до цента: от доллара — два знака, меньше — три значащие цифры ($0,000607).
    static func money(_ value: Double) -> String {
        guard value > 0 else { return "$0" }
        let digits = value >= 1 ? 2 : min(9, max(2, 2 - Int(floor(log10(value)))))
        let text = formatter(minimum: value >= 1 ? 2 : 0, maximum: digits).string(from: NSNumber(value: value))
        return "$" + (text ?? String(value))
    }

    /// Токены коротко: до 10 000 целиком, дальше «тыс.», «млн», «млрд» с одним знаком (125,5 тыс.; 999 950 → 1 млн).
    static func compact(_ count: Double) -> String {
        let number = max(0, count.rounded())
        let format = formatter(minimum: 0, maximum: 1)
        if number < 10_000 { return format.string(from: NSNumber(value: number)) ?? String(Int(number)) }
        let units: [(size: Double, name: String)] = [(1e3, "тыс."), (1e6, "млн"), (1e9, "млрд")]
        for (index, unit) in units.enumerated() {
            let value = (number / unit.size * 10).rounded() / 10
            if value < 1000 || index == units.count - 1 {
                return (format.string(from: NSNumber(value: value)) ?? String(value)) + " " + unit.name
            }
        }
        return format.string(from: NSNumber(value: number)) ?? String(Int(number))
    }

    /// «1 234 токена», «125,5 тыс. токенов».
    static func tokensWord(_ count: Double) -> String {
        let word = count >= 10_000 ? "токенов" : plural(Int(count.rounded()), one: "токен", few: "токена", many: "токенов")
        return compact(count) + " " + word
    }

    static func plural(_ number: Int, one: String, few: String, many: String) -> String {
        let tens = number % 100, ones = number % 10
        if ones == 1 && tens != 11 { return one }
        if (2...4).contains(ones) && !(12...14).contains(tens) { return few }
        return many
    }

    /// Имя модели в окне: облачная — с названием сервиса, Claude узнаётся по имени (`pricedModelName` сайта).
    static func modelTitle(_ id: String, profiles: [String: Any]) -> String {
        let name = ChatConfig.modelName(id, profiles: profiles)
        guard let service = HostedService.of(id), service != .claude, !name.hasPrefix(service.title) else { return name }
        return "\(name) · \(service.title)"
    }
}
