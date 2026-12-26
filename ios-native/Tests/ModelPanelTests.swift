import XCTest
@testable import LLMChat

/// Только синтетический каталог, без сети, ключей и загрузки GGUF.
final class ModelPanelTests: XCTestCase {
    private let qwen = "qwen4-35b-a3b"
    private let claude = "claude/opus"
    private let gemini = "gemini/gemini-helium"
    private let phone = PhoneModelID.make(file: "sample.gguf")

    private func catalog(_ prefs: [String: Any] = [:], query: String = "") -> PanelCatalog {
        PanelCatalog([qwen, claude, gemini, "groq/demo", phone].map {
            ModelOption(id: $0, name: $0, group: ChatConfig.group(of: $0), loaded: false)
        }, preferences: ModelPickerPreferences(prefs), query: query)
    }

    func testStandardListKeepsSiteModeAndSearch() {
        let blocks = ModelPanel().blocks
        let main = catalog(["favorites": [gemini]]).sections(blocks, current: qwen, recent: [])
        XCTAssertEqual(main["main"]?.map(\.modelID), [gemini, claude, qwen])
        let unified = catalog(["mode": "unified", "hiddenSources": ["groq"]])
        XCTAssertEqual(unified.sections(blocks, current: qwen, recent: [])["main"]?.map(\.modelID), [claude, qwen, gemini, phone])
        XCTAssertEqual(catalog(query: "GROQ").items.map(\.id), ["groq/demo"])
        XCTAssertTrue(catalog(["hidden": [claude]], query: "opus").items.isEmpty)
    }

    func testAutomaticBlocksRespectOrderAndDoNotRepeat() {
        let blocks: [PanelBlock] = [.init(.current), .init(.favorites), .init(.recent), .init(.cloud), .init(.phone), .init(.all)]
        let prefs = catalog(["favorites": [qwen, claude]])
        let sections = prefs.sections(blocks, current: qwen, recent: ["missing", claude, qwen, "groq/demo"])
        XCTAssertEqual(sections["current"]?.map(\.modelID), [qwen])
        XCTAssertEqual(sections["favorites"]?.map(\.modelID), [claude])
        XCTAssertEqual(sections["recent"]?.map(\.modelID), ["groq/demo"])
        XCTAssertEqual(sections["phone"]?.map(\.modelID), [phone])
        XCTAssertEqual(sections["cloud"]?.map(\.modelID), [gemini])
        XCTAssertEqual(sections["all"], [])
        XCTAssertEqual(prefs.sections(blocks.reversed(), current: qwen, recent: [claude, qwen, "groq/demo"]), sections)
    }

    func testCustomGroupsCanShareModelsAndContainDifferentModes() {
        var first = PanelBlock(.custom, .grid)
        let fast = PanelEntry(modelID: qwen, level: "off")
        let deep = PanelEntry(modelID: qwen, level: "high")
        first.entries = [fast, deep, PanelEntry(modelID: "unknown"), PanelEntry(modelID: claude)]
        var other = PanelBlock(.custom, .chips)
        other.entries = [deep]
        let groups = catalog(["hidden": [claude]]).sections([first, other], current: qwen, recent: [])
        XCTAssertEqual(groups[first.id], [fast, deep])
        XCTAssertEqual(groups[other.id], [deep])
        XCTAssertEqual(first.entries.count, 4)
    }

    func testTemplatesPreserveCustomGroupsAndRoundTrip() throws {
        var panel = PanelPreferences()
        for template in PanelPreferences.Template.allCases {
            panel.template = template
            XCTAssertTrue(panel.layout.valid)
        }
        var group = PanelBlock(.custom, .portraits)
        group.name = "Код"
        group.entries = [PanelEntry(modelID: claude, level: "max")]
        panel.layout.blocks.insert(group, at: 0)
        panel.layout.tools = [.search, .model, .reasoning]
        let custom = panel.layout
        panel.template = .tiles
        panel.template = .custom
        XCTAssertEqual(panel.layout, custom)
        panel.template = .compact
        panel.layout.columns = 4
        XCTAssertEqual(panel.template, .custom)
        XCTAssertEqual(panel.layout.blocks.last?.entries, group.entries)
        XCTAssertEqual(panel.layout.blocks.last?.visible, false)
        XCTAssertEqual(PanelPreferences.load(try JSONEncoder().encode(panel)), panel)
    }

    func testCorruptLayoutNeverLocksModelSelection() throws {
        var panel = PanelPreferences()
        panel.layout.tools = [.search]
        XCTAssertEqual(PanelPreferences.load(try JSONEncoder().encode(panel)), PanelPreferences())
        panel.layout.tools = [.model, .model]
        XCTAssertFalse(panel.layout.valid)
        panel.layout.tools = [.model]
        panel.layout.columns = 0
        XCTAssertFalse(panel.layout.valid)
        XCTAssertEqual(PanelPreferences.load(Data("{}".utf8)), PanelPreferences())
    }

    func testEmptyLayoutKeepsCatalogAndPhoneReachable() {
        var layout = ModelPanel()
        XCTAssertFalse(layout.needsCatalog)
        layout.blocks = []
        XCTAssertTrue(layout.needsCatalog)
        layout.blocks = [.init(.other)]
        XCTAssertTrue(layout.needsCatalog)
        layout.blocks.append(.init(.all))
        XCTAssertFalse(layout.needsCatalog)
        layout.blocks[1].visible = false
        XCTAssertTrue(layout.needsCatalog)
    }

    func testSavedLayoutForgetsRemovedModels() throws {
        var panel = PanelPreferences()
        var group = PanelBlock(.custom)
        group.name = "Моя"
        group.entries = [PanelEntry(modelID: qwen), PanelEntry(modelID: "aistudio/gemini-helium")]
        panel.layout.blocks = [.init(.search), .init(.phone), group]
        let saved = String(decoding: try JSONEncoder().encode(panel), as: UTF8.self)
        // Так хранилась группа «Картинки».
        let old = saved.replacingOccurrences(of: "\"kind\":\"phone\"", with: "\"kind\":\"images\"")
        XCTAssertNotEqual(old, saved)
        let restored = PanelPreferences.load(Data(old.utf8))
        XCTAssertEqual(restored.template, .custom)
        XCTAssertEqual(restored.custom.blocks.map(\.kind), [.search, .custom])
        XCTAssertEqual(restored.custom.blocks.last?.entries, [PanelEntry(modelID: qwen)])
    }

    func testPresetOnlyChangesGeneratedSettings() {
        var settings = ServerSettings()
        settings.modelConfigs[qwen] = ["thinking": true, "reasoning_effort": "xhigh", "temperature": 0.37]
        let choice = PanelEntry(modelID: qwen, level: "off")
        let payload = ChatConfig.payload(chatID: "a", model: qwen, settings: choice.applying(to: settings),
                                         overrides: nil, branch: "b", serverURL: nil, message: "", messageID: "x")
        let request = ChatConfig.dict(payload["settings"])
        XCTAssertEqual(payload["thinking"] as? Bool, false)
        XCTAssertEqual(request["reasoning_effort"] as? String, "xhigh")
        XCTAssertEqual(request["temperature"] as? Double, 0.37)
        XCTAssertNil(payload["overrides"])
        XCTAssertEqual(ChatConfig.dict(settings.modelConfigs[qwen])["thinking"] as? Bool, true)
        XCTAssertEqual(payload["expected_branch_id"] as? String, "b")
    }

    func testProviderSpecificLevelsAndUnsupportedValues() {
        func config(_ id: String, _ level: String) -> [String: Any] {
            let settings = PanelEntry(modelID: id, level: level).applying(to: ServerSettings())
            return ChatConfig.dict(settings.modelConfigs[id])
        }
        XCTAssertEqual(config(claude, "max")["reasoning_strength"] as? String, "max")
        XCTAssertEqual(config(phone, "off")["thinking"] as? Bool, false)
        XCTAssertEqual(config(gemini, "medium")["reasoning_strength"] as? String, "medium")
        XCTAssertEqual(config("groq/demo", "on")["thinking"] as? Bool, true)
        XCTAssertTrue(config(phone, "high").isEmpty)
        XCTAssertTrue(config(claude, "unknown").isEmpty)
        XCTAssertTrue(config("unknown", "on").isEmpty)
    }

    @MainActor func testFirstQuestionGetsDraftPresetBeforeChatOpens() async {
        let app = AppModel(preview: .chat)
        app.draftModel = qwen
        await app.selectModel(qwen, level: "off")
        XCTAssertNil(app.activeChatID)
        let first = app.panelChoiceForSend(chat: "a", fromDraft: true, queuedItem: nil)
        XCTAssertEqual(first, PanelEntry(modelID: qwen, level: "off"))
        XCTAssertNil(app.panelChoice)
        app.chats = [ChatSummary(id: "a", title: "A", modelID: qwen)]
        app.activeChatID = "a"
        XCTAssertEqual(app.panelChoice, first)
        let plain = QueuedMessage(text: "x", attachments: [], branch: "main", model: qwen)
        XCTAssertNil(app.panelChoiceForSend(chat: "a", fromDraft: false, queuedItem: plain))
        XCTAssertEqual(app.panelChoiceForSend(chat: "a", fromDraft: false, queuedItem: nil), first)
    }

    @MainActor func testPresetsStayInTheirSessionAndQueue() async {
        let app = AppModel(preview: .chat)
        app.chats = [ChatSummary(id: "a", title: "A", modelID: qwen), ChatSummary(id: "b", title: "B", modelID: qwen)]
        app.activeChatID = "a"
        await app.selectModel(qwen, level: "high")
        app.enqueue("x", attachments: [])
        await app.setPanelLevel("off", modelID: qwen)
        XCTAssertEqual(app.panelLevel, "off")
        XCTAssertEqual(app.activeQueue.first?.panelChoice?.level, "high")
        XCTAssertTrue(app.settings.modelConfigs.isEmpty)
        app.activeChatID = "b"
        XCTAssertNil(app.panelChoice)
        app.activeChatID = "a"
        XCTAssertEqual(app.panelChoice?.level, "off")
        await app.selectModel(qwen)
        XCTAssertNil(app.panelChoice)
        XCTAssertTrue(app.settings.modelConfigs.isEmpty)
    }

    @MainActor func testLivePhoneAnswerKeepsModeWhenSelectionChanges() async {
        let app = AppModel(preview: .chat)
        var live = AppModel.LiveState()
        live.panelChoice = PanelEntry(modelID: phone, level: "off")
        app.lives["a"] = live
        app.panelChoices["a"] = PanelEntry(modelID: phone, level: "on")
        XCTAssertEqual(app.phoneAnswerConfig(phone, chat: "a")["thinking"] as? Bool, false)
        app.lives["a"] = nil
        XCTAssertEqual(app.phoneAnswerConfig(phone, chat: "a")["thinking"] as? Bool, true)
    }

    @MainActor func testRecentLimitAndIncognito() async {
        let app = AppModel(preview: .chat)
        for model in ["a", "b", "c", "d", "e", "f", "d"] { app.rememberModel(model) }
        app.incognito = true
        app.rememberModel("other")
        XCTAssertEqual(app.recentModels, ["d", "f", "e", "c", "b"])
    }
}
