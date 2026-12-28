import XCTest
@testable import LLMChat

/// Отправка сессии телефона на ПК, ветки и «Стоп» — с сервером-заглушкой: что уходит, что остаётся на телефоне и что
/// происходит при отказах 401, 404 и 409.
@MainActor
final class PhonePushTests: XCTestCase {
    private typealias JSON = [String: Any]

    private func message(_ id: String, _ role: String, _ text: String) -> JSON { ["id": id, "role": role, "content": text] }
    private var dialog: [JSON] { [message("u1", "user", "вопрос"), message("a1", "assistant", "ответ")] }
    private func ids(_ list: Any?) -> [String] { ((list as? [JSON]) ?? []).compactMap { $0["id"] as? String } }

    /// Чат, каким его возвращает сервер.
    private func chat(_ messages: Any?, id: String = "c", time: Double, title: Any? = "Т", branch: String = "main",
                      branches: [JSON] = []) -> JSON {
        ["chat": ["id": id, "messages": messages ?? [JSON](), "updatedAt": time, "title": title ?? "", "model_id": "phone/m.gguf",
                  "active_branch_id": branch, "branches": branches] as JSON]
    }

    private func make(_ server: StubServer) throws -> AppModel {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        app.api = server.api
        app.user = try JSONDecoder().decode(User.self, from: Data(#"{"id":1,"username":"qa","display_name":"QA"}"#.utf8))
        app.phase = .ready
        return app
    }

    /// Сессия `c` телефона. `time` — каким её видел ПК, 0 — не видел; `dirty` — на ПК ушло не всё.
    private func open(_ app: AppModel, _ messages: [JSON], time: Double, dirty: Bool = true) {
        app.chats = [ChatSummary(id: "c", title: "Т", modelID: "phone/m.gguf")]
        app.chatMeta["c"] = ChatMeta(overrides: [:], branch: "main")
        app.rawChats["c"] = AppModel.RawChat(messages: messages, updatedAt: time)
        if time > 0 { app.persistPhone("c", dirty: false, model: "phone/m.gguf") }
        if dirty { app.persistPhone("c", dirty: true) }
    }

    /// Дописывает сообщение, как это делает ответ модели телефона.
    private func add(_ app: AppModel, _ message: JSON) {
        app.rawChats["c"]?.messages.append(message)
        app.persistPhone("c", dirty: true)
    }

    private func wait(_ what: String, _ ready: () -> Bool) async {
        for _ in 0..<300 {
            if ready() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("не дождались: \(what)")
    }

    // MARK: - Отправка

    func testNewSessionIsSaved() async throws {
        var sent: JSON = [:]
        let server = StubServer { _, _, body in
            sent = body
            return self.chat(body["messages"], time: 500, title: body["title"])
        }
        let app = try make(server)
        open(app, dialog, time: 0)
        let result = await app.push("c")
        guard case .saved = result.outcome else { return XCTFail("\(result.outcome)") }
        XCTAssertEqual(server.log, ["PUT /api/chats/c"])
        XCTAssertEqual(ids(sent["messages"]), ["u1", "a1"])
        XCTAssertNil(sent["updatedAt"], "новой сессии на ПК ещё нет")
        XCTAssertNotNil(sent["createdAt"])
        let local = app.store.chats["c"]
        XCTAssertEqual(local?.dirty, false)
        XCTAssertEqual(local?.serverUpdatedAt, 500)
        XCTAssertNil(local?.sent)
        guard case .nothing = await app.push("c").outcome else { return XCTFail("второй раз отправлять нечего") }
    }

    /// Поиск, сменённый без связи, уходит на ПК и без новых сообщений; дальше выбор с сайта он не перебивает.
    func testOfflineChoiceReachesTheComputer() async throws {
        var sent: [JSON] = []
        var broken = true
        let server = StubServer { _, path, body in
            guard path == "/api/chats/c/overrides" else { return ["chats": [["id": "c", "title": "Т", "updatedAt": 500] as JSON]] }
            if broken { throw APIError(status: 0, message: "Нет связи") }
            sent.append(body["overrides"] as? JSON ?? [:])
            return ["ok": true]
        }
        let app = try make(server)
        open(app, dialog, time: 500, dirty: false)
        app.activeChatID = "c"
        app.offline = true
        await app.setSearchMode("forced")
        XCTAssertEqual(server.log, [], "без связи запросов нет")
        XCTAssertEqual(app.store.chats["c"]?.overridesDirty, true)
        app.offline = false
        await app.syncPhoneChats()
        XCTAssertEqual(app.store.chats["c"]?.overridesDirty, true, "не дошло — уйдёт в следующий раз")
        broken = false
        await app.syncPhoneChats()
        XCTAssertEqual(sent.map { $0["searchMode"] as? String }, ["forced"])
        XCTAssertEqual(app.store.chats["c"]?.overridesDirty, false)
        await app.syncPhoneChats()
        XCTAssertEqual(sent.count, 1, "второй раз отправлять нечего")
        // На сайте выбрали другое.
        var fresh = try XCTUnwrap(chat(dialog, time: 600)["chat"] as? JSON)
        fresh["overrides"] = ["searchMode": "disabled"]
        await app.apply(chat: fresh, to: "c")
        XCTAssertEqual(app.activeSearchMode, "disabled")
    }

    /// ПК не принял выбор: прежний возвращается и на экран, и в копию на телефоне.
    func testRefusedChoiceIsTakenBack() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 500, message: "Ошибка 500") }
        let app = try make(server)
        open(app, dialog, time: 500, dirty: false)
        app.activeChatID = "c"
        app.chatMeta["c"]?.overrides = ["searchMode": "auto"]
        app.persistPhone("c", dirty: false)
        await app.setSearchMode("forced")
        XCTAssertEqual(app.activeSearchMode, "auto")
        XCTAssertEqual(app.store.chats["c"]?.overrides["searchMode"] as? String, "auto")
        XCTAssertEqual(app.store.chats["c"]?.overridesDirty, false)
        XCTAssertEqual(app.settingsNotice, "Ошибка 500")
    }

    /// Поиск выбрали раньше, чем сессия загрузилась: `PUT` заменяет параметры целиком, поэтому ждёт её и ложится поверх.
    func testChoiceWaitsForTheSession() async throws {
        var sent: [JSON] = []
        let server = StubServer { _, _, body in
            sent.append(body)
            return ["ok": true]
        }
        let app = try make(server)
        app.chats = [ChatSummary(id: "c", title: "Т", modelID: "qwen")]
        app.activeChatID = "c"
        let choosing = Task { await app.setSearchMode("forced") }
        await wait("выбор на экране") { app.activeSearchMode == "forced" }
        XCTAssertTrue(sent.isEmpty)
        var fresh = try XCTUnwrap(chat(dialog, time: 600)["chat"] as? JSON)
        fresh["overrides"] = ["searchMode": "auto", "workspacePreset": ["name": "Редактор"], "knowledge": ["enabled": true]] as JSON
        await app.apply(chat: fresh, to: "c")
        await choosing.value
        let overrides = sent.first?["overrides"] as? JSON
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(Set(overrides?.keys.map { $0 } ?? []), ["searchMode", "workspacePreset", "knowledge"])
        XCTAssertEqual(overrides?["searchMode"] as? String, "forced")
        XCTAssertEqual(app.activeSearchMode, "forced")
        XCTAssertTrue(app.overridesLines.isEmpty)
    }

    /// Сессия так и не загрузилась: на ПК ничего не уходит, выбор возвращается.
    func testChoiceWithoutSessionIsNotSent() async throws {
        let server = StubServer { _, _, _ in ["ok": true] }
        let app = try make(server)
        app.chats = [ChatSummary(id: "c", title: "Т", modelID: "qwen")]
        app.activeChatID = "c"
        await app.setSearchMode("forced")
        XCTAssertEqual(server.log, [])
        XCTAssertNotNil(app.settingsNotice)
        XCTAssertTrue(app.activeOverrides.isEmpty)
    }

    /// Вторая галочка, поставленная, пока идёт первая, остаётся, а на ПК параметры приходят по порядку.
    func testQuickChoicesGoInOrder() async throws {
        var sent: [String] = []
        let server = StubServer { _, _, body in
            sent.append((body["overrides"] as? JSON ?? [:]).keys.sorted().joined(separator: ","))
            try? await Task.sleep(for: .milliseconds(30))
            return ["ok": true]
        }
        let app = try make(server)
        app.chats = [ChatSummary(id: "c", title: "Т", modelID: "qwen")]
        app.activeChatID = "c"
        app.chatMeta["c"] = ChatMeta(overrides: ["x": 1], branch: "main")
        let first = Task { await app.saveOverrides(["x": 1, "a": 1]) }
        await wait("первая ушла") { sent.count == 1 }
        let second = Task { await app.saveOverrides(["x": 1, "a": 1, "b": 1]) }
        await first.value
        XCTAssertEqual(app.activeOverrides.keys.sorted(), ["a", "b", "x"])
        await second.value
        XCTAssertEqual(sent, ["a,x", "a,b,x"])
        XCTAssertEqual(app.activeOverrides.keys.sorted(), ["a", "b", "x"])
    }

    /// Связь пропала, а копия сессии на телефоне: выбор поиска и модели телефона остаётся и уйдёт с ней.
    func testChoiceSurvivesLostConnection() async throws {
        let app = try make(StubServer { _, _, _ in throw APIError(status: 0, message: "Нет связи") })
        open(app, dialog, time: 500, dirty: false)
        app.activeChatID = "c"
        await app.setSearchMode("forced")
        XCTAssertEqual(app.activeSearchMode, "forced")
        XCTAssertEqual(app.store.chats["c"]?.overridesDirty, true)
        XCTAssertNil(app.settingsNotice)
        await app.selectModel("phone/n.gguf")
        XCTAssertEqual(app.activeModelID, "phone/n.gguf")
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
        XCTAssertNil(app.sendError)
    }

    /// Сессия телефона видна, пока ПК ещё сверяет её; дальше чистая копия сверяется меткой, а изменённая здесь — целиком.
    func testPhoneCopyOpensBeforeTheComputer() async throws {
        weak var held: AppModel?
        var shown: [Int] = []
        let server = StubServer { _, path, _ in
            guard path.hasPrefix("/api/chat/status/") else { return [:] }
            shown.append(held?.thread.count ?? 0)
            if path.hasSuffix("known=t1") { return ["chat_id": "c", "is_generating": false, "unchanged": true, "tag": "t1"] }
            return ["chat_id": "c", "is_generating": false, "tag": "t1", "chat": self.chat(self.dialog, time: 100)["chat"] ?? [:]]
        }
        let app = try make(server)
        held = app
        open(app, dialog, time: 100, dirty: false)
        app.chatMeta["c"] = nil
        app.rawChats["c"] = nil
        app.activeChatID = "c"
        await app.loadThread()
        XCTAssertEqual(shown, [2], "лента есть раньше ответа ПК")
        XCTAssertEqual(app.chatMeta["c"]?.checked, true)
        await app.loadThread()
        add(app, message("u2", "user", "ещё"))
        app.chatSync.change("c")
        await app.loadThread()
        XCTAssertEqual(server.log, ["", "t1", ""].map { "GET /api/chat/status/c?known=" + $0 })
        XCTAssertEqual(ids(app.store.chats["c"]?.messages), ["u1", "a1", "u2"])
    }

    /// Вопрос, заданный, пока снимок летел, остаётся и уходит следующим.
    func testMessageDuringPushIsKept() async throws {
        weak var held: AppModel?
        let server = StubServer { _, _, body in
            if let app = held, self.ids(body["messages"]).count == 2 { self.add(app, self.message("u2", "user", "ещё")) }
            return self.chat(body["messages"], time: 500)
        }
        let app = try make(server)
        held = app
        open(app, dialog, time: 0)
        _ = await app.push("c")
        XCTAssertEqual(ids(app.store.chats["c"]?.messages), ["u1", "a1", "u2"])
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
        _ = await app.push("c")
        XCTAssertEqual(ids(app.rawChats["c"]?.messages), ["u1", "a1", "u2"])
        XCTAssertEqual(app.store.chats["c"]?.dirty, false)
    }

    /// 409, а переписка на ПК — та, что телефон уже видел: отправка повторяется с временем и веткой ПК.
    func testConflictWithKnownCopyIsRepeated() async throws {
        var puts: [JSON] = []
        let server = StubServer { method, _, body in
            guard method == "PUT" else { return self.chat(self.dialog, time: 200, title: "С сайта", branch: "b2") }
            puts.append(body)
            if body["updatedAt"] as? Int == 100 { throw APIError(status: 409, message: "конфликт") }
            return self.chat(body["messages"], time: 300, title: body["title"], branch: "b2")
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        add(app, message("u2", "user", "ещё"))
        let result = await app.push("c")
        XCTAssertEqual(result.id, "c")
        XCTAssertEqual(server.log, ["PUT /api/chats/c", "GET /api/chats/c", "PUT /api/chats/c"])
        XCTAssertEqual(puts.last?["updatedAt"] as? Int, 200)
        XCTAssertEqual(puts.last?["expected_branch_id"] as? String, "b2")
        XCTAssertEqual(ids(puts.last?["messages"]), ["u1", "a1", "u2"])
        XCTAssertEqual(app.store.chats["c"]?.title, "С сайта")
        XCTAssertEqual(app.store.chats["c"]?.dirty, false)
    }

    /// 409, и на ПК другая переписка: своя уходит отдельной сессией, чужая остаётся на ПК.
    func testConflictWithForeignCopyParts() async throws {
        var puts: [(path: String, body: JSON)] = []
        let server = StubServer { method, path, body in
            guard method == "PUT" else { return self.chat([self.message("x", "user", "с сайта")], time: 200) }
            puts.append((path, body))
            if path == "/api/chats/c" { throw APIError(status: 409, message: "конфликт") }
            return self.chat(body["messages"], id: String(path.dropFirst("/api/chats/".count)), time: 300, title: body["title"])
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        add(app, message("u2", "user", "ещё"))
        let result = await app.push("c")
        XCTAssertNotEqual(result.id, "c")
        XCTAssertNil(app.store.chats["c"])
        XCTAssertEqual(ids(app.store.chats[result.id]?.messages), ["u1", "a1", "u2"])
        XCTAssertEqual(app.store.chats[result.id]?.dirty, false)
        XCTAssertEqual(puts.last?.path, "/api/chats/" + result.id)
        XCTAssertEqual(puts.last?.body["title"] as? String, "Т (с телефона)")
        XCTAssertEqual(app.activeChatID, result.id, "открытая сессия остаётся открытой под новым именем")
    }

    /// 404: на ПК сессию удалили, а здесь в ней новое — оно не теряется.
    func testDeletedOnComputerParts() async throws {
        let server = StubServer { _, path, body in
            if path == "/api/chats/c" { throw APIError(status: 404, message: "нет") }
            return self.chat(body["messages"], id: String(path.dropFirst("/api/chats/".count)), time: 300, title: body["title"])
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        add(app, message("u2", "user", "ещё"))
        let result = await app.push("c")
        XCTAssertNotEqual(result.id, "c")
        XCTAssertEqual(ids(app.store.chats[result.id]?.messages), ["u1", "a1", "u2"])
    }

    /// Пока модель отвечает, имя сессии не меняется.
    func testAnsweringSessionIsNotParted() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 404, message: "нет") }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        add(app, message("u2", "user", "ещё"))
        app.phoneRuns.insert("c")
        let result = await app.push("c")
        XCTAssertEqual(result.id, "c")
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
    }

    /// Прошлая отправка дошла, а ответ на неё — нет: сессия узнаётся, второй такой же на ПК не появляется.
    func testLostAnswerIsRecognized() async throws {
        var updated: Any?
        let server = StubServer { method, _, body in
            guard method == "PUT" else { return self.chat(self.dialog, time: 200) }
            updated = body["updatedAt"]
            return self.chat(body["messages"], time: 300)
        }
        let app = try make(server)
        open(app, dialog, time: 0)
        app.store.settle("c") { $0.sent = PhoneHistory.stamp(self.dialog) }
        _ = await app.push("c")
        XCTAssertEqual(server.log, ["GET /api/chats/c", "PUT /api/chats/c"])
        XCTAssertEqual(updated as? Int, 200)
        XCTAssertEqual(app.store.chats["c"]?.dirty, false)
    }

    /// То же у сессии, которую ПК знал и раньше: отправка дошла без ответа, а в сессии тем временем стало больше.
    func testLostAnswerOfKnownSessionIsRecognized() async throws {
        var saved = dialog, lost = true, puts: [JSON] = []
        let server = StubServer { method, _, body in
            guard method == "PUT" else { return self.chat(saved, time: 200) }
            if !lost, body["updatedAt"] as? Int == 100 { throw APIError(status: 409, message: "конфликт") }
            puts.append(body)
            saved = body["messages"] as? [JSON] ?? []
            if lost {
                lost = false
                throw APIError(status: 0, message: "нет связи")
            }
            return self.chat(saved, time: 300)
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        add(app, message("u2", "user", "ещё"))
        guard case .unreachable = await app.push("c").outcome else { return XCTFail("ответ не дошёл") }
        add(app, message("a2", "assistant", "и ещё"))
        let result = await app.push("c")
        XCTAssertEqual(result.id, "c", "своя сессия не становится чужой")
        XCTAssertEqual(ids(saved), ["u1", "a1", "u2", "a2"])
        XCTAssertEqual(puts.last?["updatedAt"] as? Int, 200)
        XCTAssertEqual(app.store.chats["c"]?.dirty, false)
        XCTAssertEqual(app.store.chats["c"]?.unconfirmed, [])
    }

    /// Отправки без ответа запоминаются и переживают перезапуск.
    func testUnansweredPushesAreRemembered() {
        var local = LocalChat(id: "c", title: "Т", model: "m", messages: [], overrides: [:], created: 1, serverUpdatedAt: 100,
                              changed: 2, dirty: true)
        for stamp in ["v1", "v2", "v2", "v3"] { local.willSend(stamp) }
        XCTAssertEqual(local.sent, "v3")
        XCTAssertEqual(LocalChat(json: local.json)?.unconfirmed, ["v1", "v2"])
    }

    /// Ветки сделаны без ПК у сессии, которую он знает: такое он не примет — отдельная сессия вместе с ветками.
    func testOfflineBranchesPart() async throws {
        var sent: JSON = [:]
        let server = StubServer { _, path, body in
            sent = body
            return self.chat(body["messages"], id: String(path.dropFirst("/api/chats/".count)), time: 300, title: body["title"])
        }
        let app = try make(server)
        open(app, dialog, time: 100)
        let made = try XCTUnwrap(PhoneHistory.fork(PhoneHistory.Tree(), messages: dialog, at: "u1", now: 5))
        app.store.settle("c") { $0.tree = made.tree }
        let result = await app.push("c")
        XCTAssertNotEqual(result.id, "c")
        XCTAssertEqual((sent["branches"] as? [Any])?.count, made.tree.branches.count)
        XCTAssertEqual(sent["active_branch_id"] as? String, made.tree.active)
    }

    /// Сессию удалили, пока она отправлялась: на ПК её тоже не остаётся.
    func testDeletedDuringPushIsRemovedThere() async throws {
        weak var held: AppModel?
        let server = StubServer { method, _, body in
            if method == "PUT" { held?.dropPhoneSession("c") }
            return self.chat(body["messages"], time: 500)
        }
        let app = try make(server)
        held = app
        open(app, dialog, time: 0)
        _ = await app.push("c")
        XCTAssertEqual(server.log, ["PUT /api/chats/c", "DELETE /api/chats/c"])
        XCTAssertNil(app.store.chats["c"])
        XCTAssertTrue(app.dropped.isEmpty)
    }

    /// Сбой связи и занятая сессия ничего не меняют: отправка ждёт.
    func testNothingIsLostWithoutAnswer() async throws {
        let silent = StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") }
        var app = try make(silent)
        open(app, dialog, time: 0)
        guard case .unreachable = await app.push("c").outcome else { return XCTFail("ПК не отвечал") }
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)

        let busy = StubServer { _, _, _ in ["locked_by_generation": true] }
        app = try make(busy)
        open(app, dialog, time: 100)
        guard case .nothing = await app.push("c").outcome else { return XCTFail("на ПК отвечает его модель") }
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
    }

    // MARK: - Вопрос модели ПК

    /// Сессия открыта, следующий вопрос — модели ПК.
    private func ask(_ app: AppModel, _ text: String) async -> Bool {
        app.chats[0].modelID = "qwen"
        app.activeChatID = "c"
        app.threadChatID = "c"
        app.threadState = .loaded
        return await app.send(text)
    }

    private func id(of path: String) -> String { String(path.dropFirst("/api/chats/".count)) }

    /// Ответ модели телефона уходит на ПК раньше вопроса: его модель отвечает на всю переписку.
    func testQuestionFollowsThePhoneAnswer() async throws {
        let server = StubServer { method, _, body in method == "PUT" ? self.chat(body["messages"], time: 300) : ["ok": true] }
        let app = try make(server)
        open(app, dialog, time: 100)
        let sent = await ask(app, "а почему?")
        XCTAssertTrue(sent)
        XCTAssertEqual(Array(server.log.prefix(2)), ["PUT /api/chats/c", "POST /api/chat/generate"])
        XCTAssertEqual(app.store.chats["c"]?.dirty, false)
        XCTAssertEqual(app.lives["c"]?.sending, false)
        XCTAssertNil(app.outgoing["c"])
    }

    /// Сессию тем временем поменяли на сайте: вопрос уходит вслед за перепиской телефона, в отдельную сессию.
    func testQuestionFollowsPartedSession() async throws {
        var asked: JSON = [:]
        let server = StubServer { method, path, body in
            if path == "/api/chat/generate" { asked = body }
            guard method == "PUT" else { return self.chat([self.message("x", "user", "с сайта")], time: 200) }
            if path == "/api/chats/c" { throw APIError(status: 409, message: "конфликт") }
            return self.chat(body["messages"], id: self.id(of: path), time: 300, title: body["title"])
        }
        let app = try make(server)
        open(app, dialog, time: 100)
        let sent = await ask(app, "а почему?")
        XCTAssertTrue(sent)
        let now = try XCTUnwrap(app.activeChatID)
        XCTAssertNotEqual(now, "c")
        XCTAssertEqual(asked["chat_id"] as? String, now)
        XCTAssertEqual(app.actualID("c"), now)
        XCTAssertEqual(app.lives[now]?.sending, false)
        XCTAssertEqual(app.thread.last?.text, "а почему?")
        XCTAssertNil(app.lives["c"])
    }

    /// ПК не ответил на переписку: вопрос не уходит впереди неё, а ждёт строкой «Не ушло».
    func testQuestionWaitsForTheTranscript() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") }
        let app = try make(server)
        open(app, dialog, time: 100)
        let sent = await ask(app, "а почему?")
        XCTAssertTrue(sent)
        XCTAssertFalse(server.log.contains("POST /api/chat/generate"))
        XCTAssertEqual(app.queued["c"]?.map(\.text), ["а почему?"])
        XCTAssertEqual(app.queued["c"]?.first?.failed, true)
        XCTAssertNil(app.lives["c"])
    }

    /// На ПК в этой сессии отвечает его модель: вопрос возвращается в поле, причина видна.
    func testQuestionReturnsFromBusySession() async throws {
        let server = StubServer { _, _, _ in ["locked_by_generation": true] }
        let app = try make(server)
        open(app, dialog, time: 100)
        let sent = await ask(app, "а почему?")
        XCTAssertFalse(sent)
        XCTAssertFalse(server.log.contains("POST /api/chat/generate"))
        XCTAssertNotNil(app.sendError)
        XCTAssertNil(app.queued["c"])
    }

    /// «Стоп», пока уходит переписка: вопрос возвращается сразу, а она догружается.
    func testStopBeforeTheQuestionLeaves() async throws {
        var hold = true
        let server = StubServer { _, _, body in
            while hold { try await Task.sleep(nanoseconds: 10_000_000) }
            return self.chat(body["messages"], time: 300)
        }
        let app = try make(server)
        open(app, dialog, time: 100)
        let work = Task { await ask(app, "а почему?") }
        await wait("переписка уходит") { server.log.contains("PUT /api/chats/c") }
        await app.stop()
        let sent = await work.value
        XCTAssertFalse(sent)
        XCTAssertNil(app.lives["c"])
        XCTAssertNil(app.sendError)
        XCTAssertTrue(app.handing.isEmpty)
        hold = false
        await wait("переписка на ПК") { app.store.chats["c"]?.dirty == false }
        XCTAssertFalse(server.log.contains("POST /api/chat/generate"))
    }

    /// «Стоп», пока вопрос с вложениями в пути: ПК узнаёт, что именно остановить, вопрос возвращается в поле.
    func testStopWhileTheQuestionIsOnItsWay() async throws {
        var asked: JSON = [:], stopped: JSON = [:]
        let server = StubServer { _, path, body in
            switch path {
            case "/api/chat/generate":
                asked = body
                try await Task.sleep(nanoseconds: 20_000_000_000)
                return ["ok": true]
            case "/api/chat/stop":
                stopped = body
                return ["ok": true]
            default: throw APIError(status: 404, message: "нет")
            }
        }
        let app = try make(server)
        app.draftModel = "qwen"
        let work = Task { await app.send("вопрос") }
        await wait("вопрос в пути") { !asked.isEmpty }
        app.composerText = "продолжение"
        await app.stop()
        let sent = await work.value
        XCTAssertFalse(sent)
        XCTAssertNotNil(asked["attempt"])
        XCTAssertEqual(stopped["attempt"] as? String, asked["attempt"] as? String)
        XCTAssertNil(app.activeChatID)
        XCTAssertTrue(app.chats.isEmpty)
        XCTAssertNil(app.sendError)
        XCTAssertTrue(app.posts.isEmpty)
        XCTAssertEqual(app.composerText, "продолжение", "набранное тем временем остаётся в поле")
    }

    /// Вопрос до ПК всё же дошёл: он остаётся в переписке, хотя ответа на него нет.
    func testStoppedQuestionThatArrivedStays() async throws {
        var asked: JSON = [:]
        let server = StubServer { _, path, body in
            if path == "/api/chat/generate" {
                asked = body
                try await Task.sleep(nanoseconds: 20_000_000_000)
            }
            guard path.hasPrefix("/api/chat/status/") else { return ["ok": true] }
            let question = self.message(asked["message_id"] as? String ?? "", "user", "вопрос")
            let saved = self.chat([question], id: asked["chat_id"] as? String ?? "", time: 100)
            return ["chat_id": asked["chat_id"] ?? "", "is_generating": false, "chat": saved["chat"] ?? [:]]
        }
        let app = try make(server)
        app.draftModel = "qwen"
        let work = Task { await app.send("вопрос") }
        await wait("вопрос в пути") { !asked.isEmpty }
        await app.stop()
        let sent = await work.value
        XCTAssertTrue(sent)
        await wait("лента с ПК") { app.lives.isEmpty && app.rawChats.values.contains { $0.messages.count == 1 } }
        XCTAssertEqual(app.thread.map(\.text), ["вопрос"])
        XCTAssertNil(app.queued.values.first)
    }

    /// Правка не ушла: переписка прежняя, правка открыта снова с исправленным текстом, черновик цел.
    func testFailedEditIsReturned() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") }
        let app = try make(server)
        app.chats = [ChatSummary(id: "c", title: "Т", modelID: "qwen"), ChatSummary(id: "d", title: "Д", modelID: "qwen")]
        app.chatMeta["c"] = ChatMeta(overrides: [:], branch: "main")
        app.rawChats["c"] = AppModel.RawChat(messages: dialog, updatedAt: 100)
        app.activeChatID = "c"
        app.thread = FeedMessage.build(from: dialog.map { ChatMessage(json: $0) })
        app.threadChatID = "c"
        app.threadState = .loaded
        app.composerText = "черновик"
        let question = app.thread[0]
        let sent = await app.edit(question, text: "исправлено")
        XCTAssertFalse(sent)
        XCTAssertEqual(app.thread.map(\.text), ["вопрос", "ответ"])
        app.returnEdit(question, text: "исправлено", to: "c")
        XCTAssertEqual(app.editing?.rawID, "u1")
        XCTAssertEqual(app.composerText, "исправлено")
        app.editing = nil
        XCTAssertEqual(app.composerText, "черновик")
        // Тем временем открыли другую сессию: текст ждёт в черновике своей.
        app.activeChatID = "d"
        app.returnEdit(question, text: "исправлено", to: "c")
        XCTAssertNil(app.editing)
        XCTAssertEqual(app.drafts.text("c"), "исправлено\n\nчерновик")
    }

    // MARK: - Связь

    /// ПК появился сам: проверка связи заканчивает себя, а открытая сессия всё равно перечитывается.
    func testReturnedComputerOpensTheSession() async throws {
        weak var held: AppModel?
        var shown: Int?
        let server = StubServer { _, path, _ in
            if path.hasPrefix("/api/auth/me") { return ["token": "t2", "user": ["id": 1, "username": "qa", "display_name": "QA"] as JSON] }
            if path.hasPrefix("/api/chats?") { return ["chats": [["id": "c", "title": "Т", "model_id": "phone/m.gguf"] as JSON]] }
            guard path.hasPrefix("/api/chat/status/") else { return [:] }
            shown = held?.thread.count
            return ["chat_id": "c", "is_generating": false, "chat": self.chat(self.dialog, time: 100)["chat"] ?? [:]]
        }
        let app = try make(server)
        held = app
        open(app, dialog, time: 100, dirty: false)
        app.offline = true
        app.activeChatID = "c"
        await app.loadThread()
        XCTAssertEqual(app.thread.count, 2)
        app.scheduleReconnect(every: .milliseconds(20))
        await wait("связь") { !app.offline }
        await wait("лента") { app.threadState == .loaded && app.thread.count == 2 }
        XCTAssertNil(app.reconnectTask)
        XCTAssertEqual(shown, 2, "пока ПК сверяет переписку, лента остаётся на месте")
        await app.logout(forget: false)
    }

    /// ПК пропал после запуска: ждут его один раз, а не на каждом запросе. Отказ с кодом — это ответ.
    func testSilentComputerIsAskedOnce() async throws {
        var status = 0
        let server = StubServer { _, _, _ in throw APIError(status: status, message: "нет") }
        let app = try make(server)
        for _ in 0..<3 {
            let found = await app.liveComputer()
            XCTAssertNil(found)
        }
        XCTAssertEqual(server.log.count, 1)
        status = 500
        app.store.computerSeen = nil
        for _ in 0..<3 {
            let found = await app.liveComputer()
            XCTAssertNotNil(found)
        }
        XCTAssertEqual(server.log.count, 2)
        app.offline = true
        let found = await app.liveComputer()
        XCTAssertNil(found)
    }

    /// Отправлять нечего — список сессий второй раз не загружается.
    func testListIsReloadedOnlyAfterSending() async throws {
        let server = StubServer { method, path, body in
            if path.hasPrefix("/api/chats?") { return ["chats": [["id": "c", "title": "Т", "model_id": "phone/m.gguf"] as JSON]] }
            return self.chat(body["messages"], time: 500)
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        let idle = await app.syncPhoneChats()
        XCTAssertFalse(idle)
        XCTAssertEqual(server.log, [])
        add(app, message("u2", "user", "ещё"))
        let sent = await app.syncPhoneChats()
        XCTAssertTrue(sent)
        XCTAssertEqual(server.log.first, "PUT /api/chats/c")
        XCTAssertEqual(server.log.filter { $0.hasPrefix("GET /api/chats?") }.count, 1)
    }

    /// Длинная копия с телефона разбирается в стороне; правка, сделанная за это время, остаётся.
    func testLongCopyOpensAside() async throws {
        let app = try make(StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") })
        let long = (0..<40).map { message("m\($0)", $0 % 2 == 0 ? "user" : "assistant", "текст \($0)") }
        open(app, long, time: 100, dirty: false)
        app.offline = true
        app.activeChatID = "c"
        await app.loadThread()
        XCTAssertTrue(app.threadState == .loading)
        app.rawChats["c"]?.messages[39]["content"] = "правка"
        await wait("лента") { app.threadState == .loaded }
        XCTAssertEqual(app.thread.count, 40)
        XCTAssertEqual(app.thread.last?.text, "правка")
    }

    /// Пока лента разбиралась в стороне, сессию удалили или она разошлась с ПК: пустая лента от неё не остаётся.
    func testSessionGoneWhileOpeningAside() async throws {
        let long = (0..<400).map { message("m\($0)", $0 % 2 == 0 ? "user" : "assistant", Array(repeating: "**текст** `\($0)`", count: 60).joined(separator: "\n\n")) }
        let gone = try make(StubServer { _, _, _ in [:] })
        open(gone, long, time: 100, dirty: false)
        gone.activeChatID = "c"
        gone.showLocal("c")
        XCTAssertTrue(gone.threadState == .loading)
        gone.dropPhoneSession("c")
        gone.activeChatID = nil
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(gone.threadCache["c"])

        let app = try make(StubServer { method, path, _ in
            if path != "/api/chats/c" { throw APIError(status: 0, message: "нет связи") }
            if method == "PUT" { throw APIError(status: 409, message: "сессию изменили") }
            return self.chat(self.dialog, time: 900)
        })
        open(app, long, time: 100)
        app.activeChatID = "c"
        app.showLocal("c")
        let moved = await app.push("c").id
        XCTAssertNotEqual(moved, "c")
        await wait("лента под новым именем") { app.threadState == .loaded }
        XCTAssertEqual(app.activeChatID, moved)
        XCTAssertEqual(app.thread.count, 400)
        XCTAssertNil(app.threadCache["c"])
    }

    /// ПК подтвердил то, что уже записано, — файл сессии не переписывается.
    func testUnchangedCopyIsNotWrittenAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AppModel(preview: nil, store: PhoneStore(folder: folder))
        open(app, dialog, time: 100, dirty: false)
        app.store.flush()
        let file = folder.appendingPathComponent("chats").appendingPathComponent(PhoneStore.fileName("c"))
        try FileManager.default.removeItem(at: file)
        app.persistPhone("c", dirty: false, model: "phone/m.gguf")
        app.store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        app.rawChats["c"]?.updatedAt = 200
        app.persistPhone("c", dirty: false, model: "phone/m.gguf")
        app.store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Вход

    /// Вход истёк: сессии остаются на телефоне и ждут нового входа.
    func testExpiredLoginKeepsSessions() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 401, message: "вход") }
        let app = try make(server)
        open(app, dialog, time: 0)
        guard case .unreachable = await app.push("c").outcome else { return XCTFail("вход истёк") }
        XCTAssertNil(app.user)
        XCTAssertTrue(app.phase == .needsLogin)
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
        XCTAssertFalse(server.log.contains("POST /api/auth/logout"), "вход уже не действует")
    }

    /// Опоздавший отказ прежнего входа новый не отменяет.
    func testLateRefusalKeepsNewLogin() async throws {
        weak var held: AppModel?
        let server = StubServer { _, _, _ in
            held?.api?.token = "t2"
            throw APIError(status: 401, message: "вход")
        }
        let app = try make(server)
        held = app
        open(app, dialog, time: 0)
        _ = await app.push("c")
        XCTAssertNotNil(app.user)
        XCTAssertTrue(app.phase == .ready)
    }

    /// Выход из аккаунта убирает с телефона всё.
    func testLogoutForgetsEverything() async throws {
        let app = try make(StubServer { _, _, _ in [:] })
        open(app, dialog, time: 100)
        await app.logout()
        XCTAssertTrue(app.store.chats.isEmpty)
        XCTAssertTrue(app.chats.isEmpty)
        XCTAssertTrue(app.rawChats.isEmpty)
        XCTAssertNil(app.user)
        XCTAssertNil(app.api?.token)
    }

    // MARK: - Ветки

    private func branch(_ id: String) -> JSON { ["id": id, "name": id, "message_count": 1] }

    /// Ветку делает ПК: запрос несёт известную ветку, показывается то, что он вернул.
    func testForkAsksTheComputer() async throws {
        var sent: JSON = [:]
        let server = StubServer { _, _, body in
            sent = body
            return self.chat([self.dialog[0]], time: 200, branch: "b2", branches: [self.branch("main"), self.branch("b2")])
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        let done = await app.forkOnPhone("c", at: "u1")
        XCTAssertTrue(done)
        XCTAssertEqual(server.log.first, "POST /api/chats/c/branches")
        XCTAssertEqual(sent["message_id"] as? String, "u1")
        XCTAssertEqual(sent["expected_branch_id"] as? String, "main")
        XCTAssertEqual(app.activeBranchID, "b2")
        XCTAssertEqual(app.activeBranches.map(\.id), ["main", "b2"])
        XCTAssertEqual(ids(app.rawChats["c"]?.messages), ["u1"])
        XCTAssertFalse(app.branchBusy)
    }

    /// 409: ветку сменили на другом устройстве — ошибка видна, своё не портится.
    func testBranchConflictIsReported() async throws {
        let server = StubServer { method, _, _ in
            throw APIError(status: method == "PATCH" ? 409 : 0, message: "Ветку сменили")
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        await app.switchBranch("b2")
        XCTAssertEqual(server.log.first, "PATCH /api/chats/c/branch")
        XCTAssertEqual(app.sendError, "Ветку сменили")
        XCTAssertEqual(app.activeBranchID, "main")
        XCTAssertEqual(ids(app.store.chats["c"]?.messages), ["u1", "a1"])
        XCTAssertFalse(app.branchBusy)
    }

    /// Без связи ветку делает телефон, и на ПК она уйдёт снимком.
    func testForkWithoutTheComputer() async throws {
        let server = StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") }
        let app = try make(server)
        open(app, dialog, time: 0)
        app.activeChatID = "c"
        app.offline = true
        let done = await app.forkOnPhone("c", at: "u1")
        XCTAssertTrue(done)
        XCTAssertTrue(server.log.isEmpty)
        XCTAssertEqual(ids(app.rawChats["c"]?.messages), ["u1"])
        XCTAssertEqual(app.store.chats["c"]?.dirty, true)
        XCTAssertEqual(app.activeBranches.count, 2)
        await app.switchBranch("main")
        XCTAssertEqual(ids(app.rawChats["c"]?.messages), ["u1", "a1"], "прежняя ветка цела")
    }

    // MARK: - «Стоп»

    func testStopAsksTheComputer() async throws {
        let server = StubServer { _, _, _ in [:] }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        app.lives["c"] = AppModel.LiveState()
        await app.stop()
        XCTAssertTrue(server.log.contains("POST /api/chat/stop"))
        await wait("конец ответа") { app.lives["c"] == nil }
    }

    /// Остановить не вышло: ответ идёт дальше, причина видна, нажать можно снова.
    func testFailedStopCanBeRepeated() async throws {
        let server = StubServer { _, path, _ in
            if path == "/api/chat/stop" { throw APIError(status: 500, message: "Сбой") }
            return [:]
        }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        app.lives["c"] = AppModel.LiveState()
        await app.stop()
        XCTAssertEqual(app.lives["c"]?.stopping, false)
        XCTAssertEqual(app.sendError, "Сбой")
    }

    /// Ответ модели телефона останавливается здесь же, без ПК.
    func testStopOnThePhone() async throws {
        let server = StubServer { _, _, _ in [:] }
        let app = try make(server)
        open(app, dialog, time: 100, dirty: false)
        app.activeChatID = "c"
        app.lives["c"] = AppModel.LiveState()
        app.phoneRuns.insert("c")
        await app.stop()
        XCTAssertEqual(app.lives["c"]?.stopping, true)
        XCTAssertTrue(app.stopping("c"))
        XCTAssertFalse(server.log.contains("POST /api/chat/stop"))
    }
}
