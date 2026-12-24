import XCTest
@testable import LLMChat

/// Актёры, заметки и закрепления.
final class ActorsContextTests: XCTestCase {
    private let raw: [String: Any] = [
        "id": "p1", "version": 3, "name": "Капитан", "description": "Море", "greeting": "На борт!", "cover": "", "model_id": "qwen4-35b-a3b",
        "config": ["systemPrompt": "Ты капитан.", "temperature": 0.9, "max_tokens": 500, "stop": ["", "СТОП"], "лишнее": 1] as [String: Any],
        "image_settings": ["model": "anima", "steps": 30] as [String: Any],
    ]

    func testActorRoundTrip() {
        guard let actor = ActorPreset(json: raw) else { return XCTFail("пресет не разобран") }
        XCTAssertNil(actor.problem)
        let body = actor.payload(tab: "ios")
        let config = body["config"] as? [String: Any]
        XCTAssertEqual(config?["systemPrompt"] as? String, "Ты капитан.")
        XCTAssertEqual(config?["max_tokens"] as? Int, -1)
        XCTAssertEqual(config?["stop"] as? [String], ["СТОП"])
        XCTAssertNil(config?["лишнее"], "сервер отвергает незнакомые поля")
        XCTAssertEqual((body["image_settings"] as? [String: Any])?["steps"] as? Int, 30, "настройки картинок не теряются")
        XCTAssertEqual(actor.copy.id, "")
        XCTAssertEqual(actor.copy.name, "Капитан (копия)")
        var changed = actor
        changed.prompt = "Другой"
        XCTAssertNotEqual(changed, actor)
        changed.name = "  "
        XCTAssertNotNil(changed.problem)
    }

    func testNewActorTakesModelSettings() {
        let settings = ServerSettings(json: ["model_configs": ["qwen4-35b-a3b": ["temperature": 0.3]]])
        let actor = ActorPreset(model: "qwen4-35b-a3b", settings: settings)
        XCTAssertEqual((actor.config["temperature"] as? NSNumber)?.doubleValue, 0.3)
        XCTAssertNotNil(actor.config["searchMode"])
        XCTAssertNil(actor.config["repeat_last_n"])
        let claude = ActorPreset(model: "claude/x", settings: ServerSettings(json: ["model_configs": ["claude/x": ["reasoning_strength": "max"]]]))
        XCTAssertEqual(claude.config["reasoning_strength"] as? String, "xhigh", "уровня max у пресета нет")
    }

    @MainActor
    func testActorStartsNewSession() async {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A")]
        app.activeChatID = "a"
        guard let actor = ActorPreset(json: raw) else { return XCTFail("пресет не разобран") }
        app.start(actor)
        XCTAssertNil(app.activeChatID)
        XCTAssertEqual(app.activeModelID, "qwen4-35b-a3b")
        XCTAssertEqual(app.activeModelName, "Капитан")
        XCTAssertEqual(app.activeActor?.greeting, "На борт!")
        XCTAssertEqual((app.activeConfig["temperature"] as? NSNumber)?.doubleValue, 0.9)
        let body = ChatConfig.payload(chatID: "c", model: app.activeModelID, settings: app.settings, overrides: app.draftOverrides,
                                      branch: "main", serverURL: nil, message: "", messageID: "")
        XCTAssertEqual(body["system_prompt"] as? String, "Ты капитан.")
        await app.selectModel("claude/x")
        XCTAssertNil(app.activeActor?.name, "со сменой модели актёр уходит")
        XCTAssertTrue(app.draftOverrides.isEmpty)
    }

    func testContextState() {
        let info = CompactInfo(json: [
            "version": 7, "branch_id": "b2", "auto_compact": true, "suggest_notes": false, "covered_count": 4, "message_count": 20,
            "notes": [["id": "n1", "text": "Едем в мае", "status": "active"],
                      ["id": "n2", "text": "Едем в июне", "status": "pending", "source_quote": "в июне", "replace_id": "n1"]],
            "pins": [["id": "m1", "text": "Билеты", "role": "user"]],
            "compression": ["text": "", "format": 2, "annotation": "Важно: бюджет",
                            "blocks": [["id": "b", "text": "Обсудили маршрут", "sources": [["id": "m0", "offset": 0, "length": 10]],
                                        "anchors": [["message_id": "m0", "quote": "через Казань", "kind": "x"]]]]] as [String: Any],
        ])
        XCTAssertTrue(info.onServer)
        XCTAssertEqual(info.branch, "b2")
        XCTAssertFalse(info.suggest)
        XCTAssertEqual(info.notes.map(\.id), ["n1"])
        XCTAssertEqual(info.pending.first?.replaces, "n1")
        XCTAssertEqual(info.pins.first?.isUser, true)
        XCTAssertEqual(info.blocks.first?.quotes, ["через Казань"])
        XCTAssertEqual(info.annotation, "Важно: бюджет")
    }
}
