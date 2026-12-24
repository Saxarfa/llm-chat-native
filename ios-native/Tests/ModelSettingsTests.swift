import XCTest
@testable import LLMChat

/// Модели ПК, инструменты, генератор картинок, порядок моделей и резервная копия.
final class ModelSettingsTests: XCTestCase {
    func testRuntime() {
        let runtime = ModelRuntime(json: [
            "available": true, "managed_endpoint": "http://127.0.0.1:8081/v1", "site_endpoints": ["http://100.1.2.3:8000/v1/"],
            "models": [["id": "qwen", "state": "loaded", "configured_context": 32768, "runtime_context": 32768, "max_context": 131072, "can_context": true]],
            "operation": ["id": "1", "model": "qwen", "action": "load", "state": "waiting"],
        ])
        XCTAssertEqual(runtime.models.first?.title, "Готова")
        XCTAssertEqual(runtime.models.first?.limit, 131072)
        XCTAssertEqual(runtime.operation?.active, true)
        XCTAssertEqual(runtime.operation?.title, "В очереди")
        XCTAssertTrue(runtime.manages(""))
        XCTAssertTrue(runtime.manages("http://localhost:8081"))
        XCTAssertTrue(runtime.manages("http://100.1.2.3:8000/v1"))
        XCTAssertFalse(runtime.manages("http://192.168.1.9:1234/v1"))
        XCTAssertNil(ModelRuntime.contextProblem(4096, limit: 8192))
        XCTAssertNotNil(ModelRuntime.contextProblem(100, limit: 8192))
        XCTAssertNotNil(ModelRuntime.contextProblem(9000, limit: 8192))
    }

    func testTools() {
        XCTAssertFalse(ModelTools.list(for: "claude/x").contains { $0.value == "show_web_image" })
        XCTAssertTrue(ModelTools.list(for: "aistudio/gemini-helium").contains { $0.value == "show_web_image" })
        let config: [String: Any] = ["toolPermissions": ["web_search": false]]
        XCTAssertTrue(ModelTools.enabled(config))
        XCTAssertFalse(ModelTools.allowed(config, "web_search"))
        XCTAssertTrue(ModelTools.allowed(config, "fetch_url"))
        let next = ModelTools.setting(config, "fetch_url", false)
        XCTAssertEqual(next["web_search"] as? Bool, false, "прежние запреты остаются")
        XCTAssertEqual(next["fetch_url"] as? Bool, false)
    }

    func testImageGenerator() {
        XCTAssertEqual(ImageGenerator(nil).source, "default")
        let raw: [String: Any] = ["source": "aistudio", "local_model": "a", "aspect_ratio": "16:9", "image_size": "auto", "allow_auto_4k": true]
        XCTAssertTrue(NSDictionary(dictionary: ImageGenerator(raw).json).isEqual(to: raw))
    }

    private let models = [ModelOption(id: "claude/a", name: "A", group: .claude, loaded: false),
                          ModelOption(id: "claude/b", name: "B", group: .claude, loaded: false),
                          ModelOption(id: "qwen", name: "Q", group: .local, loaded: false),
                          ModelOption(id: "phone/m.gguf", name: "P", group: .phone, loaded: false)]

    func testVisibilityAndOrder() {
        let start = ModelPickerPreferences(["hiddenSources": ["claude"], "mode": "unified", "order": ["gone", "qwen"]] as [String: Any])
        XCTAssertFalse(start.shown(models[0]))
        XCTAssertTrue(start.shown(models[3]), "модели телефона не скрываются")
        // Источник скрыт целиком: открывается одна модель, остальные его модели остаются скрытыми.
        let opened = start.showing("claude/a", true, among: models)
        XCTAssertEqual(opened["hidden"] as? [String], ["claude/b"])
        XCTAssertEqual(opened["hiddenSources"] as? [String], [])
        XCTAssertEqual(opened["mode"] as? String, "unified", "прочие настройки меню сохраняются")
        let after = ModelPickerPreferences(opened)
        XCTAssertEqual(after.visible(models, query: "").map(\.id), ["qwen", "claude/a", "phone/m.gguf"])
        XCTAssertEqual(ModelPickerPreferences(after.showing("qwen", false, among: models)).shown(models[2]), false)
        XCTAssertEqual(start.ordering(["claude/b", "qwen", "claude/a"])["order"] as? [String], ["gone", "claude/b", "qwen", "claude/a"])
        let arranged = ModelPickerPreferences(["order": ["qwen", "claude/b"]] as [String: Any]).arranged(models)
        XCTAssertEqual(arranged.map(\.id), ["qwen", "claude/b", "claude/a"])
    }

    func testPromptPresets() {
        XCTAssertEqual(PromptPreset.all.count, 8)
        XCTAssertEqual(Set(PromptPreset.all.map(\.id)).count, 8)
        XCTAssertEqual(PromptPreset.matching(PromptPreset.all[4].prompt)?.id, "programmer")
        XCTAssertNil(PromptPreset.matching("своё")?.id)
    }

    // MARK: - Резервная копия

    func testArchiveHasNoSecrets() throws {
        let settings = ServerSettings(json: ["settings": ["apiKey": "тайна", "tavilyApiKey": "тайна", "autoTitle": false],
                                             "model_profiles": ["qwen": ["alias": "Мой"]]])
        let data = try ChatArchive.make(chats: [["id": "a", "messages": [Any]()] as [String: Any]], settings: settings)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("тайна"))
        let archive = try ChatArchive.read(data)
        XCTAssertEqual(archive.chats.count, 1)
        let current = ServerSettings(json: ["model_profiles": ["qwen": [String: Any](), "лишняя": [String: Any]()]])
        let patch = ChatArchive.body(archive, current: current)["settings_patch"] as? [String: Any]
        XCTAssertEqual((patch?["settings"] as? [String: Any])?["autoTitle"] as? Bool, false)
        XCTAssertNil((patch?["settings"] as? [String: Any])?["apiKey"], "ключ, которого нет в копии, на сервере не стирается")
        XCTAssertEqual(patch?["deleted_model_profiles"] as? [String], ["лишняя"])
    }

    func testForeignFileIsRefused() {
        for text in ["не json", "{\"title\":\"x\"}", "{\"version\":3,\"chats\":[]}", "{\"version\":3,\"chats\":[{\"id\":\"temp_1\"}]}",
                     "{\"version\":3,\"chats\":{}}", "{\"version\":3,\"settings\":{\"modelConfigs\":5},\"chats\":[{\"id\":\"a\"}]}"] {
            XCTAssertNil(try? ChatArchive.read(Data(text.utf8)).chats.count, text)
        }
    }

    /// Один и тот же уровень называется одинаково у всех моделей чата, у Nano и у «Агента».
    func testLevelNamesMatchEverywhere() {
        for id in ["qwen4-35b-a3b", "claude/claude-opus-5-5", "aistudio/gemini-helium", "gemini/gemini-helium"] {
            guard case .levels(let levels)? = ChatParameters.reasoning(id) else { XCTFail(id); continue }
            checkLevelNames(levels, id)
        }
        checkLevelNames(ChatParameters.nanoThinkingLevels("aistudio/gemini-nano-banana-3") ?? [], "nano")
    }

    private func checkLevelNames(_ levels: [Choice], _ id: String) {
        let common = levels.filter { ["low", "medium", "high"].contains($0.value) }
        XCTAssertFalse(common.isEmpty, id)
        for level in common { XCTAssertEqual(level.label, AgentText.efforts[level.value] ?? "", "\(id): \(level.value)") }
    }
}
