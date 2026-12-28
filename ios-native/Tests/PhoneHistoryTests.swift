import XCTest
@testable import LLMChat

/// История сессии с моделью телефона: варианты, ветки, удаление, название, «Инкогнито».
final class PhoneHistoryTests: XCTestCase {
    private func dialog() -> [[String: Any]] {
        [["id": "u1", "role": "user", "content": "вопрос 1"], ["id": "a1", "role": "assistant", "content": "ответ 1", "model": "phone/m.gguf"],
         ["id": "u2", "role": "user", "content": "вопрос 2"], ["id": "a2", "role": "assistant", "content": "ответ 2"]]
    }

    /// Новый вариант — как `apply_assistant_variant` сервера: прежний ответ первым, показан новый.
    func testVariantKeepsThePreviousAnswer() {
        let old: [String: Any] = ["id": "a1", "role": "assistant", "content": "старый", "reasoning": "думал", "model": "m", "timestamp": 5,
                                  "suggestions": ["ещё?"], "nano_turn": "x"]
        let variant: [String: Any] = ["content": "новый", "reasoning": "", "model": "phone/m.gguf", "sources": [Any](), "metrics": ["tokens": 3],
                                      "created_at": 9]
        let message = PhoneHistory.add(variant: variant, to: old, now: 9)
        let variants = message["variants"] as? [[String: Any]]
        XCTAssertEqual(variants?.count, 2)
        XCTAssertEqual(variants?[0]["content"] as? String, "старый")
        XCTAssertEqual(variants?[0]["created_at"] as? Int, 5)
        XCTAssertEqual(message["current_variant_index"] as? Int, 1)
        XCTAssertEqual(message["content"] as? String, "новый")
        XCTAssertEqual(message["model"] as? String, "phone/m.gguf")
        XCTAssertEqual((message["suggestions"] as? [Any])?.count, 0)
        XCTAssertNil(message["nano_turn"])
        XCTAssertEqual(message["id"] as? String, "a1")

        let third = PhoneHistory.add(variant: ["content": "третий"], to: message, now: 10)
        XCTAssertEqual((third["variants"] as? [Any])?.count, 3)
        let first = PhoneHistory.select(0, in: third)
        XCTAssertEqual(first?["content"] as? String, "старый")
        XCTAssertEqual(first?["reasoning"] as? String, "думал")
        XCTAssertEqual(first?["timestamp"] as? Int, 5)
        XCTAssertEqual(first?["current_variant_index"] as? Int, 0)
        XCTAssertNil(PhoneHistory.select(7, in: third))
        XCTAssertNil(PhoneHistory.select(0, in: ["id": "a"]))
        XCTAssertEqual(ChatMessage(json: third).variantCount, 3)
    }

    func testContinuedAnswer() {
        let plain = PhoneHistory.update(["id": "a", "content": "нача"], content: "начало и конец", metrics: ["tokens": 9])
        XCTAssertEqual(plain["content"] as? String, "начало и конец")
        XCTAssertNil(plain["variants"])
        let message: [String: Any] = ["content": "б", "variants": [["content": "а"], ["content": "б"]] as [[String: Any]], "current_variant_index": 1]
        let changed = PhoneHistory.update(message, content: "бв", metrics: [:])
        XCTAssertEqual((changed["variants"] as? [[String: Any]])?.map { $0["content"] as? String }, ["а", "бв"])
        XCTAssertTrue(ChatMessage(json: ["id": "a", "role": "assistant", "content": "x", "metrics": ["stopped_by_limit": true]]).truncated)
        XCTAssertFalse(ChatMessage(json: ["id": "a", "role": "assistant", "content": "x"]).truncated)
    }

    func testDeleteMessage() {
        var messages = dialog()
        messages[3]["suggestions"] = ["ещё?"]
        messages[3]["variants"] = [["content": "ответ 2", "suggestions": ["а"]]] as [[String: Any]]
        let left = PhoneHistory.delete("u2", from: messages)
        XCTAssertEqual(left?.map { $0["id"] as? String }, ["u1", "a1", "a2"])
        XCTAssertNil(left?[2]["suggestions"])
        XCTAssertNil((left?[2]["variants"] as? [[String: Any]])?[0]["suggestions"])
        XCTAssertNil(PhoneHistory.delete("нет", from: messages))
        // Сообщения без id: номера не съезжают.
        let nameless: [[String: Any]] = [["role": "user", "content": "а"], ["role": "assistant", "content": "б"], ["role": "user", "content": "в"]]
        XCTAssertEqual(PhoneHistory.delete("msg-1", from: nameless)?.map { $0["id"] as? String }, ["msg-0", "msg-2"])
    }

    func testBranches() {
        let messages = dialog()
        guard let made = PhoneHistory.fork(PhoneHistory.Tree(), messages: messages, at: "u2", now: 1) else { return XCTFail("ветка не сделана") }
        XCTAssertEqual(made.messages.map { $0["id"] as? String }, ["u1", "a1", "u2"])
        XCTAssertEqual(made.tree.branches.count, 2)
        XCTAssertEqual(made.tree.branches[0]["name"] as? String, "Основная")
        XCTAssertEqual((made.tree.branches[0]["messages"] as? [Any])?.count, 4, "прежняя ветка цела")
        XCTAssertEqual(made.tree.branches[1]["parent_id"] as? String, "main")
        XCTAssertEqual(made.tree.branches[1]["fork_message_id"] as? String, "u2")
        XCTAssertEqual(made.tree.active, made.tree.branches[1]["id"] as? String)

        var edited = made.messages
        edited[2]["content"] = "исправленный вопрос"
        guard let back = PhoneHistory.open("main", in: made.tree, messages: edited, now: 2) else { return XCTFail("ветка не открылась") }
        XCTAssertEqual(back.messages.count, 4)
        XCTAssertEqual(((back.tree.branches[1]["messages"] as? [[String: Any]])?[2]["content"]) as? String, "исправленный вопрос")
        XCTAssertNil(PhoneHistory.open("нет", in: made.tree, messages: edited, now: 2))

        guard let left = PhoneHistory.remove(made.tree.active, from: made.tree, messages: edited, now: 3) else { return XCTFail("ветка не удалена") }
        XCTAssertEqual(left.tree.active, "main", "вместо удалённой открыт родитель")
        XCTAssertEqual(left.messages.count, 4)
        XCTAssertNil(PhoneHistory.remove("main", from: left.tree, messages: left.messages, now: 4), "последнюю убрать нельзя")
        XCTAssertNil(PhoneHistory.fork(PhoneHistory.Tree(), messages: messages, at: "нет", now: 1))
    }

    /// Ветки, сделанные без ПК, переживают перезапуск.
    func testTreeIsStored() {
        let made = PhoneHistory.fork(PhoneHistory.Tree(), messages: dialog(), at: "u2", now: 1)
        let chat = LocalChat(id: "c", title: "t", model: "phone/m.gguf", messages: made?.messages ?? [], overrides: [:], created: 1,
                             serverUpdatedAt: 0, changed: 2, dirty: true, tree: made?.tree)
        let back = LocalChat(json: chat.json)
        XCTAssertEqual(back?.tree, made?.tree)
        XCTAssertEqual(LocalChat(json: ["id": "old"])?.tree, PhoneHistory.Tree())
    }

    func testTitle() {
        XCTAssertEqual(PhoneTitle.clean("Название: «Рюкзак для похода».\n"), "Рюкзак для похода")
        XCTAssertEqual(PhoneTitle.clean("<think>план</think>Выбор рюкзака"), "Выбор рюкзака")
        for bad in ["", "две\nстроки", "ссылка https://a.ru", "{\"a\":1}", "...", String(repeating: "а", count: 80)] {
            XCTAssertNil(PhoneTitle.clean(bad), bad)
        }
        XCTAssertTrue(PhoneTitle.isReady(Array(dialog().prefix(2))))
        XCTAssertFalse(PhoneTitle.isReady(dialog()), "называем только после первого ответа")
        XCTAssertFalse(PhoneTitle.isReady([["id": "u", "role": "user", "content": "а"], ["id": "a", "role": "assistant", "content": "б", "metrics": ["stopped": true]]]))
        XCTAssertFalse(PhoneTitle.isReady([]))
    }

    func testReasoningLimit() {
        XCTAssertEqual(PhoneSampling(config: [:]).reasoningLimit, -1)
        XCTAssertEqual(PhoneSampling(config: ["phone_reasoning": 512]).reasoningLimit, 512)
        XCTAssertEqual(PhoneSampling(config: ["phone_reasoning": 0]).reasoningLimit, -1)
        XCTAssertEqual(PhoneChatFormat.closeThinking(gemma: true), "<channel|>")
        XCTAssertTrue(PhoneChatFormat.closeThinking(gemma: false).contains("</think>"))
    }

    private func local(_ id: String, _ messages: [[String: Any]], dirty: Bool) -> LocalChat {
        LocalChat(id: id, title: "t", model: "phone/m.gguf", messages: messages, overrides: ["searchMode": "forced"], created: 1,
                  serverUpdatedAt: 1, changed: 2, dirty: dirty)
    }

    /// Сессию удалили посреди ответа: записать его уже некуда.
    @MainActor
    func testDeletedSessionIsForgotten() {
        let app = AppModel(preview: .phoneChat)
        app.store.put(local("c", dialog(), dirty: true))
        app.rawChats["c"] = AppModel.RawChat(messages: dialog(), updatedAt: 1)
        app.phoneRuns.insert("c")
        app.dropPhoneSession("c")
        XCTAssertNil(app.store.chats["c"]?.id)
        XCTAssertNil(app.rawChats["c"]?.messages)
    }

    /// Пока модель телефона отвечает, правка с телефона главнее копии с ПК; выбор, сделанный без связи, — тоже.
    @MainActor
    func testServerCopyKeepsTheLocalEdit() async {
        let app = AppModel(preview: .phoneChat)
        var edited = dialog()
        edited[2]["content"] = "исправленный вопрос"
        var chat = local("c", edited, dirty: true)
        chat.overridesDirty = true
        app.store.put(chat)
        app.rawChats["c"] = AppModel.RawChat(messages: edited, updatedAt: 1)
        app.phoneRuns.insert("c")
        await app.apply(chat: ["id": "c", "messages": dialog(), "updatedAt": 2, "model_id": "phone/m.gguf", "overrides": [String: Any]()], to: "c")
        XCTAssertEqual(app.rawChats["c"]?.messages[2]["content"] as? String, "исправленный вопрос")
        XCTAssertEqual(app.chatMeta["c"]?.overrides["searchMode"] as? String, "forced")
    }

    /// «Инкогнито» модели телефона: ни в списке, ни на диске.
    @MainActor
    func testIncognitoStaysInMemory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PhoneStore(folder: folder)
        func chat(_ id: String) -> LocalChat {
            LocalChat(id: id, title: "t", model: "phone/m.gguf", messages: dialog(), overrides: [:], created: 1, serverUpdatedAt: 0, changed: 2, dirty: true)
        }
        store.put(chat("temp_phone_1"))
        store.put(chat("chat_1"))
        XCTAssertNotNil(store.chats["temp_phone_1"])
        XCTAssertEqual(store.summaries.map(\.id), ["chat_1"])
        XCTAssertEqual(store.dirty.map(\.id), ["chat_1"])
        XCTAssertEqual(PhoneStore(folder: folder).chats.keys.sorted(), ["chat_1"])
        XCTAssertFalse(PhoneService.keeps("temp_phone_1"), "память движка — тоже")
        XCTAssertFalse(PhoneService.keeps(PhoneService.compact))
        XCTAssertTrue(PhoneService.keeps("chat_1"))
    }

    /// Диск идёт в своей очереди: открытое заново хранилище видит последнее, поздняя запись не возвращает удалённое, а запись с тем
    /// же содержимым файл не трогает.
    @MainActor
    func testStoreWritesAsideInOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PhoneStore(folder: folder)
        func chat(_ id: String, _ title: String) -> LocalChat {
            LocalChat(id: id, title: title, model: "phone/m.gguf", messages: dialog(), overrides: [:], created: 1, serverUpdatedAt: 0, changed: 2, dirty: true)
        }
        for index in 1...30 {
            store.put(chat("a", "v\(index)"))
            store.put(chat("b", "v\(index)"))
        }
        store.remove("b")
        let next = PhoneStore(folder: folder)
        XCTAssertEqual(next.chats["a"]?.title, "v30")
        XCTAssertNil(next.chats["b"])

        let file = folder.appendingPathComponent("chats").appendingPathComponent(PhoneStore.fileName("a"))
        next.flush()
        try FileManager.default.removeItem(at: file)
        next.put(chat("a", "v30"), written: true)
        next.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        next.put(chat("a", "v31"))
        next.put(chat("c", "ещё пишется"))
        next.clear()
        next.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "после выхода на диске ничего не остаётся")
    }
}
