import Foundation

/// Одна кнопка в группе. Одна и та же модель может стоять рядом с собой с другим уровнем.
struct PanelEntry: Codable, Hashable, Identifiable {
    let modelID: String
    var level: String?
    var id: Self { self }

    /// Только копия для расчёта параметров. Не меняет ни профиль, ни overrides сессии.
    func applying(to settings: ServerSettings) -> ServerSettings {
        guard let level else { return settings }
        let patch: [String: Any]
        if PhoneModelID.isPhone(modelID) {
            guard level == "on" || level == "off" else { return settings }
            patch = ["thinking": level == "on"]
        } else {
            switch settings.reasoning(modelID) {
            case .toggle:
                guard level == "on" || level == "off" else { return settings }
                patch = ["thinking": level == "on"]
            case .levels(let levels):
                guard levels.contains(where: { $0.value == level }) else { return settings }
                let config = ChatConfig.dict(settings.modelConfigs[modelID])
                patch = ChatParameters.levelPatch(modelID, value: level, config: config)
            case nil: return settings
            }
        }
        var copy = settings
        copy.modelConfigs[modelID] = ChatConfig.dict(settings.modelConfigs[modelID]).merging(patch) { _, new in new }
        copy.quickKeys = Set(patch.keys)
        return copy
    }
}

struct PanelBlock: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case search, current, favorites, recent, reasoning, main, all, local, cloud, phone, other, settings, custom

        var title: String {
            switch self {
            case .search: return "Поиск"
            case .current: return "Текущая модель"
            case .favorites: return "Избранное"
            case .recent: return "Недавние"
            case .reasoning: return "Рассуждения"
            case .main: return "Мои модели"
            case .all: return "Все модели"
            case .local: return "На компьютере"
            case .cloud: return "Облако"
            case .phone: return "На телефоне"
            case .other: return "Переход ко всем моделям"
            case .settings: return "Настройки модели"
            case .custom: return "Своя группа"
            }
        }

        // Узкая подборка имеет приоритет над общей независимо от места на экране.
        var priority: Int {
            switch self {
            case .current: return 0
            case .favorites: return 1
            case .recent: return 2
            case .main: return 4
            case .all: return 5
            default: return 3
            }
        }

        var containsModels: Bool {
            switch self {
            case .search, .reasoning, .other, .settings: return false
            default: return true
            }
        }
    }

    enum Style: String, Codable, CaseIterable {
        case list = "Список", grid = "Сетка", portraits = "Лента", chips = "Кнопки"
    }

    let id: String
    let kind: Kind
    var style: Style
    var visible = true
    var collapsed = false
    var name = ""
    var entries: [PanelEntry] = []
    var title: String { kind == .custom && !name.isEmpty ? name : kind.title }

    init(_ kind: Kind, _ style: Style = .list) {
        self.kind = kind
        self.style = style
        id = kind == .custom ? UUID().uuidString : kind.rawValue
    }
}

enum PanelTool: String, CaseIterable, Codable {
    case attach, model, context, mic, reasoning, search

    var title: String {
        switch self {
        case .attach: return "Вложения и инструменты"
        case .model: return "Модель"
        case .context: return "Контекст"
        case .mic: return "Диктовка"
        case .reasoning: return "Рассуждения"
        case .search: return "Веб-поиск"
        }
    }

    var symbol: String {
        switch self {
        case .attach: return "plus"
        case .model: return "cpu"
        case .context: return "circle.dotted"
        case .mic: return "mic"
        case .reasoning: return "lightbulb"
        case .search: return "globe"
        }
    }
}

struct ModelPanel: Codable, Equatable {
    enum Height: String, Codable, CaseIterable {
        case half = "Половина", tall = "¾ экрана", full = "Весь экран"
    }

    var blocks: [PanelBlock] = [.init(.search), .init(.main), .init(.reasoning), .init(.other), .init(.settings)]
    var tools: [PanelTool] = [.attach, .model, .context, .mic]
    var avatar = 34
    var columns = 3
    var rowHeight = 71
    var showService = true
    var showSpecs = false
    var showLoaded = true
    var height = Height.half

    var visibleKinds: Set<PanelBlock.Kind> { Set(blocks.filter(\.visible).map(\.kind)) }

    var needsCatalog: Bool {
        let kinds = visibleKinds
        return !kinds.contains(.all) && !kinds.isSuperset(of: [.main, .other])
    }

    var valid: Bool {
        (22...52).contains(avatar) && (2...4).contains(columns) && (44...88).contains(rowHeight)
            && tools.contains(.model) && Set(tools).count == tools.count
            && Set(blocks.map(\.id)).count == blocks.count
            && blocks.allSatisfy { Set($0.entries).count == $0.entries.count }
    }
}

/// Шаблоны не затирают собственную раскладку, если просто переключаться между ними.
struct PanelPreferences: Codable, Equatable {
    enum Template: String, Codable, CaseIterable {
        case standard = "Стандартный", compact = "Компактный", tiles = "Плиточный", minimal = "Минималистичный", custom = "Свой"
    }

    var template = Template.standard
    var custom = ModelPanel()

    var layout: ModelPanel {
        get {
            switch template {
            case .standard: return ModelPanel(height: .full)
            case .compact:
                return ModelPanel(blocks: [.init(.search), .init(.favorites, .chips), .init(.recent, .portraits),
                                           .init(.reasoning), .init(.all), .init(.settings)],
                                  tools: [.attach, .model, .search, .context], avatar: 26, rowHeight: 46, showService: false)
            case .tiles:
                return ModelPanel(blocks: [.init(.search), .init(.current), .init(.reasoning), .init(.favorites, .grid),
                                           .init(.recent, .chips), .init(.local, .grid), .init(.phone, .grid),
                                           .init(.cloud, .grid), .init(.settings)],
                                  avatar: 42, height: .tall)
            case .minimal:
                return ModelPanel(blocks: [.init(.favorites, .portraits), .init(.recent, .chips), .init(.search)],
                                  tools: [.attach, .model, .reasoning], rowHeight: 50, showService: false)
            case .custom: return custom
            }
        }
        set {
            var edited = newValue
            if template != .custom {
                // Смена основы не должна удалять собранные вручную группы.
                for var group in custom.blocks where group.kind == .custom && !edited.blocks.contains(where: { $0.id == group.id }) {
                    group.visible = false
                    edited.blocks.append(group)
                }
            }
            custom = edited
            template = .custom
        }
    }

    static func load(_ data: Data?) -> Self {
        guard let data, var saved = try? JSONDecoder().decode(Self.self, from: withoutPictures(data)), saved.custom.valid else { return Self() }
        for index in saved.custom.blocks.indices {
            saved.custom.blocks[index].entries.removeAll { !ChatConfig.selectable($0.modelID) }
        }
        return saved
    }

    /// Группы «Картинки» больше нет: без неё сохранённая раскладка читается, а не сбрасывается целиком.
    private static func withoutPictures(_ data: Data) -> Data {
        guard var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var custom = json["custom"] as? [String: Any], let blocks = custom["blocks"] as? [[String: Any]] else { return data }
        custom["blocks"] = blocks.filter { $0["kind"] as? String != "images" }
        json["custom"] = custom
        return (try? JSONSerialization.data(withJSONObject: json)) ?? data
    }

    static func recent(_ id: String, before: [String]) -> [String] {
        [id] + before.filter { $0 != id }.prefix(4)
    }
}

/// Каталог уже отфильтрован настройками сайта. Скрытая или временно пропавшая модель
/// остаётся в сохранённой группе, но выбрать её нельзя. Поиск не зависит от раскладки.
struct PanelCatalog {
    let items: [ModelOption]
    let byID: [String: ModelOption]
    let preferences: ModelPickerPreferences

    init(_ models: [ModelOption], preferences: ModelPickerPreferences, query: String = "") {
        self.preferences = preferences
        items = preferences.visible(models, query: query)
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static func other(_ item: ModelOption) -> Bool {
        item.group == .phone || item.group == .hosted
    }

    /// `mine` — «Мои модели» (`ModelShelf`) для основного списка.
    func sections(_ blocks: [PanelBlock], current: String, recent: [String], mine: [String]? = nil) -> [String: [PanelEntry]] {
        var result: [String: [PanelEntry]] = [:]
        var shown = Set<String>()
        let groups = blocks.filter { $0.visible && $0.kind.containsModels }
        for block in groups.sorted(by: { $0.kind.priority < $1.kind.priority }) {
            if block.kind == .custom {
                result[block.id] = block.entries.filter { byID[$0.modelID] != nil }
                continue
            }
            let ids: [String]
            switch block.kind {
            case .recent: ids = recent
            case .current: ids = [current]
            case .main where mine != nil: ids = mine ?? []
            default:
                ids = items.compactMap { item in
                    let include: Bool
                    switch block.kind {
                    case .all: include = true
                    case .main: include = preferences.unified || preferences.favorite(item.id) || !Self.other(item)
                    case .favorites: include = preferences.favorite(item.id)
                    case .local: include = item.group == .local
                    case .cloud: include = item.group != .local && item.group != .phone
                    case .phone: include = item.group == .phone
                    default: include = false
                    }
                    return include ? item.id : nil
                }
            }
            result[block.id] = ids.compactMap { id in
                guard byID[id] != nil, shown.insert(id).inserted else { return nil }
                return PanelEntry(modelID: id)
            }
        }
        return result
    }
}

/// Только объявленные каталогом характеристики, без дополнительных запросов к ПК.
struct PanelSpecs {
    let capacity: Int?
    let quant: String?

    init(_ entry: [String: Any]) {
        let meta = ChatConfig.dict(entry["meta"])
        let size = entry["context_length"] ?? entry["context_window"] ?? entry["n_ctx"] ?? meta["n_ctx_train"]
        capacity = (size as? NSNumber)?.intValue
        quant = ChatConfig.text(entry["quantization"]) ?? ChatConfig.text(entry["quant"])
    }
}
