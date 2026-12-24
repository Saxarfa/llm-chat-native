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
