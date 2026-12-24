import Foundation

/// Настройки с сайта (`modelPickerPreferences.ts`). Телефонные модели не зависят от видимости ПК.
struct ModelPickerPreferences {
    private let raw: [String: Any]
    private let favorites: [String: Int]
    private let order: [String: Int]
    private let hidden: Set<String>
    private let hiddenSources: Set<String>
    let unified: Bool

    init(_ value: Any?) {
        let config = ChatConfig.dict(value)
        func keys(_ field: String) -> [String] {
            (config[field] as? [Any] ?? []).compactMap { ChatConfig.text($0) }
        }
        func positions(_ field: String) -> [String: Int] {
            Dictionary(keys(field).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        }
        raw = config
        favorites = positions("favorites")
        order = positions("order")
        hidden = Set(keys("hidden"))
        hiddenSources = Set(keys("hiddenSources"))
        unified = config["mode"] as? String == "unified"
    }

    func favorite(_ id: String) -> Bool { favorites[id] != nil }

    /// При изменении избранного сохраняем и неизвестные приложению поля, и порядок моделей сайта.
    func togglingFavorite(_ id: String) -> [String: Any] {
        var result = raw
        var ids = favorites.keys.sorted { (favorites[$0] ?? 0) < (favorites[$1] ?? 0) }
        if favorite(id) { ids.removeAll { $0 == id } } else { ids.append(id) }
        result["favorites"] = ids
        return result
    }

    /// Источник модели, как `modelSource` сайта.
    private static func source(_ item: ModelOption) -> String {
        HostedService.of(item.id)?.rawValue ?? (item.group == .studio ? "studio" : "local")
    }

    func shown(_ item: ModelOption) -> Bool {
        item.group == .phone || !(hidden.contains(item.id) || hiddenSources.contains(Self.source(item)))
    }

    /// Модели Claude Code у «Агента»: без скрытых и в порядке меню.
    func agentModels(_ ids: [String]) -> [String] {
        ids.enumerated().filter { !hidden.contains($0.element) && !hiddenSources.contains("claude_code") }
            .sorted { (order[$0.element] ?? Int.max, $0.offset) < (order[$1.element] ?? Int.max, $1.offset) }.map(\.element)
    }

    /// Показать или скрыть модель (`showModel`). Источник, скрытый целиком, открывается ради одной модели.
    func showing(_ id: String, _ shown: Bool, among options: [ModelOption]) -> [String: Any] {
        var result = raw
        var names = hidden, sources = hiddenSources
        if shown { names.remove(id) } else { names.insert(id) }
        if shown, let item = options.first(where: { $0.id == id }), sources.remove(Self.source(item)) != nil {
            names.formUnion(options.filter { $0.id != id && Self.source($0) == Self.source(item) }.map(\.id))
        }
        result["hidden"] = names.sorted()
        result["hiddenSources"] = sources.sorted()
        return result
    }

    /// Новый порядок. Модели, которых сейчас нет, свои места сохраняют впереди, как на сайте (`moveModel`).
    func ordering(_ ids: [String]) -> [String: Any] {
        var result = raw
        let moved = Set(ids)
        result["order"] = order.keys.filter { !moved.contains($0) }.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) } + ids
        return result
    }

    /// Все модели аккаунта в порядке меню, но без избранного впереди: оно стоит первым само.
    func arranged(_ options: [ModelOption]) -> [ModelOption] {
        options.filter { $0.group != .phone }.sorted { a, b in
            let x = order[a.id] ?? Int.max, y = order[b.id] ?? Int.max
            return x != y ? x < y : Self.rank(a.group) < Self.rank(b.group)
        }
    }

    func visible(_ options: [ModelOption], query: String) -> [ModelOption] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = options.filter { item in
            guard shown(item) else { return false }
            let service = HostedService.of(item.id)
            let label = service?.title ?? item.group.title
            return search.isEmpty || "\(item.id) \(item.name) \(label)".localizedCaseInsensitiveContains(search)
        }
        // Стабильная сортировка: за избранным и заданным порядком сохраняем группы и порядок каталога.
        return filtered.sorted { a, b in
            let fa = favorites[a.id] ?? Int.max, fb = favorites[b.id] ?? Int.max
            if fa != fb { return fa < fb }
            let x = order[a.id] ?? Int.max, y = order[b.id] ?? Int.max
            if x != y { return x < y }
            if a.group != b.group { return Self.rank(a.group) < Self.rank(b.group) }
            guard a.group == .claude else { return false }
            let left = HostedService.claudeOrder(a.id), right = HostedService.claudeOrder(b.id)
            if left.family != right.family { return left.family < right.family }
            return right.version.lexicographicallyPrecedes(left.version)
        }
    }

    private static func rank(_ group: ModelOption.Group) -> Int {
        switch group {
        case .claude: return 0
        case .studio: return 1
        case .local: return 2
        case .hosted: return 3
        case .phone: return 4
        }
    }
}
