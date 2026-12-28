import XCTest
@testable import LLMChat

/// Сжатие переписки с моделью телефона: что сжимать, на какие куски делить, как вставить в запрос.
final class PhoneContextTests: XCTestCase {
    private func message(_ role: String, _ text: String, _ id: String) -> [String: Any] {
        ["id": id, "role": role, "content": text]
    }

    private func dialog(_ count: Int, words: Int = 30) -> [[String: Any]] {
        (0..<count).map { index in
            message(index % 2 == 0 ? "user" : "assistant", Array(repeating: "слово\(index)", count: words).joined(separator: " "), "m\(index)")
        }
    }

    func testDamagedImageDoesNotHideTheOtherImages() {
        let art: [String: Any] = ["id": "one", "status": "done", "prompt": "sky"]
        let mixed: [Any] = [NSNull(), art, "bad", ["status": "done"]]
        XCTAssertEqual(FeedArt.list(mixed).map(\.id), ["one"])
        XCTAssertEqual(PhoneContext.text(["generated_images": mixed]), PhoneContext.text(["generated_images": [art]]))
        XCTAssertEqual(PhoneContext.text(["content": "ok", "generated_images": art]), "ok")
    }

    func testTokenEstimate() {
        XCTAssertEqual(PhoneContext.tokens(""), 1)
        XCTAssertEqual(PhoneContext.tokens(String(repeating: "а", count: 17)), 10)
        XCTAssertEqual(PhoneContext.tokens(String(repeating: "a", count: 37)), 10)
    }

    func testBudgets() {
        XCTAssertEqual(PhoneBudget.reserve(capacity: 4096, maxTokens: -1), 1024)
        XCTAssertEqual(PhoneBudget.reserve(capacity: 32_768, maxTokens: -1), 2048, "у большого окна четверть — лишнее")
        XCTAssertEqual(PhoneBudget.reserve(capacity: 8192, maxTokens: 512), 512)
        XCTAssertEqual(PhoneBudget.reserve(capacity: 8192, maxTokens: 100_000), 4096)
        XCTAssertEqual(PhoneBudget.threshold(capacity: 16_384, maxTokens: -1), 13_927, "85%")
        XCTAssertEqual(PhoneBudget.threshold(capacity: 4096, maxTokens: -1), 3072, "ответу нужно место")
        XCTAssertLessThan(PhoneBudget.early(capacity: 4096, maxTokens: -1), PhoneBudget.threshold(capacity: 4096, maxTokens: -1))
    }

    func testCutKeepsTheLastTwoQuestions() {
        let roles = (0..<10).map { $0 % 2 == 0 ? "user" : "assistant" }
        // Окно 4000: остаток — около трети (1360), то есть последние сообщения по 300.
        XCTAssertEqual(PhoneContext.cut(roles: roles, sizes: Array(repeating: 300, count: 10), capacity: 4000, extra: 0), 6)
        XCTAssertEqual(PhoneContext.cut(roles: roles, sizes: Array(repeating: 50, count: 10), capacity: 4000, extra: 0), 2, "много не сжимаем")
        XCTAssertEqual(PhoneContext.cut(roles: roles, sizes: Array(repeating: 50, count: 10), capacity: 4000, extra: 0, force: true), 6,
                       "по просьбе — всё, кроме двух последних вопросов")
        // Последний вопрос огромный: остаётся только он.
        var sizes = Array(repeating: 300, count: 10)
        sizes[6] = 3000
        XCTAssertEqual(PhoneContext.cut(roles: roles, sizes: sizes, capacity: 4000, extra: 0), 8)
        XCTAssertNil(PhoneContext.cut(roles: Array(roles.prefix(3)), sizes: [1, 1, 1], capacity: 4000, extra: 0))
        XCTAssertNil(PhoneContext.cut(roles: ["user", "assistant", "assistant", "assistant"], sizes: [1, 1, 1, 1], capacity: 4000, extra: 0))
    }

    func testChunksHoldWholeMessagesAndSplitLongOnes() {
        let messages = dialog(6)
        let chunks = PhoneContext.chunks(messages[...], budget: 400)
        XCTAssertGreaterThan(chunks.count, 1)
        for chunk in chunks { XCTAssertLessThanOrEqual(PhoneContext.tokens(chunk.input), 400) }
        let joined = chunks.map(\.input).joined(separator: "\n")
        for index in 0..<6 { XCTAssertTrue(joined.contains("слово\(index)"), "сообщение \(index) на месте") }
        XCTAssertTrue(chunks[0].input.hasPrefix("Пользователь: слово0"))
        XCTAssertEqual(chunks[0].user.first?.id, "m0")
        // Тот же текст — тот же отпечаток: готовая выжимка не пишется второй раз.
        XCTAssertEqual(PhoneContext.chunks(messages.prefix(4), budget: 400)[0].hash, chunks[0].hash)

        let long = [message("user", Array(repeating: "очень длинное сообщение", count: 300).joined(separator: " "), "m0")]
        let parts = PhoneContext.chunks(long[...], budget: 500)
        XCTAssertGreaterThan(parts.count, 3)
        for part in parts { XCTAssertLessThanOrEqual(PhoneContext.tokens(part.input), 520) }
    }

    func testSplitKeepsEveryCharacter() {
        let text = (0..<400).map { "слово\($0)" }.joined(separator: " ")
        let pieces = PhoneContext.split(text, budget: 100)
        XCTAssertEqual(pieces.joined(), text)
        XCTAssertTrue(pieces.dropLast().allSatisfy { $0.hasSuffix(" ") }, "граница — по словам")
        XCTAssertEqual(PhoneContext.split("коротко", budget: 100), ["коротко"])
        XCTAssertEqual(PhoneContext.split("", budget: 100), [])
    }

    func testSummaryIsValidOnlyForTheSameStart() {
        var messages = dialog(6)
        let summary = PhoneSummary(ids: ["m0", "m1", "m2", "m3"], hash: PhoneContext.fingerprint(messages.prefix(4)), blocks: [], time: 0)
        XCTAssertTrue(PhoneContext.isValid(summary, for: messages))
        XCTAssertTrue(PhoneContext.isValid(summary, for: messages + dialog(2)), "новые сообщения не мешают")
        XCTAssertFalse(PhoneContext.isValid(summary, for: Array(messages.prefix(3))), "начало короче")
        messages[2]["content"] = "поправили вопрос"
        XCTAssertFalse(PhoneContext.isValid(summary, for: messages), "правка делает выжимку негодной")
    }

    func testQuotesKeepTheUsersWords() {
        let chunk = PhoneContext.Chunk(input: "", user: [
            PhoneSummary.Quote(id: "m0", text: "Привет!\nБюджет должен быть до 12 000 ₽\nвыбираем синий"),
            PhoneSummary.Quote(id: "m2", text: "и ещё: не забудь"),
        ])
        XCTAssertEqual(PhoneContext.quotes(chunk).map(\.text), ["Бюджет должен быть до 12 000 ₽", "выбираем синий"])
        XCTAssertTrue(PhoneContext.isExplicit("Это ВАЖНО"))
        XCTAssertFalse(PhoneContext.isExplicit("неважно"))
    }

    func testCleanSummary() {
        XCTAssertEqual(PhoneContext.clean("<think>план</think>\nВыжимка: решили взять синий рюкзак.", cutOff: false), "решили взять синий рюкзак.")
        XCTAssertEqual(PhoneContext.clean("```\nРешили взять синий.\n```", cutOff: false), "Решили взять синий.")
        XCTAssertEqual(PhoneContext.clean("Первое предложение целиком. Второе обрыва", cutOff: true), "Первое предложение целиком.")
        XCTAssertNil(PhoneContext.clean("Без единой точки и обрыв", cutOff: true))
        XCTAssertNil(PhoneContext.clean("", cutOff: false))
    }

    func testHeadPrefersNewBlocks() {
        let blocks = (0..<20).map { index in
            PhoneSummary.Block(hash: "\(index)", text: "Блок \(index). " + String(repeating: "текст ", count: 60),
                               quotes: [PhoneSummary.Quote(id: "m\(index)", text: "нужно \(index)")])
        }
        let summary = PhoneSummary(ids: ["m0"], hash: "", blocks: blocks, time: 0)
        let head = PhoneContext.head(summary, capacity: 4096)
        XCTAssertTrue(head.contains("Блок 19."), "новое главнее")
        XCTAssertFalse(head.contains("Блок 0."), "самое старое не поместилось")
        XCTAssertLessThan(PhoneContext.tokens(head), 4096 * 30 / 100)
        XCTAssertTrue(head.contains("- нужно 19"))
        let whole = PhoneContext.head(summary, capacity: 200_000)
        XCTAssertTrue(whole.contains("Блок 0."))
        guard let first = whole.range(of: "Блок 0."), let last = whole.range(of: "Блок 19.") else { return XCTFail("нет блоков") }
        XCTAssertLessThan(first.lowerBound, last.lowerBound, "в запросе — по порядку разговора")
    }

    func testRecallFindsMatchingMessages() {
        let messages = [message("user", "Какой рюкзак взять в поход на Алтай?", "m0"),
                        message("assistant", "Для Алтая подойдёт рюкзак Deuter Aircontact на 45 литров.", "m1"),
                        message("user", "Спасибо", "m2"), message("assistant", "Пожалуйста", "m3")]
        let recall = PhoneContext.recall(messages[...], question: "какой рюкзак Deuter ты советовал для Алтая", capacity: 8192)
        XCTAssertTrue(recall?.contains("Deuter Aircontact") == true)
        XCTAssertFalse(recall?.contains("Пожалуйста") == true)
        XCTAssertNil(PhoneContext.recall(messages[...], question: "а погода?", capacity: 8192))
        XCTAssertEqual(PhoneContext.terms("Как выбрать рюкзак Deuter и рюкзак?"), ["выбрать", "рюкзак", "deuter"])
        // Файлы и страницы бывают с разложенными «й» и «ё».
        let apart = [message("user", "Районный тёплый договор".decomposedStringWithCanonicalMapping, "m0")]
        XCTAssertNotNil(PhoneContext.recall(apart[...], question: "районный договор", capacity: 8192))
    }

    /// Сведения идут вместе с вопросом, а начало запроса не меняется.
    func testQuestionWithBlocks() {
        XCTAssertEqual(AppModel.phoneQuestion("Сколько?", blocks: []), "Сколько?")
        XCTAssertEqual(AppModel.phoneQuestion("Сколько?", blocks: ["Найдено: 5", ""]), "Найдено: 5\n\nВопрос:\nСколько?")
    }

    /// Выжимка хранится в копии сессии на телефоне и переживает перезапуск.
    func testSummaryIsStoredWithTheChat() {
        let summary = PhoneSummary(ids: ["m0"], hash: "h", blocks: [PhoneSummary.Block(hash: "b", text: "текст", quotes: [PhoneSummary.Quote(id: "m0", text: "нужно")])], time: 5)
        let chat = LocalChat(id: "c", title: "t", model: "phone/a.gguf", messages: [], overrides: [:], created: 1, serverUpdatedAt: 0,
                             changed: 2, dirty: true, digest: summary, autoCompact: false)
        let back = LocalChat(json: chat.json)
        XCTAssertEqual(back?.digest, summary)
        XCTAssertEqual(back?.autoCompact, false)
        XCTAssertTrue(summary.text.contains("«нужно»"))
        XCTAssertNil(LocalChat(json: ["id": "old"])?.digest)
        XCTAssertEqual(LocalChat(json: ["id": "old"])?.autoCompact, true)
    }

    func testServerContext() {
        let info = CompactInfo(json: ["auto_compact": false, "covered_count": 4, "message_count": 9, "version": 3,
                                      "compression": ["text": "выжимка"] as [String: Any]])
        XCTAssertFalse(info.auto)
        XCTAssertEqual(info.covered, 4)
        XCTAssertEqual(info.total, 9)
        XCTAssertEqual(info.version, 3)
        XCTAssertEqual(info.text, "выжимка")
        XCTAssertEqual(CompactInfo(json: [:]), CompactInfo())
    }
}
