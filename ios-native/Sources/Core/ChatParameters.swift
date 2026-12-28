import Foundation

/// Вариант выбора: значение для сервера и подпись.
struct Choice: Hashable, Identifiable {
    let value: String
    let label: String

    init(_ value: String, _ label: String) {
        self.value = value
        self.label = label
    }

    var id: String { value }
}

/// Числовой параметр генерации: подпись, пределы, шаг.
struct ParameterSpec: Identifiable {
    let key: String
    let label: String
    let min: Double
    let max: Double
    let step: Double
    /// Значение, которое показывать, пока параметр нигде не задан (у моделей телефона — умолчание движка).
    var fallback: Double?

    var id: String { key }
    var isInteger: Bool { step >= 1 }
}

/// Какие параметры показывать для модели. Перенос `frontend/src/domain.ts`
/// (`parameterSupported`, `reasoningKind`, `reasoningLevels`) и списков из `Settings.tsx`.
/// Менять только вместе с сайтом.
enum ChatParameters {
    /// Названия параметров генерации не переводятся (решение пользователя 16.11.2026): так их знает llama.cpp.
    static let specs: [ParameterSpec] = [
        ParameterSpec(key: "temperature", label: "Temperature", min: 0, max: 2, step: 0.05),
        ParameterSpec(key: "top_p", label: "Top-P", min: 0, max: 1, step: 0.05),
        ParameterSpec(key: "min_p", label: "Min-P", min: 0, max: 1, step: 0.01),
        ParameterSpec(key: "max_tokens", label: "Max tokens", min: 1, max: 131072, step: 1),
        ParameterSpec(key: "top_k", label: "Top-K", min: 0, max: 1000, step: 1),
        ParameterSpec(key: "repeat_penalty", label: "Repeat penalty", min: 0, max: 3, step: 0.05),
        ParameterSpec(key: "presence_penalty", label: "Presence penalty", min: -2, max: 2, step: 0.05),
        ParameterSpec(key: "frequency_penalty", label: "Frequency penalty", min: -2, max: 2, step: 0.05),
    ]

    /// Остальные параметры выборки llama.cpp. Есть только у моделей на телефоне: ими управляет
    /// `LlamaRunner.makeSampler`, а сервер ПК их не знает. Умолчания — как у движка (`fallback`).
    static let phoneSpecs: [ParameterSpec] = [
        ParameterSpec(key: "repeat_last_n", label: "Repeat last N", min: 0, max: 4096, step: 1,
                      fallback: 64),
        ParameterSpec(key: "typical_p", label: "Typical-P", min: 0, max: 1, step: 0.01,
                      fallback: 1),
        ParameterSpec(key: "top_n_sigma", label: "Top-N sigma", min: 0, max: 5, step: 0.1,
                      fallback: 0),
        ParameterSpec(key: "xtc_probability", label: "XTC probability", min: 0, max: 1, step: 0.01,
                      fallback: 0),
        ParameterSpec(key: "xtc_threshold", label: "XTC threshold", min: 0, max: 0.5, step: 0.01,
                      fallback: 0.1),
        ParameterSpec(key: "dry_multiplier", label: "DRY multiplier", min: 0, max: 5, step: 0.05,
                      fallback: 0),
        ParameterSpec(key: "dry_base", label: "DRY base", min: 1, max: 4, step: 0.05,
                      fallback: 1.75),
        ParameterSpec(key: "dry_allowed_length", label: "DRY allowed length", min: 1, max: 20, step: 1,
                      fallback: 2),
        ParameterSpec(key: "dry_penalty_last_n", label: "DRY penalty last N", min: 0, max: 8192, step: 1,
                      fallback: 512),
        ParameterSpec(key: "seed", label: "Seed", min: -1, max: 2147483647, step: 1,
                      fallback: -1),
    ]

    /// Все параметры генерации, которые есть у модели в приложении. У моделей телефона — все (их выборкой
    /// управляет `LlamaRunner`, в том числе длиной ответа); у остальных — только те, что принимает сервер.
    static func allSpecs(for model: String, onPhone: Bool) -> [ParameterSpec] {
        onPhone ? specs + phoneSpecs : specs.filter { supported(model, $0.key) }
    }

    /// Главные параметры показываются сразу, остальные — в «Расширенных».
    static let mainKeys: Set<String> = ["temperature", "max_tokens"]

    /// Ключи рассуждений.
    static let reasoningKeys: Set<String> = ["thinking", "reasoning_effort", "reasoning_strength"]

    static let searchModes: [Choice] = [
        Choice("disabled", "Выкл"), Choice("auto", "Авто"), Choice("forced", "Всегда"),
    ]

    // MARK: - Модели

    /// Перенос `parameterSupported` сайта. Длины ответа (`max_tokens`) нет ни у одной модели ПК и облака —
    /// сайт всегда шлёт −1; у Claude параметров выборки нет вовсе (текущие модели отвергают
    /// temperature/top_p, остаются только уровни рассуждений).
    static func supported(_ model: String, _ key: String) -> Bool {
        if key == "max_tokens" || !ChatConfig.selectable(model) { return false }
        // Облачные сервисы: Groq не принимает штрафы, Claude, ChatGPT и Google — без параметров выборки.
        if model.hasPrefix("groq/") { return ["temperature", "top_p"].contains(key) }
        if model.hasPrefix("claude/") || model.hasPrefix("gemini/") || ChatGPTModel.has(model) { return false }
        if HostedService.of(model) != nil {
            return ["temperature", "top_p", "presence_penalty", "frequency_penalty"].contains(key)
        }
        return true
    }

    enum Reasoning {
        /// Выключатель «Рассуждения».
        case toggle
        /// Выбор уровня.
        case levels([Choice])
    }

    // У Qwen4 выключение не стирает последний уровень. «off» существует только в интерфейсе.
    private static let qwenLevels = [Choice("off", "Без рассуждений"), Choice("low", "Низкий"),
                                     Choice("high", "Высокий"), Choice("xhigh", "Максимальный")]

    static func usesEffort(_ id: String) -> Bool { id == "qwen4-35b-a3b" }

    static func effort(_ config: [String: Any]) -> String {
        let chosen = config["reasoning_effort"] as? String
        return qwenLevels.dropFirst().first { $0.value == chosen }?.value ?? "high"
    }

    static func level(_ id: String, config: [String: Any]) -> String {
        guard usesEffort(id) else { return ChatConfig.text(config["reasoning_strength"]) ?? "high" }
        return config["thinking"] as? Bool == false ? "off" : effort(config)
    }

    static func levelPatch(_ id: String, value: String, config: [String: Any]) -> [String: Any] {
        guard usesEffort(id) else { return ["thinking": true, "reasoning_strength": value] }
        return ["thinking": value != "off", "reasoning_effort": value == "off" ? effort(config) : value]
    }

    /// Усилия Claude (`output_config.effort`, `claudeLevels` сайта). Каталог у моделей разный — уровень, которого
    /// у модели нет, сервер опускает до ближайшего ниже, поэтому список один для всех.
    static let claudeLevels: [Choice] = [
        Choice("low", "Низкий"), Choice("medium", "Средний"), Choice("high", "Высокий"),
        Choice("xhigh", "Очень высокий"), Choice("max", "Максимальный"),
    ]

    /// Уровни Gemini API (`geminiTable` сайта, `hosted::gemini_levels` сервера) от слабого к сильному и уровень
    /// модели по умолчанию — по странице Google «Thinking». Выключаются рассуждения только у 2.5 Flash и Flash-Lite;
    /// модели не из таблицы остаются с выключателем.
    static let geminiLevels: [String: (levels: [Choice], fallback: String)] = {
        let labels = ["none": "Без рассуждений", "minimal": "Минимальный", "low": "Низкий", "medium": "Средний",
                      "high": "Высокий", "xhigh": "Максимальный"]
        let groups: [(ids: [String], levels: [String], fallback: String)] = [
            (["gemini-helium"], ["minimal", "low", "medium", "high", "xhigh"], "high"),
            (["gemini-4-neon"], ["low", "medium", "high", "xhigh"], "high"),
            (["gemini-4-carbon", "gemini-3.8-flash"], ["low", "medium", "high"], "medium"),
            (["gemini-3.1-pro-preview", "gemini-3.1-pro-preview-customtools", "gemini-2.5-pro"], ["low", "medium", "high"], "high"),
            (["gemini-3.6-flash"], ["minimal", "low", "medium", "high"], "medium"),
            (["gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.1-flash-lite-preview"], ["minimal", "low", "medium", "high"], "minimal"),
            (["gemini-3-flash-preview"], ["minimal", "low", "medium", "high"], "high"),
            (["gemini-2.5-flash"], ["none", "low", "medium", "high"], "high"),
            (["gemini-2.5-flash-lite"], ["none", "low", "medium", "high"], "none"),
        ]
        var table: [String: (levels: [Choice], fallback: String)] = [:]
        for group in groups {
            let choices = group.levels.map { Choice($0, labels[$0] ?? $0) }
            for id in group.ids { table["gemini/" + id] = (choices, group.fallback) }
        }
        return table
    }()

    static func reasoning(_ model: String, chatGPT: ChatGPTModel? = nil) -> Reasoning? {
        if usesEffort(model) { return .levels(qwenLevels) }
        if ChatGPTModel.has(model) { return .levels(chatGPT?.levels ?? claudeLevels) }
        if model.hasPrefix("claude/") { return .levels(claudeLevels) }
        if let gemini = geminiLevels[model] { return .levels(gemini.levels) }
        if HostedService.of(model) != nil { return .toggle }
        return nil
    }

    /// Число из JSON (`Int`, `Double` или `NSNumber`).
    static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    /// Значение для сохранения: целое — как `Int`, дробное — до тысячных. Ползунок выравнивает по шагу сам (`ParameterRow.snap`),
    /// а набранное остаётся как набрали.
    static func stored(_ value: Double, spec: ParameterSpec) -> Any {
        if spec.isInteger { return Int(value.rounded()) }
        return (value * 1000).rounded() / 1000
    }
}
