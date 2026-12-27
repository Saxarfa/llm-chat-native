import XCTest
@testable import LLMChat

/// Ничего не теряется и не откатывается: название и модель с сайта, черновики сессий, роль актёра, итог ответа.
final class SessionSafetyTests: XCTestCase {
    private func local(title: String, model: String, serverTitle: String?, serverModel: String?) -> LocalChat {
        LocalChat(id: "c", title: title, model: model, messages: [], overrides: [:], created: 1, serverUpdatedAt: 100,
                  changed: 2, dirty: true, serverTitle: serverTitle, serverModel: serverModel)
    }

    // MARK: - Название и модель

    func testServerNameWinsUntilChangedHere() {
        var chat = local(title: "Поход", model: "a", serverTitle: "Поход", serverModel: "a")
        chat.meetServer(title: "Горы", model: "b")
        XCTAssertEqual(chat.title, "Горы")
        XCTAssertEqual(chat.model, "b")

        chat = local(title: "Мой поход", model: "phone/m.gguf", serverTitle: "Поход", serverModel: "a")
        chat.meetServer(title: "Горы", model: "b")
        XCTAssertEqual(chat.title, "Мой поход")
        XCTAssertEqual(chat.model, "phone/m.gguf")
        XCTAssertEqual(chat.serverTitle, "Горы")
        XCTAssertEqual(chat.serverModel, "b")
    }

    func testOldCopyTakesServerName() {
        var chat = local(title: "Старое", model: "a", serverTitle: nil, serverModel: nil)
        chat.meetServer(title: "Новое", model: "b")
        XCTAssertEqual(chat.title, "Новое")
        XCTAssertEqual(chat.model, "b")
        let back = LocalChat(json: chat.json)
        XCTAssertEqual(back?.serverTitle, "Новое")
        XCTAssertEqual(back?.serverModel, "b")
    }

    /// «Новый чат» сервера на экране — «Новая сессия». Обратно уходит серверное: другое он счёл бы заданным вручную.
    func testEmptyTitleIsNotRenamed() {
        var chat = local(title: "Новая сессия", model: "a", serverTitle: "Новый чат", serverModel: "a")
        XCTAssertEqual(chat.titleForServer, "Новый чат")
        chat.meetServer(title: "Новая сессия", model: nil)
        XCTAssertEqual(chat.titleForServer, "Новый чат")
        chat.title = "Своё"
        XCTAssertEqual(chat.titleForServer, "Своё")
    }

    // MARK: - Черновики

    @MainActor
    func testDraftBelongsToItsSession() {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A"), ChatSummary(id: "b", title: "B")]
        app.activeChatID = "a"
        app.composerText = "для A"
        app.draftAttachments = [DraftAttachment(name: "a.md", dataURL: "data:text/markdown;base64,", kind: .markdown)]
        app.activeChatID = "b"
        XCTAssertEqual(app.composerText, "")
        XCTAssertTrue(app.draftAttachments.isEmpty)
        app.composerText = "для B"
        app.activeChatID = "a"
        XCTAssertEqual(app.composerText, "для A")
        XCTAssertEqual(app.draftAttachments.map(\.name), ["a.md"])
        app.forgetChatState("a")
        XCTAssertEqual(app.composerText, "")
    }

    @MainActor
    func testEditingKeepsDraft() {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A"), ChatSummary(id: "b", title: "B")]
        app.activeChatID = "a"
        app.composerText = "черновик"
        app.editing = FeedMessage(id: "0-u", rawID: "u", isUser: true, text: "вопрос", blocks: [], reasoning: "", model: "",
                                  attachments: [], arts: [])
        XCTAssertEqual(app.composerText, "вопрос")
        app.composerText = "правка"
        app.editing = nil
        XCTAssertEqual(app.composerText, "черновик")
        app.editing = FeedMessage(id: "0-u", rawID: "u", isUser: true, text: "вопрос", blocks: [], reasoning: "", model: "",
                                  attachments: [], arts: [])
        app.activeChatID = "b"
        XCTAssertNil(app.editing)
        XCTAssertEqual(app.composerText, "")
    }

    @MainActor
    func testIncognitoTakesTypedText() {
        let app = AppModel(preview: .chat)
        app.activeChatID = nil
        app.composerText = "вопрос"
        app.toggleIncognito()
        XCTAssertEqual(app.composerText, "вопрос")
        app.toggleIncognito()
        XCTAssertEqual(app.composerText, "вопрос")
    }

    @MainActor
    func testDraftsSurviveRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = ComposerDrafts()
        first.open("pc-1", root: root)
        first.setText("текст", for: "a")
        let file = DraftAttachment(name: "заметки.md", dataURL: "data:text/markdown;base64,0YI=", kind: .markdown, tokens: 7)
        first.setAttachments([file], for: "a")
        first.setText("тайна", for: ComposerDrafts.temporary)
        first.flush()
        // Файл вложения пишется вне главного потока.
        let written = root.appendingPathComponent("pc-1").appendingPathComponent(file.id.uuidString + ".txt")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: written.path) { try await Task.sleep(nanoseconds: 20_000_000) }

        let second = ComposerDrafts()
        second.open("pc-1", root: root)
        XCTAssertEqual(second.text("a"), "текст")
        XCTAssertEqual(second.attachments("a"), [file])
        XCTAssertEqual(second.attachments("a").first?.dataURL, file.dataURL)
        XCTAssertEqual(second.attachments("a").first?.tokens, 7)
        XCTAssertEqual(second.text(ComposerDrafts.temporary), "", "«Инкогнито» на диск не пишется")
        second.open("pc-2", root: root)
        XCTAssertEqual(second.text("a"), "", "у другого аккаунта свои черновики")
        second.open("pc-1", root: root, now: Date().addingTimeInterval(ComposerDrafts.lifetime + 60))
        XCTAssertEqual(second.text("a"), "")

        second.open("pc-1", root: root)
        second.setAttachments([], for: "a")
        second.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: written.path), "файл убранного вложения удаляется")
        second.forget()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pc-1").path))
    }

    /// Вопрос, который не ушёл, переживает и выгрузку приложения, и истёкший вход — вместе с вложениями, названием новой
    /// сессии и её поиском.
    @MainActor
    func testUnsentQuestionSurvivesRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func start() throws -> AppModel {
            let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
            app.serverURL = URL(string: "http://pc.test:8000")
            app.user = try JSONDecoder().decode(User.self, from: Data(#"{"id":1,"username":"qa","display_name":"QA"}"#.utf8))
            app.openDrafts(root: root)
            app.phase = .ready
            return app
        }
        let app = try start()
        app.api = StubServer { _, _, _ in throw APIError(status: 0, message: "нет связи") }.api
        app.draftModel = "qwen"
        app.draftOverrides = ["searchMode": "disabled"]
        let file = DraftAttachment(name: "заметки.md", dataURL: "data:text/markdown;base64,0YI=", kind: .markdown, tokens: 7)
        let sent = await app.send("не потеряй", attachments: [file])
        XCTAssertTrue(sent)
        let id = try XCTUnwrap(app.activeChatID)
        let question = try XCTUnwrap(app.queued[id]?.first)
        app.drafts.flush()
        let written = root.appendingPathComponent("pc.test-8000-1").appendingPathComponent(file.id.uuidString + ".txt")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: written.path) { try await Task.sleep(nanoseconds: 20_000_000) }

        let next = try start()
        XCTAssertEqual(next.queued[id]?.map(\.text), ["не потеряй"])
        XCTAssertEqual(next.queued[id]?.first?.failed, true, "сам он не уходит")
        XCTAssertEqual(next.queued[id]?.first?.messageID, question.messageID, "ПК узнает уже принятый")
        XCTAssertEqual(next.queued[id]?.first?.attachments, [file])
        XCTAssertEqual(next.queued[id]?.first?.attachments.first?.dataURL, file.dataURL)
        let row = next.unsentSessions(besides: []).first
        XCTAssertEqual(row?.id, id)
        XCTAssertEqual(row?.title, "не потеряй")
        XCTAssertEqual(row?.modelID, "qwen")
        XCTAssertEqual(next.chatMeta[id]?.overrides["searchMode"] as? String, "disabled")
        XCTAssertTrue(next.unsentSessions(besides: [id]).isEmpty)

        await next.logout(forget: false)
        XCTAssertTrue(next.queued.isEmpty)
        let again = try start()
        XCTAssertEqual(again.queued[id]?.count, 1, "истёкший вход вопрос не стирает")
        again.queued[id] = nil
        again.drafts.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: written.path))
        let last = try start()
        XCTAssertTrue(last.queued.isEmpty)
        last.drafts.forget()
    }

    // MARK: - Актёр

    private let model = "claude/claude-opus-5-6"
    private var actor: [String: Any] {
        [model: ["systemPrompt": "Ты — капитан.", "reasoning_strength": "high"] as [String: Any], "searchMode": "disabled",
         "workspacePreset": ["id": "p", "name": "Капитан", "model_id": model] as [String: Any]]
    }

    private func payload(_ overrides: [String: Any], settings: ServerSettings = ServerSettings(), model chosen: String? = nil) -> [String: Any] {
        ChatConfig.payload(chatID: "c", model: chosen ?? model, settings: settings, overrides: overrides, branch: "main",
                           serverURL: nil, message: "", messageID: "")
    }

    func testSearchDefaultStaysWithTheQuestion() {
        var settings = ServerSettings()
        settings.shared["searchMode"] = "forced"
        let first = payload([:], settings: settings)
        let saved = ChatConfig.dict(first["overrides"])
        XCTAssertEqual(saved["searchMode"] as? String, "forced")
        settings.shared["searchMode"] = "disabled"
        XCTAssertEqual(payload(saved, settings: settings)["search_mode"] as? String, "forced")
        XCTAssertEqual(payload(actor, settings: settings)["search_mode"] as? String, "disabled")
        let unchecked = ChatConfig.payload(chatID: "c", model: model, settings: settings, overrides: nil, branch: "main",
                                           serverURL: nil, message: "QA", messageID: "q")
        XCTAssertNil(unchecked["overrides"])
    }

    func testActorKeepsRole() {
        XCTAssertEqual(payload(actor)["system_prompt"] as? String, "Ты — капитан.")
        XCTAssertEqual((payload(actor)["settings"] as? [String: Any])?["reasoning_strength"] as? String, "high")
        // Правки обычного чата с сайта по-прежнему не действуют.
        var plain = actor
        plain["workspacePreset"] = nil
        XCTAssertNotEqual(payload(plain)["system_prompt"] as? String, "Ты — капитан.")
        XCTAssertNotEqual(payload(actor, model: "qwen4-35b-a3b")["system_prompt"] as? String, "Ты — капитан.")
    }

    func testQuickLevelBeatsActor() {
        let settings = PanelEntry(modelID: model, level: "low").applying(to: ServerSettings())
        let body = payload(actor, settings: settings)
        XCTAssertEqual((body["settings"] as? [String: Any])?["reasoning_strength"] as? String, "low")
        XCTAssertEqual(body["system_prompt"] as? String, "Ты — капитан.")
    }

    func testActorLeavesWithModel() {
        XCTAssertTrue(ChatConfig.withoutActor(actor).isEmpty)
        XCTAssertEqual(ChatConfig.withoutActor(["searchMode": "forced"])["searchMode"] as? String, "forced")
    }

    // MARK: - Модель новой сессии

    @MainActor
    func testNewSessionStartsWithDefaultModel() async {
        let app = AppModel(preview: .chat)
        app.activeChatID = nil
        app.settings = ServerSettings(json: ["settings": ["model": "qwen4-35b-a3b"]])
        app.chats = [ChatSummary(id: "a", title: "A", modelID: model)]
        app.draftModel = ""
        XCTAssertEqual(app.activeModelID, "qwen4-35b-a3b")
        await app.selectModel(model)
        XCTAssertEqual(app.activeModelID, model)
        app.activeChatID = "a"
        app.activeChatID = nil
        XCTAssertEqual(app.activeModelID, "qwen4-35b-a3b", "выбор прошлой новой сессии не остаётся")
    }

    // MARK: - Файлы вопроса

    func testSentFileIsFound() {
        let messages: [[String: Any]] = [
            ["id": "u1", "attachments": [["name": "фото.jpg", "dataUrl": "data:image/jpeg;base64,AA=="],
                                         ["name": "a/b.swift", "dataUrl": "data:text/plain;base64,AQ=="]]],
            ["id": "u2", "attachments": [["name": "отчёт.pdf", "dataUrl": "data:text/markdown;base64,Ag=="]]],
        ]
        let code = ChatMessage.attachment(ChatMessage.attachmentKey(message: "u1", index: 1), in: messages)
        XCTAssertEqual(code?.name, "a_b.swift")
        XCTAssertEqual(code?.dataURL, "data:text/plain;base64,AQ==")
        XCTAssertEqual(ChatMessage.attachment("att:u2:0", in: messages)?.name, "отчёт.pdf.txt")
        XCTAssertNil(ChatMessage.attachment("att:u2:5", in: messages)?.name)
        XCTAssertNil(ChatMessage.attachment("att:u:0", in: messages)?.name)
    }

    // MARK: - Шаги ответа

    func testEveryFinishedToolIsShown() {
        let failed: [String: Any] = ["name": "web_search", "status": "error", "query": "погода", "error": "Нет сети"]
        let steps = WebStep.list([
            failed, ["name": "web_search", "status": "running", "query": "ещё идёт"],
            ["name": "remember_memory", "status": "completed", "result_count": 1],
            ["name": "search_knowledge", "status": "completed", "query": "договор", "result_count": 0],
            ["name": "generate_image", "status": "completed"],
        ] as [[String: Any]])
        XCTAssertEqual(steps.map(\.title), ["погода", "Сохранение в память", "договор"])
        XCTAssertEqual(steps.map(\.detail), ["Поиск в интернете", "", "Поиск в базе знаний"])
        XCTAssertEqual(steps.map(\.note), ["Нет сети", "Изменений: 1", "Найдено: 0"])
        XCTAssertEqual(steps.map(\.failed), [true, false, false])
        XCTAssertEqual(WebStep.heading(steps), "Ход ответа")
        XCTAssertEqual(WebStep.heading(WebStep.list([failed])), "Не удалось выполнить поиск")
        XCTAssertEqual(WebStep.heading([steps[1]]), "Сохранение в память")
    }

    // MARK: - Итог ответа

    func testUnfinishedAnswerIsMarked() {
        XCTAssertEqual(ChatMessage.outcome(["finishReason": "length"]), "Достигнут лимит ответа")
        XCTAssertEqual(ChatMessage.outcome(["stopped": true, "finishReason": "length"]), "Ответ остановлен")
        XCTAssertEqual(ChatMessage.outcome(["finishReason": "stop", "stopped": false]), "")
        XCTAssertEqual(ChatMessage.outcome(["finishReason": "content_filter"]), "Ответ оборван фильтром сервиса")
        XCTAssertEqual(ChatMessage.outcome(["error": "Сбой", "stopped": true]), "")
        let raw: [String: Any] = ["id": "a", "role": "assistant", "content": "x", "metrics": ["finishReason": "length"] as [String: Any]]
        XCTAssertEqual(FeedMessage.build(from: [ChatMessage(json: raw)]).first?.outcome, "Достигнут лимит ответа")
    }
}
