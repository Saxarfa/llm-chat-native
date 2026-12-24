import XCTest
@testable import LLMChat

/// 0.17: модели Claude по API и уровни усилий (перенос `domain.ts`), параметры генерации только там, где их
/// принимает сервер, вывод ответа словами и «Стоимость» сессии (перенос `modelPrices.ts`).
final class ClaudeApiTests: XCTestCase {
    private let opus = "claude/claude-opus-5-5"

    func testClaudeNamesAndGroup() {
        // Как `hostedName` сайта и `claude_name` в Rust.
        XCTAssertEqual(HostedService.name(opus), "Claude Opus 5.5")
        XCTAssertEqual(HostedService.name("claude/claude-fable-5-2"), "Claude Fable 5.2")
        XCTAssertEqual(HostedService.name("claude/claude-haiku-4-5-20251001"), "Claude Haiku 4.5", "дата снимка отбрасывается")
        XCTAssertEqual(HostedService.of(opus), .claude)
        XCTAssertEqual(ChatConfig.group(of: opus), .claude)
        XCTAssertEqual(ChatConfig.group(of: "groq/openai/gpt-oss-120b"), .hosted, "остальные сервисы — по-прежнему «API»")
        XCTAssertEqual(ChatConfig.modelName("claude/claude-sonnet-5-5", profiles: [:]), "Claude Sonnet 5.5")
    }

    func testGoogleSharesTheAPICatalog() {
        let model = "gemini/gemini-3.8-flash"
        XCTAssertEqual(HostedService.of(model), .gemini)
        XCTAssertEqual(ChatConfig.group(of: model), .hosted)
        XCTAssertFalse(ChatParameters.supported(model, "temperature"))
    }

    func testGeminiLevelsLikeSite() {
        // Уровни и умолчания — как `geminiTable` сайта; модель не из таблицы остаётся с выключателем.
        guard case .levels(let neon)? = ChatParameters.reasoning("gemini/gemini-4-neon") else { return XCTFail("у Gemini 4 Neon — уровни") }
        XCTAssertEqual(neon.map(\.value), ["low", "medium", "high", "xhigh"])
        guard case .levels(let old)? = ChatParameters.reasoning("gemini/gemini-2.5-flash") else { return XCTFail("у 2.5 Flash — уровни") }
        XCTAssertEqual(old.map(\.value), ["none", "low", "medium", "high"])
        guard case .toggle? = ChatParameters.reasoning("gemini/gemini-flash-latest") else { return XCTFail("псевдоним — выключатель") }

        let strength = { (model: String, saved: [String: Any]) -> String? in
            var settings = ServerSettings()
            settings.modelConfigs[model] = saved
            return ChatConfig.config(model: model, settings: settings, overrides: [:])["reasoning_strength"] as? String
        }
        XCTAssertEqual(strength("gemini/gemini-4-neon", [:]), "high")
        XCTAssertEqual(strength("gemini/gemini-4-carbon", [:]), "medium")
        XCTAssertEqual(strength("gemini/gemini-3.5-flash-lite", [:]), "minimal")
        XCTAssertEqual(strength("gemini/gemini-3.8-flash", ["thinking": false]), "low")
        XCTAssertEqual(strength("gemini/gemini-3.8-flash", ["reasoning_strength": "xhigh"]), "high")
        XCTAssertEqual(strength("gemini/gemini-4-neon", ["reasoning_strength": "minimal"]), "low")
        XCTAssertEqual(strength("gemini/gemini-4-neon", ["reasoning_strength": "odd"]), "high")
    }

    func testClaudeOrderLikeClaudeApp() {
        let ids = ["claude/claude-haiku-5-5", "claude/claude-sonnet-5-5", "claude/claude-opus-4-8",
                   "claude/claude-opus-5-5", "claude/claude-fable-5-2"]
        let sorted = ids.sorted { a, b in
            let x = HostedService.claudeOrder(a), y = HostedService.claudeOrder(b)
            return x.family != y.family ? x.family < y.family : y.version.lexicographicallyPrecedes(x.version)
        }
        XCTAssertEqual(sorted, ["claude/claude-fable-5-2", "claude/claude-opus-5-5", "claude/claude-opus-4-8",
                                "claude/claude-sonnet-5-5", "claude/claude-haiku-5-5"])
    }

    func testClaudeEffortLevels() {
        // Параметров выборки нет (текущие модели их отвергают) — только уровни рассуждений.
        for key in ["temperature", "top_p", "top_k", "min_p", "max_tokens", "presence_penalty", "repeat_penalty"] {
            XCTAssertFalse(ChatParameters.supported(opus, key), key)
        }
        XCTAssertTrue(ChatParameters.allSpecs(for: opus, onPhone: false).isEmpty)
        guard case .levels(let levels)? = ChatParameters.reasoning(opus) else { return XCTFail("у Claude — уровни усилий") }
        XCTAssertEqual(levels.map(\.value), ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(levels.map(\.label), ["Низкий", "Средний", "Высокий", "Очень высокий", "Максимальный"])

        // Умолчание — «Средний», при выключенных рассуждениях — «Низкий», неизвестный уровень — «Средний».
        XCTAssertEqual(ChatConfig.config(model: opus, settings: ServerSettings(), overrides: [:])["reasoning_strength"] as? String,
                       "medium")
        var settings = ServerSettings()
        settings.modelConfigs[opus] = ["thinking": false]
        XCTAssertEqual(ChatConfig.config(model: opus, settings: settings, overrides: [:])["reasoning_strength"] as? String, "low")
        settings.modelConfigs[opus] = ["reasoning_strength": "minimal"]
        XCTAssertEqual(ChatConfig.config(model: opus, settings: settings, overrides: [:])["reasoning_strength"] as? String, "medium")

        // Выбранный уровень уходит серверу, рассуждения в запросе включены (`inferencePayload`: kind «effort»).
        settings.modelConfigs[opus] = ["reasoning_strength": "max", "thinking": true]
        let body = ChatConfig.payload(chatID: "c", model: opus, settings: settings, overrides: nil, branch: "main",
                                      serverURL: nil, message: "Привет", messageID: "u1")
        XCTAssertEqual(body["thinking"] as? Bool, true)
        XCTAssertEqual(ChatConfig.dict(body["settings"])["reasoning_strength"] as? String, "max")
    }

    @MainActor
    func testChoosingLevelTurnsThinkingOn() async {
        let app = AppModel(preview: .chat)
        await app.setModelValue("reasoning_strength", "high", model: opus)
        XCTAssertEqual(app.savedModelValues(opus)["reasoning_strength"] as? String, "high")
        XCTAssertEqual(app.savedModelValues(opus)["thinking"] as? Bool, true, "как на сайте: выбор уровня включает рассуждения")
    }

    func testGenerationSettingsOnlyWhereSupported() {
        // Длины ответа нет ни у одной модели ПК и облака (сайт всегда шлёт −1); у телефона — есть.
        XCTAssertFalse(ChatParameters.supported("qwen4-35b-a3b", "max_tokens"))
        XCTAssertTrue(ChatParameters.supported("qwen4-35b-a3b", "top_k"))
        for id in ["aistudio/gemini-4-carbon", "aistudio/gemini-4-neon", "aistudio/gemini-helium"] {
            XCTAssertTrue(ChatParameters.allSpecs(for: id, onPhone: false).isEmpty)
            XCTAssertTrue(ChatConfig.selectable(id))
        }
        XCTAssertFalse(ChatConfig.selectable("aistudio/gemini-3.5-flash-lite"))
        XCTAssertFalse(ChatConfig.selectable("aistudio/gemini-4-argon"))
        XCTAssertEqual(ChatParameters.omniDurations(ChatParameters.omni12, task: "extend"), Array(3...10))
        XCTAssertTrue(ChatParameters.allSpecs(for: "phone/model.gguf", onPhone: true).contains { $0.key == "max_tokens" })

        var settings = ServerSettings()
        settings.modelConfigs["qwen4-35b-a3b"] = ["max_tokens": 512]
        XCTAssertEqual(ChatParameters.number(ChatConfig.config(model: "qwen4-35b-a3b", settings: settings,
                                                               overrides: [:])["max_tokens"]), -1,
                       "сохранённый в прежних версиях предел больше не уходит серверу")
        settings.modelConfigs["phone/model.gguf"] = ["max_tokens": 512]
        XCTAssertEqual(ChatParameters.number(ChatConfig.config(model: "phone/model.gguf", settings: settings,
                                                               overrides: [:])["max_tokens"]), 512)
    }

    /// Как `configFor` на сайте: значения карточки Qwen4 для режима с рассуждениями и без них.
    func testQwen4UsesModelCardValuesForEachMode() {
        let qwen = "qwen4-35b-a3b"
        let thinking = ChatConfig.config(model: qwen, settings: ServerSettings(), overrides: [:])
        XCTAssertEqual(ChatParameters.number(thinking["temperature"]), 1)
        XCTAssertEqual(ChatParameters.number(thinking["top_k"]), 20)
        XCTAssertEqual(ChatParameters.number(thinking["repeat_penalty"]), 1, "без штрафа за повторы, как в карточке")
        XCTAssertEqual(ChatParameters.number(thinking["presence_penalty"]), 0)
        var settings = ServerSettings()
        settings.modelConfigs[qwen] = ["thinking": false]
        let instruct = ChatConfig.config(model: qwen, settings: settings, overrides: [:])
        XCTAssertEqual(ChatParameters.number(instruct["top_p"]), 0.8)
        XCTAssertEqual(ChatParameters.number(instruct["presence_penalty"]), 1.5)
        settings.modelConfigs[qwen] = ["thinking": false, "temperature": 0.4]
        XCTAssertEqual(ChatParameters.number(ChatConfig.config(model: qwen, settings: settings, overrides: [:])["temperature"]), 0.4,
                       "сохранённое вручную важнее профиля")
    }

    func testRevealStopsAtWordEnd() {
        let text = "Привет, как дела у тебя"
        XCTAssertEqual(AppModel.wordEnd(text, from: 3, total: text.count), 7, "до пробела после «Привет,»")
        XCTAssertEqual(AppModel.wordEnd(text, from: 7, total: text.count), 7, "уже на границе слова")
        let tail = "Привет мир"
        XCTAssertEqual(AppModel.wordEnd(tail, from: 8, total: tail.count), 10, "недописанное слово — до конца полученного")
        let long = String(repeating: "a", count: 40) + " b"
        XCTAssertEqual(AppModel.wordEnd(long, from: 2, total: long.count), 2, "длинное «слово» не ждём")
        XCTAssertEqual(AppModel.wordEnd(text, from: 0, total: text.count), 0)
    }

    func testStreamPaceSpendsBacklogEvenly() {
        XCTAssertEqual(AppModel.streamPace(backlog: 0, closing: false), 0, "нечего выводить — стоим")
        XCTAssertEqual(AppModel.streamPace(backlog: 10, closing: false), 40, "малый запас — не медленнее 40 знаков/с")
        XCTAssertEqual(AppModel.streamPace(backlog: 120, closing: false), 100, accuracy: 0.001, "запас — за 1,2 с")
        XCTAssertGreaterThan(AppModel.streamPace(backlog: 120, closing: true),
                             AppModel.streamPace(backlog: 120, closing: false), "после конца ответа — быстрее")
        XCTAssertEqual(AppModel.streamPace(backlog: 100_000, closing: true), 1500, "предел темпа")
    }

    func testChatCostLikeSite() {
        XCTAssertEqual(ChatCost.money(0), "$0")
        XCTAssertEqual(ChatCost.money(0.000607), "$0,000607", "меньше доллара — три значащие цифры")
        XCTAssertEqual(ChatCost.money(0.0213), "$0,0213")
        XCTAssertEqual(ChatCost.money(1.5), "$1,50")
        XCTAssertEqual(ChatCost.compact(9_999).filter(\.isNumber), "9999")
        XCTAssertEqual(ChatCost.compact(125_500), "125,5 тыс.")
        XCTAssertEqual(ChatCost.compact(999_950), "1 млн")
        XCTAssertEqual(ChatCost.tokensWord(21), "21 токен")
        XCTAssertEqual(ChatCost.tokensWord(3), "3 токена")
        XCTAssertEqual(ChatCost.tokensWord(11), "11 токенов")

        let cost = ChatCost(json: ChatCostSheet.sample)
        XCTAssertEqual(cost.models.map(\.model), ["claude/claude-opus-5-5", "claude/claude-haiku-5-5"])
        XCTAssertEqual(cost.models.first?.requests, 1)
        XCTAssertEqual(cost.lines.first?.part, .output, "дорогие части выше")
        XCTAssertFalse(cost.lines.contains { $0.part == .cacheWrite1h }, "части без трат не показываются")
        XCTAssertEqual(ChatCost.tokenTotal(cost.tokens), 8_420 + 3_115 + 61_200 + 9_400)
        XCTAssertEqual(ChatCost.modelTitle(opus, profiles: [:]), "Claude Opus 5.5")
        XCTAssertEqual(ChatCost.modelTitle("groq/openai/gpt-oss-120b", profiles: [:]), "GPT OSS 120B · Groq API")
    }
}
