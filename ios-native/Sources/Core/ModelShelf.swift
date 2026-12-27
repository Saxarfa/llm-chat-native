import Foundation

/// «Мои модели»: короткий список в окне выбора, который человек собирает сам. Хранится на телефоне по аккаунту,
/// отдельно у чата и у «Агента». Остальные модели — за строкой «Все модели».
struct ModelShelf: Equatable {
    /// Сколько моделей показать, пока список не собрали.
    static let suggested = 6

    /// Выбранное по порядку; `nil` — список не трогали.
    var picked: [String]?

    /// Что показать сейчас. `available` — доступные модели в порядке каталога. Недоступная выбранная из списка не
    /// удаляется, а ждёт; открытая модель видна всегда.
    func list(available: [String], favorites: [String] = [], recent: [String] = [], current: String = "") -> [String] {
        let known = Set(available)
        if let picked {
            let shown = picked.filter(known.contains)
            if !shown.isEmpty { return shown.contains(current) || !known.contains(current) ? shown : [current] + shown }
        }
        guard available.count > Self.suggested else { return available }
        var chosen: [String] = []
        for id in [current] + favorites + recent + available where known.contains(id) && !chosen.contains(id) {
            chosen.append(id)
            if chosen.count == Self.suggested { break }
        }
        return available.filter(chosen.contains)
    }
}

/// Модели одного источника: раздел каталога и редактора.
struct ModelGroup: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
    }

    let title: String
    let items: [Item]
    var id: String { title }

    /// Модели чата по источникам: телефон, ПК, затем облачные сервисы.
    static func chat(_ options: [ModelOption]) -> [ModelGroup] {
        var order: [String] = [], groups: [String: [Item]] = [:]
        let ranks: [ModelOption.Group: Int] = [.phone: 0, .local: 1, .claude: 2, .hosted: 2]
        let services = HostedService.allCases
        func rank(_ item: ModelOption) -> Int {
            (ranks[item.group] ?? 0) * 100 + (HostedService.of(item.id).flatMap(services.firstIndex) ?? 0)
        }
        let sorted = options.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        for item in sorted {
            let title = item.group == .local ? "На компьютере" : HostedService.of(item.id)?.heading ?? item.group.title
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(Item(id: item.id, name: item.name))
        }
        return order.map { ModelGroup(title: $0, items: groups[$0] ?? []) }
    }

    func matching(_ query: String) -> ModelGroup? {
        let word = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !title.localizedCaseInsensitiveContains(word) else { return self }
        let found = items.filter { ($0.name + " " + $0.id).localizedCaseInsensitiveContains(word) }
        return found.isEmpty ? nil : ModelGroup(title: title, items: found)
    }
}
