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
}
