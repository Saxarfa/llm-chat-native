import XCTest
@testable import LLMChat

/// Сценарии без API, диска и модели. Неотправленный вопрос остаётся в своей сессии.
final class ChatQueueTests: XCTestCase {
    @MainActor private func fixture() -> AppModel {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A", modelID: "m"), ChatSummary(id: "b", title: "B", modelID: "m")]
        app.activeChatID = "a"
        app.threadChatID = "a"
        app.threadState = .loaded
        app.chatMeta["a"] = ChatMeta(overrides: [:], branch: "main")
        app.enqueue("x", attachments: [])
        return app
    }

    @MainActor func testSwitchBeforeQueueTaskStarts() async {
        let app = fixture()
        let original = app.activeQueue
        app.runQueue()
        app.activeChatID = "b"
        await Task.yield()
        XCTAssertEqual(app.queued["a"], original)
        XCTAssertTrue(app.activeQueue.isEmpty)
        XCTAssertNil(app.queueDestination)
        XCTAssertTrue(app.lives.isEmpty)
    }

    @MainActor func testMetadataChangeDoesNotDiscardMessages() async {
        let app = fixture()
        let read = app.chatSync.read("a", cached: false)
        app.chatSync.metadataChanged("a")
        app.chatMeta["a"]?.overrides = ["searchMode": "disabled"]
        let chat: [String: Any] = ["id": "a", "title": "old", "model_id": "old",
                                   "messages": [["role": "user", "content": "x", "id": "id1"]]]
        XCTAssertTrue(app.chatSync.acceptsHistory(read))
        await app.apply(chat: chat, to: "a", tag: "old", metadata: read.metadata)
        XCTAssertEqual(app.thread.first?.rawID, "id1")
        XCTAssertEqual(app.activeChat?.title, "A")
        XCTAssertEqual(app.activeModelID, "m")
        XCTAssertEqual(app.chatMeta["a"]?.overrides["searchMode"] as? String, "disabled")
        XCTAssertEqual(app.chatSync.read("a", cached: true).known, "")
    }

    @MainActor func testQueueWaitsForStatusAndFinalMessage() async {
        let app = fixture()
        XCTAssertEqual(app.queueDestination, "a")
        app.checkingThread["a"] = UUID()
        XCTAssertNil(app.queueDestination)
        app.checkingThread["a"] = nil
        app.settling["a"] = AppModel.LiveState()
        XCTAssertNil(app.queueDestination)
        app.dropSettled("a")
        app.branchBusy = true
        XCTAssertNil(app.queueDestination)
        app.branchBusy = false
        app.forgetChatState("a")
        XCTAssertTrue(app.activeQueue.isEmpty)
        XCTAssertNil(app.queueDestination)
    }

    @MainActor func testFailedQuestionAcknowledgedOnlyOnItsBranch() async throws {
        let app = fixture()
        app.queued["a"]?[0].failed = true
        let item = try XCTUnwrap(app.activeQueue.first)
        let message = ["id": item.messageID, "role": "user", "content": "x"]
        let chat: [String: Any] = ["id": "a", "active_branch_id": "other", "messages": [message]]
        await app.apply(chat: chat, to: "a", generating: true)
        app.retryQueued(item)
        XCTAssertEqual(app.activeQueue, [item])
        await app.apply(chat: ["id": "a", "messages": [message]], to: "a")
        XCTAssertEqual(app.activeQueue, [item])
        await app.apply(chat: ["id": "a", "messages": [message]], to: "a", generating: true)
        XCTAssertTrue(app.activeQueue.isEmpty)
    }

    /// Ответ, оборванный ошибкой, стоит на месте, пока не придёт сохранённый; без текста держать нечего.
    @MainActor func testBrokenAnswerStaysUntilTheSavedOne() {
        let app = fixture()
        for text in ["написанное", ""] {
            var live = AppModel.LiveState()
            live.text = text
            app.lives["a"] = live
            app.finish("a", chat: nil, error: "Сбой", notify: true)
            XCTAssertNil(app.lives["a"])
            XCTAssertEqual(app.settling["a"] != nil, !text.isEmpty)
            app.dropSettled("a")
        }
    }

    /// Вывод по шагам показывает тот же текст, что и отсчёт с начала; дописанный знак склеивается с прежним.
    @MainActor func testRevealCountsFromTheShownPlace() {
        let content = LiveText()
        var whole = ""
        for piece in ["Привет", ", мир 👩", "\u{200D}🚀 и", " e", "\u{301}то всё 🇰", "🇿 конец"] {
            whole += piece
            content.receive(whole)
            XCTAssertEqual(content.sourceCount, whole.count)
            for count in [max(0, content.shownCount), whole.count - 2, whole.count - 1] where count >= max(0, content.shownCount) {
                content.reveal(count)
                XCTAssertEqual(content.text, String(whole.prefix(count)))
            }
        }
        content.reveal(whole.count)
        XCTAssertEqual(content.text, whole)
    }

    /// Сноски, вписанные в середину показанного, конец ответа назад не отматывают.
    @MainActor func testCitationsDoNotRewind() {
        let content = LiveText()
        let first = "Москва — столица России, в ней живёт около тринадцати миллионов человек", tail = ". Второе предложение длиннее первого, и оно тоже уже на экране"
        content.receive(first + tail + ", а это ещё нет")
        content.reveal((first + tail).count)
        content.receive(first + " [1, 2]" + tail + ", а это ещё нет")
        XCTAssertEqual(content.shownCount, (first + " [1, 2]" + tail).count)
        content.receive("Совсем другой текст")
        XCTAssertEqual(content.shownCount, (first + " [1, 2]" + tail).count, "искать негде — вывод прижмёт число к длине")
    }

    /// Удаление сообщения не меняет имена остальных в ленте; номер — только у повтора.
    func testFeedNamesDoNotDependOnThePlace() {
        let list = ["u1", "a1", "u2", "u2"].map { ChatMessage(id: $0, role: $0.hasPrefix("u") ? "user" : "assistant", content: $0) }
        let feed = FeedMessage.build(from: list)
        XCTAssertEqual(feed.map(\.id), ["u1", "a1", "u2", "3-u2"])
        XCTAssertEqual(FeedMessage.build(from: Array(list.dropFirst()), reusing: feed).map(\.id), ["a1", "u2", "2-u2"])
    }

    /// Диктовка дописывает к набранному, а правку, сделанную во время записи, не затирает.
    func testDictationKeepsTyping() {
        var field = DictationField("Привет,")
        XCTAssertEqual(field.hear("как", now: "Привет,"), "Привет, как")
        XCTAssertEqual(field.hear("как дела", now: "Привет, как"), "Привет, как дела")
        // Дописали в конец: слова встают на своё место перед дописанным.
        XCTAssertEqual(field.hear("как дела сегодня", now: "Привет, как дела!"), "Привет, как дела сегодня!")
        // Исправили посреди продиктованного: дальше идут только новые слова.
        XCTAssertEqual(field.hear("как дела сегодня вечером", now: "Привет, как твои дела сегодня!"),
                       "Привет, как твои дела сегодня! вечером")
        // Стёрли всё.
        XCTAssertEqual(field.hear("как дела сегодня вечером пока", now: ""), "пока")
    }
}
