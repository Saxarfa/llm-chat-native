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

    func visible(_ options: [ModelOption], query: String) -> [ModelOption] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = options.filter { item in
            let service = HostedService.of(item.id)
            let source = service?.rawValue ?? (item.group == .studio ? "studio" : "local")
            if item.group != .phone, hidden.contains(item.id) || hiddenSources.contains(source) { return false }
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
