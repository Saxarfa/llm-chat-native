import XCTest
@testable import LLMChat

/// Поиск по переписке, папки и корзина.
final class SessionLibraryTests: XCTestCase {
    private func local(_ id: String, _ texts: [String], changed: Double = 1) -> LocalChat {
        let messages = texts.enumerated().map { index, text -> [String: Any] in
            ["id": "\(id)-\(index)", "role": index % 2 == 0 ? "user" : "assistant", "content": text]
        }
        return LocalChat(id: id, title: "Сессия \(id)", model: "phone/m.gguf", messages: messages, overrides: [:], created: 1,
                         serverUpdatedAt: 0, changed: changed, dirty: true)
    }

    func testLocalSearchFoldsAndCuts() {
        let long = String(repeating: "слово ", count: 40) + "Ёлка в лесу " + String(repeating: "хвост ", count: 60)
        let found = ChatMatch.local("елка", in: [local("a", ["нет", long]), local("b", ["ЁЛКА"], changed: 5)])
        XCTAssertEqual(found.map(\.chatID), ["b", "a"], "свежая сессия первой")
        XCTAssertEqual(found.last?.messageID, "a-1")
        XCTAssertTrue(found.last?.snippet.contains("Ёлка в лесу") == true)
        XCTAssertTrue(found.last?.snippet.hasPrefix("…") == true && found.last?.snippet.hasSuffix("…") == true)
        XCTAssertTrue(ChatMatch.local("  ", in: [local("a", ["текст"])]).isEmpty)
        var hidden = local("temp_phone_1", ["елка"])
        hidden.dirty = false
        XCTAssertTrue(ChatMatch.local("елка", in: [hidden]).isEmpty, "«Инкогнито» не ищется")
    }

    func testServerMatch() {
        let match = ChatMatch(json: ["chat_id": "c", "title": "Новый чат", "branch_id": "b2", "branch_name": "Вторая",
                                     "message_id": "m", "role": "user", "snippet": "две\n строки"])
        XCTAssertEqual(match?.title, "Новая сессия")
        XCTAssertEqual(match?.branchID, "b2")
        XCTAssertEqual(match?.snippet, "две строки")
        XCTAssertNil(ChatMatch(json: ["title": "без сессии"])?.id)
    }

    @MainActor
    func testFoldersGroupSessions() throws {
        let app = AppModel(preview: .chat)
        app.folders = [ChatFolder(id: "f", name: "Работа")]
        let raw = #"[{"id":"a","title":"A","folder_id":"f"},{"id":"b","title":"B","folder_id":"gone"},{"id":"c","title":"C","folder_id":null},{"id":"d","title":"D","folder_id":"f","pinned":true}]"#
        app.chats = try JSONDecoder().decode([ChatSummary].self, from: Data(raw.utf8))
        XCTAssertEqual(app.chats(in: app.folders[0]).map(\.id), ["a"])
        XCTAssertEqual(app.looseChats.map(\.id), ["b", "c"], "сессии удалённой папки остаются на виду")
    }

    func testTrashRow() {
        let item = TrashedChat(json: ["id": "c", "title": "Поход", "deletedAt": 1_700_000_000_000, "message_count": 4])
        XCTAssertEqual(item?.count, 4)
        XCTAssertEqual(item?.deletedAt, 1_700_000_000_000)
    }
}
