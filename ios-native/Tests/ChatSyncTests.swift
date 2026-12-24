import XCTest
@testable import LLMChat

/// Как `readChatSnapshot` и `queuedAcknowledgement` на сайте. Только локальные снимки.
final class ChatSyncTests: XCTestCase {
    func testFreshWordInvalidatesOnlyLivePart() {
        var sync = ChatSync()
        let first = sync.read("a", cached: false)
        let other = sync.read("b", cached: false)
        sync.chunk("a")
        XCTAssertTrue(sync.acceptsHistory(first))
        XCTAssertFalse(sync.acceptsStream(first))
        XCTAssertTrue(sync.acceptsStream(other))
        let second = sync.read("a", cached: false)
        XCTAssertFalse(sync.current(first))
        sync.change("a", stream: true)
        XCTAssertFalse(sync.acceptsHistory(second))
        XCTAssertFalse(sync.acceptsStream(second))
        XCTAssertTrue(sync.acceptsHistory(other))
    }

    func testTagCannotOutliveItsHistory() {
        var sync = ChatSync()
        let old = sync.change("a")
        let current = sync.change("a")
        sync.remember("a", history: current, tag: "new")
        sync.remember("a", history: old, tag: "old")
        XCTAssertFalse(sync.matches("a", history: old))
        XCTAssertEqual(sync.read("a", cached: true).known, "new")
        XCTAssertEqual(sync.read("a", cached: false).known, "")
        sync.change("a")
        let pending = sync.read("a", cached: true)
        XCTAssertEqual(pending.known, "")
        sync.forget("a")
        sync.remember("a", history: pending.history, tag: "late")
        XCTAssertEqual(sync.read("a", cached: true).known, "")
        XCTAssertFalse(sync.current(pending))
    }

    func testUnchangedRequiresStoredTagAndStillHasStream() throws {
        let body: [String: Any] = ["chat_id": "a", "is_generating": true, "tag": "rev", "unchanged": true,
                                   "snapshot": ["text": "x"]]
        let valid = try XCTUnwrap(ChatSnapshot(status: body, id: "a", known: "rev"))
        XCTAssertNil(valid.chat)
        XCTAssertEqual(valid.live["text"] as? String, "x")
        XCTAssertTrue(valid.generating)
        XCTAssertNil(ChatSnapshot(status: body, id: "a"))
        XCTAssertNil(ChatSnapshot(status: body, id: "a", known: "other"))
        XCTAssertNil(ChatSnapshot(status: body, id: "b", known: "rev"))
        XCTAssertNil(ChatSnapshot(status: ["is_generating": false, "chat": ["id": "a"]], id: "a"))
        XCTAssertNotNil(ChatSnapshot(status: ["is_generating": false, "chat": ["id": "a", "messages": []]], id: "a"))
    }

    func testLostPostNeedsServerMessageAndMatchingBranch() throws {
        let user = ["role": "user", "id": "q"]
        let reply = ["role": "assistant", "id": "r"]
        func read(_ messages: [[String: String]], generating: Bool = false) throws -> ChatSnapshot {
            let chat: [String: Any] = ["id": "a", "active_branch_id": "other", "messages": messages]
            return try XCTUnwrap(ChatSnapshot(status: ["chat": chat, "is_generating": generating], id: "a"))
        }
        XCTAssertFalse(try read([reply], generating: true).accepted(message: "r", branch: "other"))
        XCTAssertFalse(try read([reply, user]).accepted(message: "q", branch: "other"))
        XCTAssertFalse(try read([user, reply]).accepted(message: "q", branch: "main"))
        XCTAssertTrue(try read([user], generating: true).accepted(message: "q", branch: "other"))
        XCTAssertTrue(try read([user, reply]).accepted(message: "q", branch: "other"))
    }

    func testIncompleteCatalogKeepsOnlyUnavailableServices() {
        let old = ["local", "aistudio/gemini-helium", "claude/m", "chatgpt/g", "phone/file",
                   "aistudio/gemini-4-argon", "aistudio/gemini-3.5-flash-lite"].map {
            ModelOption(id: $0, name: $0, group: ChatConfig.group(of: $0), loaded: false)
        }
        let fallback = ModelOption.refreshed([old[0]], previous: old, local: true, studio: true, hosted: false)
        XCTAssertEqual(fallback.map(\.id), ["local", "claude/m", "chatgpt/g"])
        XCTAssertEqual(ModelOption.refreshed([], previous: old, local: true, studio: false, hosted: true).map(\.id), ["aistudio/gemini-helium"])
        XCTAssertTrue(ModelOption.refreshed([], previous: old, local: true, studio: true, hosted: true).isEmpty)
    }

    func testRetiredNanoStopsStayOutOfRequests() {
        for id in ["aistudio/gemini-nano-banana-3", ChatParameters.omni12] {
            var settings = ServerSettings()
            settings.modelConfigs[id] = ["nano_stop_sequences": ["x"], "nano_max_output_tokens": 123, "nano_video_task": "edit"]
            let request = ChatConfig.payload(chatID: "test", model: id, settings: settings, overrides: nil,
                                             branch: "b", serverURL: nil, message: "", messageID: "q")
            let config = ChatConfig.dict(request["settings"])
            XCTAssertNil(config["nano_stop_sequences"])
            XCTAssertEqual(config["nano_max_output_tokens"] as? Int, id == ChatParameters.omni12 ? 123 : nil)
            XCTAssertEqual(config["nano_video_task"] as? String, "edit")
            XCTAssertEqual(request["expected_branch_id"] as? String, "b")
        }
    }
}
