import Foundation

/// Настройки аккаунта с сервера (`GET /api/settings`). Хранятся словарями: набор полей
/// задаёт сайт, и клиент должен передавать их серверу без потерь.
struct ServerSettings {
    var shared: [String: Any] = [:]
    var modelConfigs: [String: Any] = [:]
    var modelProfiles: [String: Any] = [:]
    /// Уровень, выбранный быстрым режимом панели (`PanelEntry.applying`): он главнее и настроек актёра.
    var quickKeys: Set<String> = []

    // Метаданные каталога не входят в профиль и никогда не отправляются в /api/settings.
    var chatGPT: [String: ChatGPTModel] = [:]

    /// Модель новых сессий; удалённое подключение заменяет встроенная.
    var usualModel: String {
        ChatConfig.text(shared["model"]).flatMap { ChatConfig.selectable($0) ? $0 : nil } ?? ChatConfig.fallbackModel
    }

    func modelName(_ id: String) -> String {
        if let name = chatGPT[id]?.name, ChatConfig.text(ChatConfig.dict(modelProfiles[id])["alias"]) == nil { return name }
        return ChatConfig.modelName(id, profiles: modelProfiles)
    }

    func reasoning(_ id: String) -> ChatParameters.Reasoning? {
        ChatParameters.reasoning(id, chatGPT: chatGPT[id])
    }

    init() {}

    init(json: [String: Any], chatGPT: [String: ChatGPTModel] = [:]) {
        self.chatGPT = chatGPT
        shared = ChatConfig.dict(json["settings"])
        modelConfigs = ChatConfig.dict(json["model_configs"])
        modelProfiles = PhoneProfiles.merged(ChatConfig.dict(json["model_profiles"]))
    }

    /// Правка — своя или из события `settings_updated`: у моделей в ней только изменённые поля. Сводится так же, как на сервере.
    mutating func merge(_ patch: [String: Any]) {
        shared.merge(ChatConfig.dict(patch["settings"])) { _, new in new }
        for (model, value) in ChatConfig.dict(patch["model_configs"]) {
            let fields = ChatConfig.dict(value)
            var next = ChatConfig.dict(modelConfigs[model])
            let tools = ChatConfig.dict(next["toolPermissions"]).merging(ChatConfig.dict(fields["toolPermissions"])) { _, new in new }
            for (key, field) in fields { next[key] = field is NSNull ? nil : field }
            if fields["toolPermissions"] != nil { next["toolPermissions"] = tools }
            modelConfigs[model] = next
        }
        for (model, fields) in ChatConfig.dict(patch["model_profiles"]) {
            modelProfiles[model] = ChatConfig.dict(modelProfiles[model]).merging(ChatConfig.dict(fields)) { _, new in new }
        }
        for model in (patch["deleted_model_profiles"] as? [String]) ?? [] { modelProfiles[model] = nil }
    }

    /// В том виде, в каком их присылает ПК, — для снимка входа. Без метки: он ещё не знает о правке или прислал её событием.
    var json: [String: Any] { ["settings": shared, "model_configs": modelConfigs, "model_profiles": modelProfiles] }

    /// То же самое, что пришло в прошлый раз (без метаданных каталога).
    func same(as other: ServerSettings) -> Bool {
        NSDictionary(dictionary: shared).isEqual(to: other.shared) && NSDictionary(dictionary: modelConfigs).isEqual(to: other.modelConfigs)
            && NSDictionary(dictionary: modelProfiles).isEqual(to: other.modelProfiles)
    }
}

/// Имя и фото моделей телефона хранятся и на самом телефоне: так они видны без связи с ПК
/// и не теряются, если ПК не ответил. На ПК они уходят обычным профилем модели.
enum PhoneProfiles {
    private static let key = "phoneModelProfiles"

    static var all: [String: [String: Any]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json.compactMapValues { $0 as? [String: Any] }
    }

    static func save(_ id: String, _ patch: [String: Any]) {
        var profiles = all
        profiles[id] = (profiles[id] ?? [:]).merging(patch) { _, new in new }
        if let data = try? JSONSerialization.data(withJSONObject: profiles) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Профили с ПК, а поверх — сохранённые на телефоне для его моделей.
    static func merged(_ server: [String: Any]) -> [String: Any] {
        var result = server
        for (id, local) in all {
            result[id] = ChatConfig.dict(result[id]).merging(local) { _, phone in phone }
        }
        return result
    }
}

/// Параметры моделей телефона, изменённые без ПК: действуют сразу, а сюда складываются до связи с ним. У каждого адреса и
/// аккаунта — свои. Формат тот же, что у `POST /api/settings`.
enum PhoneEdits {
    private static func key(_ place: String) -> String { "phoneModelEdits:" + place }

    static func waiting(_ place: String) -> [String: Any] {
        guard let data = UserDefaults.standard.data(forKey: key(place)) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func add(_ patch: [String: Any], for place: String) {
        var all = waiting(place)
        for (part, models) in patch {
            var known = ChatConfig.dict(all[part])
            for (model, fields) in ChatConfig.dict(models) {
                known[model] = ChatConfig.dict(known[model]).merging(ChatConfig.dict(fields)) { _, new in new }
            }
            all[part] = known
        }
        guard let data = try? JSONSerialization.data(withJSONObject: all) else { return }
        UserDefaults.standard.set(data, forKey: key(place))
    }

    static func clear(_ place: String) { UserDefaults.standard.removeObject(forKey: key(place)) }
}

/// Параметры открытого чата, которые нужны при отправке.
struct ChatMeta {
    var overrides: [String: Any]
    var branch: String
    /// Ветки сессии; у чата без веток — пусто или одна «Основная».
    var branches: [ChatBranch] = []
    /// ПК подтвердил эти параметры. С диска они могли устареть: до сверки они не уходят с вопросом,
    /// иначе затёрли бы сохранённые на ПК.
    var checked = true

    var sendable: [String: Any]? { checked ? overrides : nil }
}

/// Ветка диалога (`branches` в ответе `/api/chats/{id}`), без сообщений.
struct ChatBranch: Identifiable, Equatable {
    let id: String
    let name: String
    let parentID: String?
    let messageCount: Int

    init(id: String, name: String, parentID: String? = nil, messageCount: Int = 0) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.messageCount = messageCount
    }

    static func list(_ value: Any?) -> [ChatBranch] {
        ((value as? [[String: Any]]) ?? []).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            let name = ((item["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return ChatBranch(id: id, name: name.isEmpty ? "Основная" : name,
                              parentID: item["parent_id"] as? String,
                              messageCount: (item["message_count"] as? NSNumber)?.intValue ?? 0)
        }
    }
}

/// Модель OpenAI — по подписке (`chatgpt/`) или по ключу API (`openai/`): уровни усилий у каждой свои
/// (`/api/providers/hosted`).
struct ChatGPTModel: Equatable {
    let name: String?
    let levels: [Choice]
    let fallback: String

    static func has(_ id: String) -> Bool { id.hasPrefix("chatgpt/") || id.hasPrefix("openai/") }

    init(_ entry: [String: Any] = [:]) {
        let title = (entry["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = title.isEmpty ? nil : HostedService.gptName(title)
        let usual = ChatParameters.claudeLevels
        let known = [Choice("none", "Без рассуждений")] + usual
        var seen = Set<String>()
        let choices = (entry["efforts"] as? [Any] ?? []).compactMap { raw -> Choice? in
            guard let value = raw as? String, seen.insert(value).inserted else { return nil }
            return known.first { $0.value == value }
        }
        levels = choices.isEmpty ? usual : choices
        fallback = known.first { $0.value == entry["default_effort"] as? String }?.value ?? "high"
    }
}

struct ModelOption: Identifiable, Equatable {
    enum Group: Int, CaseIterable {
        /// `claude` — модели Claude по API (с 0.17): в окне выбора они первые, как у приложения Claude.
        case local, phone, hosted, claude

        var title: String {
            switch self {
            case .local: return "Локальные"
            case .phone: return "На телефоне"
            case .hosted: return "API"
            case .claude: return "Claude API"
            }
        }
    }

    let id: String
    let name: String
    let group: Group
    /// Локальная модель уже загружена в память.
    let loaded: Bool
}

/// Облачные сервисы: подписка ChatGPT и сервисы по ключу API — OpenAI-совместимые (`hosted_providers.py`),
/// Claude и OpenAI (только Rust: `server-rs/src/hosted.rs`). На сайте — вкладки «Подписки» и «API»,
/// `hostedProviders`/`hostedName` в `domain.ts`; модель — `<сервис>/<id каталога>`. Порядок — как там.
/// Ключи и выбор моделей настраиваются на сайте; приложение только показывает включённые модели.
enum HostedService: String, CaseIterable {
    case chatgpt, openai, claude, gemini, openrouter, nvidia, groq

    var title: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .openai: return "OpenAI API"
        case .claude: return "Claude API"
        case .gemini: return "Gemini API"
        case .openrouter: return "OpenRouter API"
        case .nvidia: return "NVIDIA API"
        case .groq: return "Groq API"
        }
    }

    /// За ответ платят по ключу, а не подпиской: такую модель отмечает `ApiTag`.
    var byKey: Bool { self != .chatgpt }

    /// Заголовок раздела (`sourceHeading` сайта): у ключа «API» уже в названии.
    var heading: String { byKey ? title : "\(title) · подписка" }

    static func of(_ id: String) -> HostedService? {
        allCases.first { id.hasPrefix($0.rawValue + "/") }
    }

    /// Как `hosted_providers.display_name`: «openrouter/nvidia/nemotron-3-ultra-550b-a55b:free» →
    /// «Nemotron 3 Ultra 550B A55B»; Claude — как `hostedName` сайта и `claude_name` в Rust:
    /// «claude/claude-opus-5-5» → «Claude Opus 5.5».
    static func name(_ id: String) -> String {
        if let slash = id.firstIndex(of: "/") {
            let rest = id[id.index(after: slash)...]
            if rest.hasPrefix("claude-") { return claudeName(String(rest.dropFirst("claude-".count))) }
        }
        let last = id.split(separator: "/").last.map(String.init) ?? id
        var name = String(last.split(separator: ":", maxSplits: 1).first ?? Substring(last))
        name = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        name = name.replacingOccurrences(of: "\\b(\\d+(?:\\.\\d+)?)b\\b", with: "$1B",
                                         options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: "\\ba(\\d+)b\\b", with: "A$1B", options: [.regularExpression, .caseInsensitive])
        let upper: Set<String> = ["gpt", "oss", "it", "vl", "moe", "r1"]
        let title = name.split(whereSeparator: \.isWhitespace).map { word in
            upper.contains(word.lowercased()) ? word.uppercased() : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
        return gptName(title)
    }

    /// Одно написание имён GPT, как в «Агенте»: «GPT-6-Luna» и «GPT 6 Luna» → «GPT-6 Luna»;
    /// «GPT OSS 120B» не меняется (`gptName` в `domain.ts`, `gpt_name` в Rust).
    static func gptName(_ name: String) -> String {
        let parts = name.split { $0 == "-" || $0.isWhitespace }.map(String.init)
        guard parts.count > 1, parts[0].lowercased() == "gpt", let digit = parts[1].first,
              digit.isASCII, digit.isNumber else { return name }
        return (["GPT-" + parts[1]] + parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() })
            .joined(separator: " ")
    }

    /// «opus-5-5» → «Claude Opus 5.5»: числа до двух знаков — версия через точку, дата снимка
    /// («-20251001») отбрасывается (`claudeName` в `domain.ts`).
    static func claudeName(_ rest: String) -> String {
        var words = ["Claude"]
        var version: [String] = []
        for part in rest.split(separator: "-") {
            let piece = String(part)
            if piece.allSatisfy({ $0.isASCII && $0.isNumber }) {
                if piece.count <= 2 { version.append(piece) }
                continue
            }
            if !version.isEmpty {
                words.append(version.joined(separator: "."))
                version = []
            }
            words.append(piece.prefix(1).uppercased() + piece.dropFirst())
        }
        if !version.isEmpty { words.append(version.joined(separator: ".")) }
        return words.joined(separator: " ")
    }

    /// Порядок моделей Claude в окне выбора, как у приложения Claude: Fable, Mythos, Opus, Sonnet, Haiku,
    /// внутри семейства — новые выше.
    static func claudeOrder(_ id: String) -> (family: Int, version: [Int]) {
        let rest = id.split(separator: "/", maxSplits: 1).last.map(String.init) ?? id
        let parts = rest.split(separator: "-").map(String.init)
        let families = ["fable", "mythos", "opus", "sonnet", "haiku"]
        let family = parts.compactMap { families.firstIndex(of: $0.lowercased()) }.first ?? families.count
        let version = parts.compactMap { part -> Int? in
            guard part.count <= 2, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        return (family, version)
    }
}

/// Перенос логики сайта (`frontend/src/domain.ts`, `store.ts: inferencePayload`):
/// какие параметры уходят серверу вместе с сообщением. Менять только вместе с сайтом.
enum ChatConfig {
    static let fallbackModel = "qwen4-35b-a3b"

    static let defaultPrompt = ""

    /// Подключения, которых больше нет: модели из старых настроек не показываются.
    private static let removedServices = ["claude-code/", "google-subscription/", "gemini-web/", "google/", "aistudio/"]

    /// Имена удалённых моделей — для прежних ответов.
    private static let oldNames: [String: String] = [
        "aistudio/gemini-omni-1.2-flash": "Gemini Omni 1.2 Flash",
        "aistudio/gemini-nano-banana-3": "Nano Banana 3",
        "aistudio/gemini-4-neon": "Gemini 4 Neon",
        "aistudio/gemini-helium": "Gemini Helium",
        "aistudio/gemini-4-carbon": "Gemini 4 Carbon",
    ]

    private static let localNames: [String: String] = [
        "qwen4-35b-a3b": "Qwen4 35B-A3B",
    ]

    // MARK: - Разбор JSON

    /// Значение без `null`: как `??` в JavaScript.
    static func present(_ value: Any?) -> Any? {
        guard let value, !(value is NSNull) else { return nil }
        return value
    }

    static func dict(_ value: Any?) -> [String: Any] {
        (value as? [String: Any]) ?? [:]
    }

    static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    // MARK: - Имена и группы моделей

    static func selectable(_ id: String) -> Bool {
        !removedServices.contains { id.hasPrefix($0) }
    }

    static func group(of id: String) -> ModelOption.Group {
        if PhoneModelID.isPhone(id) { return .phone }
        if HostedService.of(id) == .claude { return .claude }
        // Удалённое подключение — не модель ПК: у неё нет ни загрузки, ни параметров.
        if HostedService.of(id) != nil || !selectable(id) { return .hosted }
        return .local
    }

    static func modelName(_ id: String, profiles: [String: Any]) -> String {
        if let alias = text(dict(profiles[id])["alias"]) { return alias }
        if PhoneModelID.isPhone(id) { return PhoneModelNames.display(id) }
        if HostedService.of(id) != nil { return HostedService.name(id) }

        if let old = oldNames[id] { return old }
        if id.hasPrefix("aistudio/") { return titleCased(String(id.dropFirst("aistudio/".count))) }
        if let known = localNames[id] { return known }
        var prefix = ""
        var rest = id
        if rest.hasPrefix("google/") {
            prefix = "Google · "
            rest = String(rest.dropFirst("google/".count))
        }
        var name = titleCased(rest)
        name = name.replacingOccurrences(of: "\\b(\\d+)b\\b", with: "$1B", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: "\\bqat\\b", with: "QAT", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: "\\biq(\\d)", with: "IQ$1", options: [.regularExpression, .caseInsensitive])
        return prefix + name
    }

    private static func titleCased(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { word in word.prefix(1).uppercased() + word.dropFirst() }
            .joined(separator: " ")
    }

    // MARK: - Параметры генерации

    private static func modelDefaults(_ model: String) -> [String: Any] {
        // Сервер не передаёт параметры выборки этим сервисам.
        if model.hasPrefix("claude/") || model.hasPrefix("gemini/") || ChatGPTModel.has(model) {
            return ["thinking": true, "max_tokens": -1]
        }
        // Облачные сервисы, как `modelDefaults` в `domain.ts`: Groq — без штрафов (отвергает лишние поля).
        if model.hasPrefix("groq/") {
            return ["temperature": 0.6, "top_p": 0.95, "thinking": true, "max_tokens": -1]
        }
        if HostedService.of(model) != nil {
            return ["temperature": 0.6, "top_p": 0.95, "presence_penalty": 0, "frequency_penalty": 0,
                    "thinking": true, "max_tokens": -1]
        }
        switch model {
        // Карточка Qwen4, режим с рассуждениями (без них — `qwenInstruct`), как `modelDefaults` в `domain.ts`.
        case "qwen4-35b-a3b":
            return ["temperature": 1, "top_p": 0.95, "min_p": 0, "top_k": 20, "repeat_penalty": 1,
                    "presence_penalty": 0, "frequency_penalty": 0, "max_tokens": -1]
        default:
            return [:]
        }
    }

    /// Qwen4 с выключенными рассуждениями: значения из карточки модели.
    private static let qwenInstruct: [String: Any] = [
        "temperature": 0.7, "top_p": 0.8, "min_p": 0, "top_k": 20, "repeat_penalty": 1,
        "presence_penalty": 1.5, "frequency_penalty": 0,
    ]

    /// Усилия Claude (`reasoningStrength` сайта): выбранный уровень, иначе «Средний», а при выключенных
    /// рассуждениях — «Низкий». Уровень, которого у модели нет, сервер опускает до ближайшего ниже (`claude::clamp`).
    private static func claudeStrength(saved: [String: Any]) -> String {
        let chosen = text(saved["reasoning_strength"]) ?? ((saved["thinking"] as? Bool) == false ? "low" : "medium")
        return ChatParameters.claudeLevels.contains { $0.value == chosen } ? chosen : "medium"
    }

    private static let levelOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// Уровень Gemini API и ChatGPT (`reasoningStrength` сайта): при выключенных рассуждениях — самый слабый, иначе выбранный
    /// или ближайший ниже него (самый слабый, если ниже нет); без выбора — уровень модели по умолчанию.
    private static func nearestStrength(_ options: (levels: [Choice], fallback: String), saved: [String: Any]) -> String {
        let levels = options.levels.map(\.value)
        if (saved["thinking"] as? Bool) == false { return levels.first ?? options.fallback }
        var chosen = text(saved["reasoning_strength"]) ?? options.fallback
        if !levelOrder.contains(chosen) { chosen = options.fallback }
        if levels.contains(chosen) { return chosen }
        let rank = levelOrder.firstIndex(of: chosen) ?? 0
        return levels.last { (levelOrder.firstIndex(of: $0) ?? 0) < rank } ?? levels.first ?? options.fallback
    }

    /// Итоговые параметры модели: общие умолчания ← умолчания модели ← профиль ← параметры чата.
    static func config(model: String, settings: ServerSettings, overrides: [String: Any]) -> [String: Any] {
        var config: [String: Any] = [
            "temperature": 0.7, "top_p": 0.9, "min_p": 0.05, "top_k": 40, "repeat_penalty": 1.1,
            "presence_penalty": 0, "frequency_penalty": 0, "max_tokens": -1,
            "systemPrompt": defaultPrompt, "stop": [String](),
        ]
        config.merge(modelDefaults(model)) { _, new in new }
        let profile = dict(settings.modelProfiles[model])
        // Своя инструкция модели, иначе встроенная. «Общей инструкции» больше нет (удалена 13.11.2026).
        config["systemPrompt"] = present(profile["systemPrompt"]) ?? defaultPrompt
        // `null` на сервере — значение сброшено: действует профиль.
        let saved = dict(settings.modelConfigs[model]).merging(dict(overrides[model])) { _, new in new }
            .filter { !($0.value is NSNull) }
        if model == "qwen4-35b-a3b", (saved["thinking"] as? Bool) == false {
            config.merge(qwenInstruct) { _, new in new }
        }
        config.merge(saved) { _, new in new }

        if model.hasPrefix("claude/") {
            config["reasoning_strength"] = claudeStrength(saved: saved)
        } else if ChatGPTModel.has(model) {
            let metadata = settings.chatGPT[model] ?? ChatGPTModel()
            config["reasoning_strength"] = nearestStrength((metadata.levels, metadata.fallback), saved: saved)
        } else if let gemini = ChatParameters.geminiLevels[model] {
            config["reasoning_strength"] = nearestStrength(gemini, saved: saved)
        }
        // Длина ответа не ограничивается, как на сайте (`configFor` всегда ставит −1): сохранённый предел
        // из прежних версий приложения больше не уходит серверу. Предел есть только у моделей телефона.
        if !PhoneModelID.isPhone(model) { config["max_tokens"] = -1 }
        for retired in ["mirostat", "mirostat_tau", "mirostat_eta"] {
            config.removeValue(forKey: retired)
        }

        var stop: Any? = config["stop"]
        if let list = stop as? [Any], list.isEmpty { stop = config["stop_tokens"] }
        if stop == nil || stop is NSNull { stop = config["stop_tokens"] }
        if let list = stop as? [Any] {
            config["stop"] = list
        } else if let line = stop as? String {
            config["stop"] = line.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            config["stop"] = [String]()
        }
        return config
    }

    static func connection(_ shared: [String: Any], serverURL: URL?) -> [String: String] {
        // Адрес самого сайта означает «модель по умолчанию на сервере» — как пустая строка.
        var endpoint = (shared["endpoint"] as? String) ?? ""
        let own = (serverURL?.absoluteString ?? "") + "/v1"
        let normalized = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
        if normalized == own || normalized == "http://localhost:8000/v1" || normalized == "http://127.0.0.1:8000/v1" {
            endpoint = ""
        }
        return ["endpoint": endpoint, "apiKey": (shared["apiKey"] as? String) ?? ""]
    }

    /// Роль и параметры актёра (`presetOverrides` в `workspacePreset.ts`): действуют только в его чате и только
    /// у модели, для которой он сделан.
    static func actorOverrides(_ overrides: [String: Any], settings: ServerSettings = ServerSettings()) -> [String: Any] {
        guard let model = text(dict(overrides["workspacePreset"])["model_id"]) else { return [:] }
        let own = dict(overrides[model]).filter { !settings.quickKeys.contains($0.key) }
        return own.isEmpty ? [:] : [model: own]
    }

    /// Чат без актёра: сменили модель (`withoutPreset` сайта).
    static func withoutActor(_ overrides: [String: Any]) -> [String: Any] {
        guard let model = text(dict(overrides["workspacePreset"])["model_id"]) else { return overrides }
        return overrides.filter { ![model, "workspacePreset", "imageSettings", "searchMode", "knowledge"].contains($0.key) }
    }

    /// Тело `POST /api/chat/generate`. `overrides == nil` — параметры чата ещё не загружены:
    /// тогда поле не отправляется вовсе, чтобы сервер не затёр сохранённые.
    static func payload(chatID: String, model: String, settings: ServerSettings, overrides: [String: Any]?,
                        branch: String, serverURL: URL?, message: String, messageID: String,
                        attachments: [[String: Any]] = []) -> [String: Any] {
        let over = overrides ?? [:]
        let shared = settings.shared
        // Параметры модели в приложении общие для всех её чатов: правки отдельного чата
        // (`overrides[model]`, их ставит только сайт) не учитываются. Исключение — чат с актёром.
        var values = config(model: model, settings: settings, overrides: actorOverrides(over, settings: settings))

        values.merge(connection(shared, serverURL: serverURL)) { _, new in new }

        let mode = searchMode(over, settings: settings)
        // Qwen4 сочетает выключатель и уровни; у облачных моделей с уровнями выключателя нет.
        var thinking = true
        if ChatParameters.usesEffort(model) {
            thinking = (values["thinking"] as? Bool) ?? (over["thinking"] as? Bool) ?? true
            values["reasoning_effort"] = ChatParameters.effort(values)
        } else if case .toggle? = settings.reasoning(model) {
            thinking = (values["thinking"] as? Bool) ?? (over["thinking"] as? Bool) ?? true
        }

        var body: [String: Any] = [
            "chat_id": chatID,
            "expected_branch_id": branch,
            "model": model,
            "settings": values,
            "system_prompt": present(values["systemPrompt"]) ?? defaultPrompt,
            "client_timezone": TimeZone.current.identifier,
            "client_utc_offset_minutes": TimeZone.current.secondsFromGMT() / 60,
            "thinking": thinking,
            "web_search": mode != "disabled",
            "search_mode": mode,
            // Ответ со схемами приложение рисует само (`DiagramBlockView`): сервер скажет об этом модели.
            "diagrams": true,
            "search_provider": text(shared["searchProvider"]) ?? "searxng",
            "searxng_url": text(shared["searxngUrl"]) ?? "http://127.0.0.1:8080",
            "tavily_api_key": (shared["tavilyApiKey"] as? String) ?? "",
            "search_max_results": (shared["searchMaxResults"] as? Int) ?? 5,
            "search_blacklist": (shared["searchBlacklist"] as? String) ?? "",
            "message": message,
            "message_id": messageID,
            "attachments": attachments,
        ]
        // У старой сессии без своего режима запоминаем выбор при следующей отправке.
        // nil означает, что ПК ещё не подтвердил параметры. Их по-прежнему не отправляем.
        if var overrides {
            overrides["searchMode"] = mode
            body["overrides"] = overrides
        }
        return body
    }

    static func searchMode(_ overrides: [String: Any], settings: ServerSettings) -> String {
        text(overrides["searchMode"]) ?? text(settings.shared["searchMode"]) ?? "auto"
    }
}

extension ModelOption {
    static func refreshed(_ fresh: [Self], previous: [Self], local: Bool, hosted: Bool) -> [Self] {
        let freshIDs = Set(fresh.map(\.id))
        return fresh + previous.filter { item in
            guard !freshIDs.contains(item.id), ChatConfig.selectable(item.id) else { return false }
            switch item.group {
            case .local: return !local
            case .hosted, .claude: return !hosted
            case .phone: return false
            }
        }
    }
}
