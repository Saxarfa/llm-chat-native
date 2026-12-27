import XCTest
@testable import LLMChat

/// Быстрый вход: копии на диске, их сверка с ПК и связь «Агента» за пределами его раздела.
final class WarmStartTests: XCTestCase {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("warm-" + UUID().uuidString, isDirectory: true)
    }

    private func chat(_ text: String, overrides: [String: Any] = [:]) -> [String: Any] {
        ["id": "c1", "title": "Сессия", "model_id": "qwen", "updatedAt": 5.0, "active_branch_id": "main", "overrides": overrides,
         "messages": [["id": "u1", "role": "user", "content": "вопрос"], ["id": "a1", "role": "assistant", "content": text]] as [[String: Any]]]
    }

    func testCacheKeepsAccountsApart() {
        let root = folder()
        let cache = SiteCache(root: root)
        cache.put(["a": 1], as: "folders")
        XCTAssertNil(cache.json("folders"), "без аккаунта писать некуда")
        cache.open("http-pc-8000-1")
        cache.put(["a": 1], as: "folders")
        cache.put(["b": 2], as: SiteCache.chat("chat/../x"))
        cache.put(["c": 3], as: SiteCache.list)
        cache.put(["d": 4], as: SiteCache.picture("p"))
        cache.flush()
        XCTAssertEqual(cache.json(SiteCache.list)?["c"] as? Int, 3, "список и сами переписки не мешают друг другу")
        XCTAssertEqual(cache.json(SiteCache.picture("p"))?["d"] as? Int, 4)
        XCTAssertEqual(cache.json("folders")?["a"] as? Int, 1)
        XCTAssertEqual(cache.json(SiteCache.chat("chat/../x"))?["b"] as? Int, 2)
        cache.open("http-pc-8000-2")
        XCTAssertNil(cache.json("folders"), "другой аккаунт чужого не видит")
        cache.open("http-pc-8000-1")
        cache.remove("folders")
        cache.flush()
        XCTAssertNil(cache.json("folders"))
        cache.clear()
        cache.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let off = SiteCache(root: nil)
        off.open("x")
        off.put(["a": 1], as: "folders")
        off.flush()
        XCTAssertNil(off.json("folders"))
    }

    func testCacheSeparatesSimilarAndLongKeys() {
        let cache = SiteCache(root: folder())
        cache.open("a")
        defer { cache.clear(); cache.flush() }
        let ids = ["chat/1", "chat_1", "CHAT_1", String(repeating: "д", count: 300)]
        for (number, id) in ids.enumerated() {
            cache.put(["n": number], as: SiteCache.chat(id))
            cache.put(["n": -number], as: SiteCache.picture(id))
        }
        cache.flush()
        for (number, id) in ids.enumerated() {
            XCTAssertEqual(cache.json(SiteCache.chat(id))?["n"] as? Int, number)
            XCTAssertEqual(cache.json(SiteCache.picture(id))?["n"] as? Int, -number)
        }
    }

    func testTrimKeepsNewest() throws {
        let root = folder()
        let cache = SiteCache(root: root)
        cache.open("a")
        for index in 0..<5 {
            cache.put(["n": index], as: SiteCache.chat("c\(index)"))
            cache.put(Data(repeating: 1, count: 100), as: SiteCache.picture("p\(index)"))
        }
        cache.flush()
        for index in 0..<5 {
            for name in [SiteCache.chat("c\(index)"), SiteCache.picture("p\(index)")] {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + index))],
                                                      ofItemAtPath: root.appendingPathComponent("a").appendingPathComponent(name).path)
            }
        }
        cache.trim(chats: 2, pictures: 250)
        cache.flush()
        XCTAssertEqual((0..<5).filter { cache.json(SiteCache.chat("c\($0)")) != nil }, [3, 4])
        XCTAssertEqual((0..<5).filter { cache.data(SiteCache.picture("p\($0)")) != nil }, [3, 4])
        cache.clear()
        cache.flush()
    }

    @MainActor
    private func app(_ cache: SiteCache, _ handler: @escaping StubServer.Handler) throws -> (AppModel, StubServer) {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil), cache: cache)
        let server = StubServer(handler)
        app.api = server.api
        app.serverURL = URL(string: "http://pc:8000")
        app.user = try JSONDecoder().decode(User.self, from: Data(#"{"id":1,"username":"u"}"#.utf8))
        app.chats = [ChatSummary(id: "c1", title: "Сессия", modelID: "qwen")]
        return (app, server)
    }

    @MainActor
    func testWrongChatOnDiskIsNotShown() async throws {
        let cache = SiteCache(root: folder())
        defer { cache.clear(); cache.flush() }
        let (app, _) = try app(cache) { _, _, _ in [:] }
        var other = chat("ответ")
        other["id"] = "other"
        cache.put(["tag": "t", "chat": other], as: SiteCache.chat("c1"))
        cache.flush()
        app.activeChatID = "c1"
        let shown = await app.showSaved("c1")
        XCTAssertFalse(shown)
        XCTAssertNil(app.rawChats["c1"])
    }

    @MainActor
    func testLatePictureIsNotCachedForAnotherComputer() async throws {
        let cache = SiteCache(root: folder())
        defer { cache.clear(); cache.flush() }
        let (app, _) = try app(cache) { _, _, _ in [:] }
        let next = StubServer { _, _, _ in [:] }
        do {
            _ = try await app.storedPicture("a") { _ in
                app.api = next.api
                cache.open("other")
                return Data([0x89, 0x50, 0x4E, 0x47])
            }
            XCTFail("Запоздавшая картинка не должна попасть на экран")
        } catch is CancellationError {}
        cache.flush()
        XCTAssertNil(cache.data(SiteCache.picture("a")))
    }

    @MainActor
    func testLateUnauthorizedResponseDoesNotLogOutANewComputer() async throws {
        let cache = SiteCache(root: nil)
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil), cache: cache)
        let current = StubServer { _, _, _ in [:] }
        let old = StubServer { [weak app] _, _, _ in
            app?.api = current.api
            app?.phase = .ready
            throw APIError(status: 401, message: "QA")
        }
        app.api = old.api
        app.phase = .offline
        await app.restoreSession()
        XCTAssertTrue(app.api === current.api)
        XCTAssertEqual(app.phase, .ready)
        XCTAssertNotNil(current.api.token)
    }

    /// Сессия открывается с диска, а ПК отвечает на её метку «без изменений» — вся переписка второй раз не едет.
    @MainActor
    func testSavedSessionOpensFirstAndIsVerifiedByTag() async throws {
        let cache = SiteCache(root: folder())
        var seen: [String] = []
        weak var watched: AppModel?
        let (app, server) = try app(cache) { _, _, _ in
            seen = watched?.thread.map(\.text) ?? []
            return ["chat_id": "c1", "is_generating": false, "unchanged": true, "tag": "t1"]
        }
        watched = app
        cache.put(["tag": "t1", "chat": chat("с диска", overrides: ["searchMode": "forced"])], as: SiteCache.chat("c1"))
        cache.flush()
        app.activeChatID = "c1"
        await app.loadThread()
        XCTAssertEqual(seen, ["вопрос", "с диска"], "к ответу ПК лента уже стоит")
        XCTAssertEqual(server.log, ["GET /api/chat/status/c1?known=t1"])
        XCTAssertEqual(app.thread.map(\.text), ["вопрос", "с диска"])
        XCTAssertEqual(app.threadState, .loaded)
        XCTAssertEqual(app.chatMeta["c1"]?.sendable?["searchMode"] as? String, "forced")
        cache.clear()
        cache.flush()
    }

    /// Сессию продолжили на ПК: новое встаёт поверх копии и ложится на диск с новой меткой.
    @MainActor
    func testChangedSessionReplacesTheCopy() async throws {
        let cache = SiteCache(root: folder())
        var sendable: [String: Any]? = [:]
        weak var watched: AppModel?
        let fresh = chat("с ПК", overrides: ["searchMode": "disabled"])
        let (app, _) = try app(cache) { _, _, _ in
            sendable = watched?.chatMeta["c1"]?.sendable
            return ["chat_id": "c1", "is_generating": false, "chat": fresh, "tag": "t2"]
        }
        watched = app
        cache.put(["tag": "t1", "chat": chat("с диска", overrides: ["searchMode": "forced"])], as: SiteCache.chat("c1"))
        cache.flush()
        app.activeChatID = "c1"
        await app.loadThread()
        XCTAssertNil(sendable, "параметры с диска до сверки не уходят: они затёрли бы сохранённые на ПК")
        XCTAssertEqual(app.thread.map(\.text), ["вопрос", "с ПК"])
        XCTAssertEqual(app.chatMeta["c1"]?.sendable?["searchMode"] as? String, "disabled")
        cache.flush()
        XCTAssertEqual(cache.json(SiteCache.chat("c1"))?["tag"] as? String, "t2")
        app.dropPhoneSession("c1")
        cache.flush()
        XCTAssertNil(cache.json(SiteCache.chat("c1")), "удалённая сессия с диска уходит")
        cache.clear()
        cache.flush()
    }

    /// Последние сессии готовятся заранее, открытие руками их уже не ждёт.
    @MainActor
    func testRecentSessionsAreWarmed() async throws {
        let cache = SiteCache(root: folder())
        let answer = chat("ответ")
        let (app, server) = try app(cache) { _, _, _ in ["chat_id": "c1", "is_generating": false, "chat": answer, "tag": "t1"] }
        app.phase = .ready
        await app.warmThreads()
        XCTAssertEqual(app.threadCache["c1"]?.map(\.text), ["вопрос", "ответ"])
        XCTAssertTrue(app.thread.isEmpty, "на экран заранее ничего не ставится")
        await app.warmThreads()
        XCTAssertEqual(server.log.count, 1)
        cache.clear()
        cache.flush()
    }

    /// Фото не пересылается, пока оно то же самое; снятое или новое фото прежним не подменяется.
    func testAvatarIsKeptByTag() throws {
        let known = User(id: 1, username: "u", avatar: "data:фото", displayName: nil, avatarTag: "a1")
        func answer(_ user: String) throws -> User {
            var auth = try JSONDecoder().decode(AuthResponse.self, from: Data(#"{"token":"t","user":{"id":1,"username":"u",\#(user)}}"#.utf8))
            auth.keepAvatar(of: known)
            return auth.user
        }
        XCTAssertEqual(try answer(#""avatar_unchanged":true,"avatar_tag":"a1""#), known)
        XCTAssertEqual(try answer(#""avatar":"","avatar_tag":"a0""#).avatar, "")
        XCTAssertNil(try answer(#""avatar_tag":"a2""#).avatar)
    }

    /// Настройки сверяются меткой один раз — при запуске; после правки они читаются целиком.
    @MainActor
    func testSettingsTagIsUsedOnce() async throws {
        let (app, server) = try app(SiteCache(root: nil)) { _, path, _ in
            path.hasSuffix("known=s1") ? ["ok": true, "unchanged": true, "tag": "s1"] : ["settings": ["model": "qwen"], "tag": "s2"]
        }
        app.settingsTag = "s1"
        app.settings = ServerSettings(json: ["settings": ["model": "прежняя"]])
        await app.loadSettings()
        XCTAssertEqual(app.settings.usualModel, "прежняя")
        await app.loadSettings()
        XCTAssertEqual(app.settings.usualModel, "qwen")
        XCTAssertEqual(server.log, ["GET /api/settings?known=s1", "GET /api/settings?known="])
    }

    /// Каталоги приходят порознь: ответ одного источника не трогает модели другого.
    @MainActor
    func testModelsOfOneSourceKeepTheOther() {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        app.take(models: ["models": [["id": "groq/a"], ["id": "claude/b"]]], local: false)
        app.take(models: ["raw": ["data": [["id": "qwen", "status": "loaded"]]]], local: true)
        XCTAssertEqual(app.models.map(\.id), ["qwen", "groq/a", "claude/b"])
        XCTAssertEqual(app.models.first?.loaded, true)
        app.take(models: nil, local: true)
        app.take(models: ["error": "нет связи"], local: true)
        XCTAssertEqual(app.models.count, 3, "молчание сервера моделей ничего не убирает")
        app.take(models: ["models": [[String: Any]]()], local: false)
        XCTAssertEqual(app.models.map(\.id), ["qwen"], "пустой каталог убирает только свои")
    }

    /// Действия под сообщениями спрашивают один признак, а не весь ход ответа.
    @MainActor
    func testAnsweringFollowsTheOpenSession() {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A"), ChatSummary(id: "b", title: "B")]
        app.activeChatID = "a"
        app.lives["b"] = AppModel.LiveState()
        XCTAssertFalse(app.answering, "отвечает другая сессия")
        app.activeChatID = "b"
        XCTAssertTrue(app.answering)
        app.lives["b"]?.phase = "Думает"
        XCTAssertTrue(app.answering)
        app.lives["b"] = nil
        XCTAssertFalse(app.answering)
    }

    // MARK: - «Агент»

    func testArchiveFollowsTheSessionAndStoresItAtRest() {
        let cache = SiteCache(root: nil), archive = AgentArchive()
        let item: (String, String) -> [String: Any] = { ["id": $0, "kind": "text", "text": $1] }
        archive.take(["type": "snapshot", "status": ["session": "s", "folder": "D:\\a", "busy": true, "queued": [["id": "u9"]]] as [String: Any],
                      "items": [item("t1.0", "раз")]], into: cache)
        archive.take(["type": "items", "items": [item("t1.0", "раз, два"), item("t2.0", "три")]], into: cache)
        archive.take(["type": "live", "text": "слово"], into: cache)
        let saved = archive.current()
        XCTAssertEqual((saved["items"] as? [[String: Any]])?.compactMap { $0["text"] as? String }, ["раз, два", "три"])
        let status = saved["status"] as? [String: Any]
        XCTAssertEqual(status?["busy"] as? Bool, false)
        XCTAssertEqual((status?["queued"] as? [Any])?.count, 0)
        archive.take(["type": "items", "items": (0..<400).map { item("x\($0)", "") }], into: cache)
        XCTAssertEqual((archive.current()["items"] as? [Any])?.count, AgentArchive.kept)
    }

    @MainActor
    func testFlagsFollowStatus() {
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        XCTAssertFalse(agent.ready)
        agent.receive(["type": "snapshot", "items": [[String: Any]](), "status": ["session": "s", "folder": "D:\\a", "busy": true]])
        XCTAssertTrue(agent.ready)
        XCTAssertTrue(agent.busy)
        XCTAssertEqual(agent.session, "s")
        agent.receive(["type": "status", "status": ["session": "s", "folder": "D:\\a", "busy": false, "undo": ["turn": 4]] as [String: Any]])
        XCTAssertFalse(agent.busy)
        XCTAssertEqual(agent.undoTurn, 4)
        agent.connected = false
        XCTAssertFalse(agent.ready)
    }

    /// За пределами раздела слова встают сразу: выводить их по шагам некому.
    @MainActor
    func testHiddenAgentShowsWordsAtOnce() {
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        agent.show()
        agent.receive(["type": "snapshot", "items": [[String: Any]](), "status": ["session": "s", "folder": "D:\\a", "busy": true]])
        agent.hide()
        agent.receive(["type": "live", "text": "Первые слова ответа"])
        XCTAssertEqual(agent.live.content.text, "Первые слова ответа")
        agent.receive(["type": "items", "items": [["id": "t1.0", "kind": "text", "text": "Первые слова ответа"]]])
        XCTAssertEqual(agent.live.content.text, "")
        XCTAssertEqual(agent.blocks.map(\.id), ["t1.0"])
        XCTAssertTrue(agent.wanted, "связь остаётся после ухода с раздела")
        agent.reset()
        XCTAssertFalse(agent.wanted)
    }

    #if canImport(SwiftUI)
    /// Снимок, сжатый сервером (`packed` в `server-rs/src/agent.rs`), читается тем же событием.
    func testPackedSnapshot() {
        let packed = "qlYqqSxIVbJSUCrOSywozsgvUdJRUCouSSwpLVayUqhWKk4tLs7MzwOrMFSq1VFQyixJzQXJRVcrZaaAxEsM9AxAurIz8yD81AqwKSUg2kpB6cLkC/suNl3Y"
            + "d2HThX0gE+D6DMnUB5gRmfqMydRnQqY+U1L0xdYCAA=="
        let event = APIClient.unpacked(["type": "snapshot", "packed": packed])
        XCTAssertEqual((event?["status"] as? [String: Any])?["session"] as? String, "s1")
        XCTAssertEqual((event?["items"] as? [[String: Any]])?.last?["text"] as? String, "Готово")
        XCTAssertEqual(APIClient.unpacked(["type": "live", "text": "а"])?["text"] as? String, "а")
        XCTAssertNil(APIClient.unpacked(["type": "snapshot", "packed": "не то"]))
    }
    #endif
}
