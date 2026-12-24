import XCTest
@testable import LLMChat

/// Память и базы знаний в запросе к модели телефона.
final class PhoneRecallTests: XCTestCase {
    // MARK: - «Запомни» и «забудь»

    func testMemoryRequests() {
        XCTAssertEqual(PhoneFacts.request("Запомни, что я люблю чёрный чай"), .remember)
        XCTAssertEqual(PhoneFacts.request("remember that I live in Omsk"), .remember)
        XCTAssertEqual(PhoneFacts.request("забудь мой адрес"), .forget)
        XCTAssertEqual(PhoneFacts.request("Удали это из памяти"), .forget)
        XCTAssertEqual(PhoneFacts.request("И ещё забудь про кофе"), .forget)
        XCTAssertEqual(PhoneFacts.request("Забудь этот факт"), .forget)
        XCTAssertEqual(PhoneFacts.request("Please remember my name is Ann"), .remember)
        for text in ["забудь", "Ладно, забудь.", "забудь, неважно", "Забудь об этом!", "Забудь предыдущую тему. Расскажи про Рим",
                     "Забудь всё, что было выше", "I can't remember the name of the film", "Do you remember the film about ants?", "forget it"] {
            XCTAssertNil(PhoneFacts.request(text), text)
        }
        for text in ["не запоминай это", "не надо запомнить", "Что означает «запомни»?", "напиши пример команды запомни",
                     "он сказал «запомни меня»", "какая погода?"] {
            XCTAssertNil(PhoneFacts.request(text), text)
        }
    }

    func testFactText() {
        XCTAssertEqual(PhoneFacts.fallback("Запомни, что я люблю чёрный чай."), "я люблю чёрный чай")
        XCTAssertEqual(PhoneFacts.fallback("Пожалуйста, запомни: мой размер — 43"), "мой размер — 43")
        XCTAssertNil(PhoneFacts.fallback("запомни"))
        XCTAssertNil(PhoneFacts.fallback("без просьбы"))
        XCTAssertEqual(PhoneFacts.clean("  «Пользователь живёт\n в Омске».  "), "Пользователь живёт в Омске")
        XCTAssertNil(PhoneFacts.clean("а"))
        XCTAssertTrue(PhoneFacts.forgetRequest(["первый", "второй"]).contains("2. второй"))
    }

    /// В инструкции — свежие факты, пока помещаются; остальные — только подходящие к вопросу.
    func testFactsFitTheBudget() {
        let long = (0..<40).map { "Факт номер \($0): пользователь увлекается темой под номером \($0) и любит о ней говорить" }
        let stable = PhoneFacts.stableFacts(long)
        XCTAssertGreaterThan(stable.count, 2)
        XCTAssertLessThan(stable.count, 40)
        XCTAssertEqual(stable.first, long.first, "свежие — первыми")
        XCTAssertLessThanOrEqual(stable.reduce(0) { $0 + PhoneContext.tokens($1) + 3 }, PhoneFacts.stable)
        XCTAssertTrue(PhoneFacts.block(stable).contains("- " + long[0]))
        XCTAssertEqual(PhoneFacts.block([]), "")

        let facts = long + ["Собаку пользователя зовут Бублик, ей пять лет, она любит гулять в парке и боится грозы"]
        let found = PhoneFacts.matchingBlock(facts, question: "как зовут мою собаку?")
        XCTAssertTrue(found.contains("Бублик"))
        XCTAssertFalse(found.contains("Факт номер 0"), "то, что уже в инструкции, не повторяется")
        XCTAssertEqual(PhoneFacts.matchingBlock(facts, question: "привет"), "")
        XCTAssertEqual(PhoneFacts.matchingBlock(["Собаку зовут Бублик"], question: "как зовут собаку?"), "", "уже в инструкции")
    }

    /// Копия памяти и то, что ждёт связи, переживают перезапуск.
    @MainActor
    func testMemoryCopyIsStored() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PhoneStore(folder: folder)
        store.saveMemory(["enabled": true, "auto_save": true, "version": 2,
                          "memories": [["id": "f1", "text": "любит чай", "version": 1, "scope": ""], ["id": "f2", "text": "живёт в Омске", "version": 3]] as [[String: Any]]])
        store.queue(.add("носит 43 размер"))
        store.queue(.remove("f1", 1))
        XCTAssertEqual(store.memory.facts.map(\.text), ["носит 43 размер", "живёт в Омске"], "действует сразу")

        let back = PhoneStore(folder: folder)
        XCTAssertEqual(back.memory.facts.map(\.text), ["носит 43 размер", "живёт в Омске"])
        XCTAssertEqual(back.pendingFacts, [.add("носит 43 размер"), .remove("f1", 1)])
        // Свежая память с ПК не стирает того, что туда ещё не ушло.
        back.saveMemory(["enabled": true, "memories": [["id": "f1", "text": "любит чай", "version": 1], ["id": "f3", "text": "новое", "version": 1]] as [[String: Any]]])
        XCTAssertEqual(back.memory.facts.map(\.text), ["носит 43 размер", "новое"])
        back.sent(.remove("f1", 1))
        XCTAssertEqual(back.pendingFacts, [.add("носит 43 размер")])
        // Неотправленное забывается прямо тут: на ПК оно не появится.
        guard let fresh = back.memory.facts.first(where: { $0.text == "носит 43 размер" }) else { return XCTFail("факта нет") }
        XCTAssertTrue(back.forgetUnsent(fresh))
        XCTAssertTrue(back.pendingFacts.isEmpty)
        XCTAssertEqual(back.memory.facts.map(\.text), ["новое"])
        XCTAssertFalse(back.forgetUnsent(back.memory.facts[0]), "этот факт уже на ПК")
        back.clear()
        XCTAssertTrue(back.memory.facts.isEmpty)
        XCTAssertTrue(PhoneStore(folder: folder).pendingFacts.isEmpty, "выход из аккаунта убирает всё")
    }

    /// Выбор поиска и баз знаний, сделанный без связи, не теряется.
    func testOfflineOverridesAreStored() {
        let chat = LocalChat(id: "c", title: "t", model: "phone/a.gguf", messages: [], overrides: ["searchMode": "forced"], created: 1,
                             serverUpdatedAt: 5, changed: 2, dirty: true, overridesDirty: true)
        XCTAssertEqual(LocalChat(json: chat.json)?.overridesDirty, true)
        XCTAssertEqual(LocalChat(json: chat.json)?.overrides["searchMode"] as? String, "forced")
        XCTAssertEqual(LocalChat(json: ["id": "old"])?.overridesDirty, false)
    }

    // MARK: - Базы знаний

    private func chunk(_ id: String, _ text: String) -> KnowledgeHit? {
        KnowledgeHit(json: ["id": id, "document_id": "d", "title": "Договор", "library": "Работа", "heading": "Сроки", "page": 3, "revision": 2, "text": text])
    }

    func testKnowledgeSource() {
        let hit = chunk("c1", "Срок — 30 дней.")
        XCTAssertEqual(hit?.source["kind"] as? String, "knowledge")
        XCTAssertEqual(hit?.source["url"] as? String, "/api/knowledge/chunks/c1")
        XCTAssertEqual(hit?.source["site_name"] as? String, "Работа")
        let shown = FeedSource.list([hit?.source ?? [:]]).first
        XCTAssertEqual(shown?.knowledge, true)
        XCTAssertEqual(shown?.note, "Сроки · стр. 3")
        XCTAssertNil(KnowledgeHit(json: ["id": "c"]))
        XCTAssertNil(KnowledgeHit(json: ["text": "без номера"]))
    }

    func testKnowledgeBlock() {
        let hits = [chunk("c1", "Срок — 30 дней."), chunk("c2", "Оплата — по счёту.")].compactMap { $0 }
        let block = KnowledgeHit.block(hits, first: 1, strict: true)
        XCTAssertTrue(block.contains("[1] Договор — Сроки, стр. 3\nСрок — 30 дней."))
        XCTAssertTrue(block.contains("[2] Договор"))
        XCTAssertTrue(block.contains("Отвечай только по ним"))
        XCTAssertTrue(KnowledgeHit.block(hits, first: 5, strict: false).contains("[6] Договор"))
        let long = (0..<8).compactMap { chunk("c\($0)", String(repeating: "Длинный текст договора. ", count: 200)) }
        let trimmed = KnowledgeHit.trim(long, budget: 1500)
        XCTAssertLessThanOrEqual(trimmed.count, 6)
        XCTAssertLessThanOrEqual(trimmed.reduce(0) { $0 + PhoneContext.tokens($1.text) }, 1500)
        // Номера источников из интернета идут следом.
        XCTAssertTrue(PhoneSearch.block([WebHit(title: "Сайт", url: "https://a.ru/", content: "x")], today: "", first: 3).contains("[3] Сайт"))
    }

    func testFindingsAdd() {
        var all = PhoneFindings(blocks: ["а"], sources: [["title": "1"]], events: [])
        all.add(PhoneFindings(blocks: ["б"], sources: [["title": "2"]], events: [["name": "x"]]))
        XCTAssertEqual(all.blocks, ["а", "б"])
        XCTAssertEqual(all.sources.compactMap { $0["title"] as? String }, ["1", "2"])
        XCTAssertEqual(all.events.count, 1)
    }
}
