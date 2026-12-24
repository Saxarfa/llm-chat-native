import XCTest
@testable import LLMChat

/// Сессия телефона и ПК: по чему видно, что переписку менял кто-то ещё, и что остаётся в силе, пока снимок летит.
final class PhoneSyncTests: XCTestCase {
    private func dialog() -> [[String: Any]] {
        [["id": "u1", "role": "user", "content": "вопрос"], ["id": "a1", "role": "assistant", "content": "ответ"]]
    }

    private func local(_ messages: [[String: Any]], dirty: Bool, time: Double = 100) -> LocalChat {
        LocalChat(id: "c", title: "Сессия", model: "phone/m.gguf", messages: messages, overrides: [:], created: 1,
                  serverUpdatedAt: time, changed: 2, dirty: dirty)
    }

    func testStampSeesEveryChange() {
        let stamp = PhoneHistory.stamp(dialog())
        XCTAssertEqual(PhoneHistory.stamp(dialog()), stamp)
        var text = dialog()
        text[1]["content"] = "другой ответ"
        var variants = dialog()
        variants[1]["variants"] = [["content": "ответ"], ["content": "ещё"]] as [[String: Any]]
        variants[1]["current_variant_index"] = 1
        var file = dialog()
        file[0]["attachments"] = [["name": "a.txt", "dataUrl": "data:,x"]] as [[String: Any]]
        for changed in [text, variants, file, Array(dialog().prefix(1)), dialog() + [["id": "u2", "role": "user", "content": "ещё"]]] {
            XCTAssertNotEqual(PhoneHistory.stamp(changed), stamp)
        }
        // Служебные поля, которых не видно, на отпечаток не влияют.
        var extra = dialog()
        extra[1]["metrics"] = ["tokens": 5] as [String: Any]
        XCTAssertEqual(PhoneHistory.stamp(extra), stamp)
        XCTAssertEqual(PhoneHistory.stamp([]), PhoneHistory.stamp([]))
    }

    func testMarksAreStored() {
        var chat = local(dialog(), dirty: true)
        chat.synced = "a"
        chat.sent = "b"
        chat.serverBranch = "branch_x"
        let back = LocalChat(json: chat.json)
        XCTAssertEqual(back?.synced, "a")
        XCTAssertEqual(back?.sent, "b")
        XCTAssertEqual(back?.serverBranch, "branch_x")
        XCTAssertNil(LocalChat(json: ["id": "old"])?.synced)
    }

    /// Какой переписку знает ПК, запоминается, когда он её прислал, и не меняется от правок здесь.
    @MainActor
    func testKnownCopyIsRemembered() {
        let app = AppModel(preview: .chat)
        app.rawChats["c"] = AppModel.RawChat(messages: dialog(), updatedAt: 100)
        app.chatMeta["c"] = ChatMeta(overrides: [:], branch: "branch_x")
        app.persistPhone("c", dirty: false, model: "phone/m.gguf")
        let stamp = PhoneHistory.stamp(dialog())
        XCTAssertEqual(app.store.chats["c"]?.synced, stamp)
        XCTAssertEqual(app.store.chats["c"]?.serverBranch, "branch_x")

        app.rawChats["c"]?.messages.append(["id": "u2", "role": "user", "content": "ещё"])
        app.persistPhone("c", dirty: true)
        XCTAssertEqual(app.store.chats["c"]?.synced, stamp, "правка здесь не меняет того, что знает ПК")
        XCTAssertEqual(app.store.chats["c"]?.serverBranch, "branch_x")
        XCTAssertEqual(app.store.chats["c"]?.model, "phone/m.gguf")
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
    }

    /// Копии из прежних версий отпечатка не хранят: он берётся по переписке, пока её не правили.
    @MainActor
    func testOldCopyGetsItsMark() {
        let app = AppModel(preview: .chat)
        app.store.put(local(dialog(), dirty: false))
        app.rawChats["c"] = AppModel.RawChat(messages: dialog() + [["id": "u2", "role": "user", "content": "ещё"]], updatedAt: 100)
        app.persistPhone("c", dirty: true)
        XCTAssertEqual(app.store.chats["c"]?.synced, PhoneHistory.stamp(dialog()))
    }

    /// Ответ ПК, снятый раньше последней отправки, переписку не возвращает назад.
    @MainActor
    func testOlderCopyIsIgnored() async {
        let app = AppModel(preview: .chat)
        app.store.put(local(dialog(), dirty: false, time: 100))
        await app.apply(chat: ["id": "c", "messages": Array(dialog().prefix(1)), "updatedAt": 50, "model_id": "phone/m.gguf"], to: "c")
        XCTAssertEqual(app.rawChats["c"]?.messages.count, 2)
        await app.apply(chat: ["id": "c", "messages": Array(dialog().prefix(1)), "updatedAt": 150, "model_id": "phone/m.gguf"], to: "c")
        XCTAssertEqual(app.rawChats["c"]?.messages.count, 1, "более новая — принимается")
        await app.apply(chat: ["id": "другая", "messages": dialog(), "updatedAt": 200], to: "c")
        XCTAssertEqual(app.rawChats["c"]?.messages.count, 1, "чужая сессия — нет")
    }

    /// Пока модель отвечает, в записанной копии бывает недописанный ответ — лента берёт переписку из памяти.
    @MainActor
    func testRunningSessionIsNotReplaced() {
        let app = AppModel(preview: .phoneChat)
        app.store.put(local(dialog() + [["id": "x_partial", "role": "assistant", "content": "недописа"]], dirty: true))
        app.rawChats["c"] = AppModel.RawChat(messages: dialog(), updatedAt: 100)
        app.phoneRuns.insert("c")
        XCTAssertTrue(app.showLocal("c"))
        XCTAssertEqual(app.rawChats["c"]?.messages.count, 2)
        app.phoneRuns.remove("c")
        XCTAssertTrue(app.showLocal("c"))
        XCTAssertEqual(app.rawChats["c"]?.messages.count, 3, "ответа нет — показано записанное")
    }

    /// Недописанное в фоне: новый ответ — сообщением, «Ответить заново» — вариантом, «Продолжить» — тем же ответом.
    @MainActor
    func testPartialAnswerIsSaved() {
        let app = AppModel(preview: .phoneChat)
        func save(_ task: PhoneTask, _ messages: [[String: Any]]) -> [[String: Any]] {
            app.store.put(local(messages, dirty: false))
            app.rawChats["c"] = AppModel.RawChat(messages: messages, updatedAt: 100)
            app.phoneRuns = ["c"]
            app.phoneTasks = ["c": task]
            app.liveRaw["c"] = (text: "написанное", reasoning: "")
            app.savePartialAnswers()
            return app.store.chats["c"]?.messages ?? []
        }
        let asked = Array(dialog().prefix(1))
        XCTAssertEqual(save(.answer, asked).last?["content"] as? String, "написанное")
        XCTAssertEqual(save(.answer, dialog()).count, 2, "готовый ответ уже записан")
        let again = save(.again("a1"), dialog())
        XCTAssertEqual((again[1]["variants"] as? [Any])?.count, 2)
        XCTAssertEqual(again[1]["content"] as? String, "написанное")
        let more = save(.more("a1"), dialog())
        XCTAssertEqual(more.count, 2)
        XCTAssertEqual(more[1]["content"] as? String, "написанное")
        XCTAssertEqual(app.rawChats["c"]?.messages[1]["content"] as? String, "ответ", "в памяти ответ ещё пишется")
    }

    /// Только что отправленная сессия не пропадает, даже если список ПК собрался раньше.
    @MainActor
    func testFreshSessionSurvivesAnOldList() {
        let app = AppModel(preview: .chat)
        var fresh = local(dialog(), dirty: false)
        fresh.changed = Date().timeIntervalSince1970 * 1000
        app.store.seed([fresh])
        XCTAssertEqual(app.mergeLocal([]).map(\.id), ["c"])
        fresh.changed = 5
        app.store.seed([fresh])
        XCTAssertEqual(app.mergeLocal([]).map(\.id), [])
    }

    /// Закрытая часть ответа Nano Banana остаётся у своего варианта.
    func testNanoTurnStaysWithItsVariant() {
        let old: [String: Any] = ["id": "a", "role": "assistant", "content": "картинка", "nano_turn": "t1"]
        let made = PhoneHistory.add(variant: ["content": "текст"], to: old, now: 1)
        XCTAssertNil(made["nano_turn"])
        XCTAssertEqual(PhoneHistory.select(0, in: made)?["nano_turn"] as? String, "t1")
        XCTAssertNil(PhoneHistory.select(1, in: made)?["nano_turn"])
    }

    /// Сессии больше нет — её ответ прекращается.
    @MainActor
    func testClosedSessionStops() {
        let app = AppModel(preview: .phoneChat)
        XCTAssertTrue(app.stopping("c"), "ответа в ней нет")
        app.rawChats["c"] = AppModel.RawChat(messages: dialog(), updatedAt: 0)
        app.phoneRuns.insert("c")
        XCTAssertFalse(app.stopping("c"))
        app.stopRun("c")
        XCTAssertTrue(app.stopping("c"))
    }
}
