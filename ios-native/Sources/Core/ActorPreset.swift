import Foundation

/// Актёр или пресет (`WorkspacePreset` сайта): модель со своей ролью, параметрами, обложкой и базами знаний.
/// Настройки картинок и всё, чего телефон не меняет, хранятся и отправляются как пришли.
struct ActorPreset: Identifiable, Equatable {
    var id = ""
    var version = 0
    var name = ""
    var about = ""
    var greeting = ""
    var cover = ""
    var modelID = ""
    var config: [String: Any] = [:]
    var imageSettings: [String: Any] = [:]
    var knowledge = KnowledgeSelection()

    static func == (left: Self, right: Self) -> Bool { NSDictionary(dictionary: left.all).isEqual(to: right.all) }

    private var all: [String: Any] {
        var json = payload(tab: "")
        json["id"] = id
        json["version"] = version
        return json
    }

    init() {}

    init?(json: [String: Any]) {
        guard let id = ChatConfig.text(json["id"]), let name = ChatConfig.text(json["name"]) else { return nil }
        self.id = id
        self.name = name
        version = (json["version"] as? NSNumber)?.intValue ?? 0
        about = json["description"] as? String ?? ""
        greeting = json["greeting"] as? String ?? ""
        cover = json["cover"] as? String ?? ""
        modelID = json["model_id"] as? String ?? ""
        config = Self.supported(ChatConfig.dict(json["config"]))
        imageSettings = ChatConfig.dict(json["image_settings"])
        if imageSettings["source"] as? String == "aistudio" { imageSettings["source"] = "local" }
        knowledge = KnowledgeSelection(json["knowledge"])
    }

    /// Новый пресет: параметры выбранной модели как есть (`presetConfig`).
    init(model: String, settings: ServerSettings) {
        modelID = model
        use(settings, model: model)
    }

    /// «Из профиля»: роль и параметры — как у самой модели.
    mutating func use(_ settings: ServerSettings, model: String) {
        var values: [String: Any] = ["thinking": true, "reasoning_effort": "xhigh", "reasoning_strength": "high",
                                     "searchMode": ChatConfig.text(settings.shared["searchMode"]) ?? "disabled"]
        values.merge(ChatConfig.config(model: model, settings: settings, overrides: [:])) { _, new in new }
        config = Self.supported(values)
    }

    private static let keys: Set<String> = ["temperature", "top_p", "min_p", "top_k", "repeat_penalty", "presence_penalty",
                                            "frequency_penalty", "systemPrompt", "stop", "thinking", "reasoning_effort",
                                            "reasoning_strength", "searchMode", "contextSize"]

    /// Сервер принимает только эти поля; длина ответа не ограничивается.
    private static func supported(_ values: [String: Any]) -> [String: Any] {
        var result = values.filter { keys.contains($0.key) && !($0.value is NSNull) }
        result["max_tokens"] = -1
        // Других уровней у пресета сервер не знает.
        if !["low", "medium", "high", "xhigh"].contains(result["reasoning_effort"] as? String ?? "") { result["reasoning_effort"] = "xhigh" }
        let strength = result["reasoning_strength"] as? String ?? ""
        if !["none", "minimal", "low", "medium", "high", "xhigh", "max"].contains(strength) { result["reasoning_strength"] = "high" }
        return result
    }

    var prompt: String {
        get { config["systemPrompt"] as? String ?? "" }
        set { config["systemPrompt"] = newValue }
    }

    /// Тело `POST`/`PUT /api/workspace/presets`.
    func payload(tab: String) -> [String: Any] {
        var values = config
        values["stop"] = ((config["stop"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
        return ["name": name.trimmingCharacters(in: .whitespacesAndNewlines), "description": about,
                "greeting": greeting.trimmingCharacters(in: .whitespacesAndNewlines), "cover": cover, "model_id": modelID,
                "config": values, "image_settings": imageSettings, "knowledge": knowledge.json, "source_tab": tab]
    }

    /// Причина, по которой сохранить нельзя (`validatePreset`).
    var problem: String? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title.count > 100 { return "Введите название пресета от 1 до 100 символов." }
        if modelID.isEmpty { return "Выберите модель для этого пресета." }
        if about.count > 2000 { return "Описание должно быть не длиннее 2 000 символов." }
        if greeting.count > 160 { return "Приветствие должно быть не длиннее 160 символов." }
        if prompt.count > 64_000 { return "Системный промпт должен быть не длиннее 64 000 символов." }
        return images.problem
    }

    /// Параметры сессии с этим актёром (`presetOverrides`): по ним роль видят и сайт, и сервер.
    var overrides: [String: Any] {
        var result: [String: Any] = [
            modelID: config, "searchMode": ChatConfig.text(config["searchMode"]) ?? "disabled",
            "workspacePreset": ["id": id, "name": name, "greeting": greeting, "cover": cover, "model_id": modelID] as [String: Any],
            "imageSettings": imageSettings,
        ]
        if knowledge.enabled || !knowledge.collections.isEmpty { result["knowledge"] = knowledge.json }
        return result
    }

    var copy: ActorPreset {
        var copy = self
        copy.id = ""
        copy.version = 0
        copy.name = String(name.prefix(91)) + " (копия)"
        return copy
    }
}
