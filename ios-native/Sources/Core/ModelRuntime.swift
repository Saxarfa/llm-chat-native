import Foundation

/// Модели, которые держит ПК (`GET /api/models/runtime`): загружена ли, какой контекст, что сейчас выполняется.
struct ModelRuntime: Equatable {
    struct Model: Equatable {
        let id: String
        let state: String
        /// Контекст из настроек, действующий и наибольший.
        let configured: Int?
        let current: Int?
        let limit: Int
        let canContext: Bool

        var ready: Bool { state == "loaded" || state == "ready" }
        var unloaded: Bool { state == "unloaded" || state == "stopped" }

        var title: String {
            switch state {
            case "loaded", "ready": return "Готова"
            case "loading", "starting": return "Загружается"
            case "unloaded", "stopped": return "Выгружена"
            default: return "Нет данных"
            }
        }
    }

    struct Operation: Equatable {
        let model: String
        let state: String
        let error: String?

        var active: Bool { state != "completed" && state != "failed" }

        var title: String {
            switch state {
            case "waiting": return "В очереди"
            case "unloading": return "Выгружается"
            case "applying": return "Применяется контекст"
            default: return "Загружается"
            }
        }
    }

    static let contexts = [8192, 16384, 32768, 65536, 131072]

    var available = false
    var models: [Model] = []
    var operation: Operation?
    var endpoints: [String] = []

    init(json: [String: Any]) {
        available = json["available"] as? Bool ?? false
        models = ((json["models"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let id = ChatConfig.text(item["id"]) else { return nil }
            func number(_ key: String) -> Int? { (item[key] as? NSNumber)?.intValue }
            return Model(id: id, state: item["state"] as? String ?? "", configured: number("configured_context"),
                         current: number("runtime_context"), limit: number("max_context") ?? 0,
                         canContext: item["can_context"] as? Bool ?? false)
        }
        operation = Self.operation(json["operation"])
        endpoints = [json["managed_endpoint"] as? String].compactMap { $0 } + ((json["site_endpoints"] as? [String]) ?? [])
    }

    static func operation(_ raw: Any?) -> Operation? {
        let item = ChatConfig.dict(raw)
        guard let model = ChatConfig.text(item["model"]), let state = ChatConfig.text(item["state"]) else { return nil }
        return Operation(model: model, state: state, error: ChatConfig.text(item["error"]))
    }

    /// В «Подключении» выбран тот самый сервер, которым управляет сайт. Пустой адрес — он и есть.
    func manages(_ endpoint: String) -> Bool {
        func plain(_ raw: String) -> String {
            var text = raw
            for tail in ["/", "/v1"] where text.hasSuffix(tail) { text = String(text.dropLast(tail.count)) }
            return text.replacingOccurrences(of: "://localhost:", with: "://127.0.0.1:")
        }
        return endpoint.isEmpty || endpoints.contains { plain($0) == plain(endpoint) }
    }

    static func contextProblem(_ value: Int, limit: Int) -> String? {
        value >= 512 && value <= limit ? nil : "Контекст: от 512 до \(limit)."
    }
}

/// Инструменты модели (`modelTools.ts`): общий выключатель и по одному на каждый.
enum ModelTools {
    static let all: [Choice] = [
        Choice("generate_image", "Создание изображений"), Choice("web_search", "Поиск в интернете"),
        Choice("show_web_image", "Иллюстрации из интернета"), Choice("fetch_url", "Чтение веб-страниц"),
        Choice("search_knowledge", "Поиск в базе знаний"), Choice("read_knowledge", "Чтение документов"),
        Choice("read_chat_history", "Чтение истории чата"), Choice("remember_chat_note", "Заметки чата"),
        Choice("remember_memory", "Сохранение в память"), Choice("forget_memory", "Удаление из памяти"),
    ]

    /// Иллюстрации из поиска умеет только AI Studio.
    static func list(for model: String) -> [Choice] {
        all.filter { $0.value != "show_web_image" || model.hasPrefix("aistudio/") }
    }

    static func enabled(_ config: [String: Any]) -> Bool { config["toolCallingEnabled"] as? Bool != false }

    static func allowed(_ config: [String: Any], _ tool: String) -> Bool {
        ChatConfig.dict(config["toolPermissions"])[tool] as? Bool != false
    }

    static func setting(_ config: [String: Any], _ tool: String, _ on: Bool) -> [String: Any] {
        ChatConfig.dict(config["toolPermissions"]).merging([tool: on]) { _, new in new }
    }
}

/// Чем модель рисует в чате (`imageGenerationPreference`).
struct ImageGenerator: Equatable {
    static let key = "imageGeneration"
    static let sources = [Choice("default", "Общие настройки"), Choice("local", "Локальные"), Choice("aistudio", "Nano Banana")]
    static let ratios = ["auto", "1:1", "1:4", "1:8", "2:3", "3:2", "3:4", "4:1", "4:3", "4:5", "5:4", "8:1", "9:16", "16:9", "21:9"]
    static let sizes = ["auto", "1K", "2K", "4K", "8K"]

    var source = "default"
    var checkpoint = ""
    var ratio = "auto"
    var size = "1K"
    var auto4k = false

    init(_ raw: Any? = nil) {
        let json = ChatConfig.dict(raw)
        source = ChatConfig.text(json["source"]) ?? "default"
        checkpoint = json["local_model"] as? String ?? ""
        ratio = ChatConfig.text(json["aspect_ratio"]) ?? "auto"
        size = ChatConfig.text(json["image_size"]) ?? "1K"
        auto4k = json["allow_auto_4k"] as? Bool == true
    }

    var json: [String: Any] {
        ["source": source, "local_model": checkpoint, "aspect_ratio": ratio, "image_size": size, "allow_auto_4k": auto4k]
    }
}

/// Резервная копия аккаунта — тот же JSON, что скачивает и принимает сайт (`readChatArchive`).
enum ChatArchive {
    struct Parsed {
        let chats: [[String: Any]]
        let settings: [String: Any]?
    }

    static let invalid = "Выберите JSON-копию, сохранённую в Selene."
    /// Общие настройки, которые есть в копии. Ключи доступа в файл с телефона не попадают и из него не стираются.
    static let secrets: Set<String> = ["apiKey", "tavilyApiKey"]
    static let shared = ["endpoint", "apiKey", "model", "autoScroll", "autoTitle", "chatSuggestions", "searchProvider", "searxngUrl",
                         "tavilyApiKey", "searchMode", "searchMaxResults", "searchBlacklist"]

    static func make(chats: Any, settings: ServerSettings, now: Date = Date()) throws -> Data {
        var values = settings.shared.filter { !secrets.contains($0.key) }
        values["modelConfigs"] = settings.modelConfigs
        values["modelProfiles"] = settings.modelProfiles
        let archive: [String: Any] = ["version": 3, "exportedAt": ISO8601DateFormatter().string(from: now), "settings": values, "chats": chats]
        guard JSONSerialization.isValidJSONObject(archive) else { throw APIError(status: 0, message: "Не удалось собрать копию.") }
        return try JSONSerialization.data(withJSONObject: archive, options: [.prettyPrinted])
    }

    static func read(_ data: Data) throws -> Parsed {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = (json["version"] as? NSNumber)?.intValue, version == 2 || version == 3 else { throw APIError(status: 0, message: invalid) }
        let settings = json["settings"] as? [String: Any]
        guard json["settings"] == nil || settings != nil, json["chats"] == nil || json["chats"] is [Any] else {
            throw APIError(status: 0, message: invalid)
        }
        let raw = (json["chats"] as? [Any]) ?? []
        let chats = raw.compactMap { $0 as? [String: Any] }.filter { chat in
            guard let id = ChatConfig.text(chat["id"]), !id.hasPrefix("temp_") else { return false }
            return chat["partial"] as? Bool != true && (chat["messages"] == nil || chat["messages"] is NSNull || chat["messages"] is [Any])
        }
        guard chats.count == raw.count else { throw APIError(status: 0, message: "В копии есть сессия, которую нельзя восстановить.") }
        guard !chats.isEmpty || settings?.isEmpty == false else { throw APIError(status: 0, message: invalid) }
        for key in ["modelConfigs", "modelProfiles"] where settings?[key] != nil && !(settings?[key] is [String: Any]) {
            throw APIError(status: 0, message: invalid)
        }
        return Parsed(chats: chats, settings: settings?.isEmpty == false ? settings : nil)
    }

    /// Тело `POST /api/archive/import`. Профили, которых в копии нет, удаляются, как на сайте.
    static func body(_ archive: Parsed, current: ServerSettings) -> [String: Any] {
        var body: [String: Any] = ["chats": archive.chats]
        guard let settings = archive.settings else { return body }
        var patch: [String: Any] = ["source_tab": "ios", "settings": settings.filter { shared.contains($0.key) }, "deleted_model_profiles": [String]()]
        if let configs = settings["modelConfigs"] { patch["model_configs"] = configs }
        if let profiles = settings["modelProfiles"] as? [String: Any] {
            patch["model_profiles"] = profiles
            patch["deleted_model_profiles"] = current.modelProfiles.keys.filter { profiles[$0] == nil }.sorted()
        }
        body["settings_patch"] = patch
        return body
    }
}
