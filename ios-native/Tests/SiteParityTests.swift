import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import LLMChat

final class SiteParityTests: XCTestCase {
    func testHostedCatalogControlsLabelsAndEfforts() {
        let id = "chatgpt/gpt-demo"
        var settings = ServerSettings()
        settings.chatGPT[id] = ChatGPTModel(["name": "GPT Demo", "efforts": ["medium", "high", "odd", "high"],
                                             "default_effort": "medium"])
        XCTAssertEqual(settings.modelName(id), "GPT Demo")
        settings.modelProfiles[id] = ["alias": "Основная"]
        XCTAssertEqual(settings.modelName(id), "Основная")
        guard case .levels(let options)? = settings.reasoning(id) else { return XCTFail("Нет уровней") }
        XCTAssertEqual(options.map(\.value), ["medium", "high"])
        func strength() -> String? {
            ChatConfig.config(model: id, settings: settings, overrides: [:])["reasoning_strength"] as? String
        }
        XCTAssertEqual(strength(), "medium")
        settings.modelConfigs[id] = ["reasoning_strength": "max"]
        XCTAssertEqual(strength(), "high")
        settings.modelConfigs[id] = ["thinking": false]
        XCTAssertEqual(strength(), "medium")
        XCTAssertEqual(ChatGPTModel().levels.count, 5)
    }

    func testOpenAIKeyModelsUseCatalogLevels() {
        let id = "openai/gpt-6-luna"
        var settings = ServerSettings()
        settings.chatGPT[id] = ChatGPTModel(["efforts": ["none", "low", "medium", "max"], "default_effort": "medium"])
        XCTAssertEqual(settings.modelName(id), "GPT-6 Luna")
        XCTAssertEqual(ChatGPTModel(["name": "GPT-6.2-Sol"]).name, "GPT-6.2 Sol")
        XCTAssertEqual(HostedService.name("chatgpt/gpt-6.2-astra"), "GPT-6.2 Astra")
        XCTAssertEqual(HostedService.of(id), .openai)
        XCTAssertEqual(HostedService.of("groq/openai/gpt-oss-120b"), .groq)
        guard case .levels(let options)? = settings.reasoning(id) else { return XCTFail("Нет уровней") }
        XCTAssertEqual(options.map(\.value), ["none", "low", "medium", "max"])
        settings.modelConfigs[id] = ["reasoning_strength": "none"]
        XCTAssertEqual(ChatConfig.config(model: id, settings: settings, overrides: [:])["reasoning_strength"] as? String, "none")
        XCTAssertFalse(ChatParameters.supported(id, "temperature"))
    }

    func testQwenOffKeepsEffortInRequest() {
        let id = "qwen4-35b-a3b"
        guard case .levels(let options)? = ChatParameters.reasoning(id) else { return XCTFail("Нет уровней") }
        XCTAssertEqual(options.map(\.value), ["off", "low", "high", "xhigh"])
        let high = ChatParameters.levelPatch(id, value: "xhigh", config: [:])
        let off = ChatParameters.levelPatch(id, value: "off", config: high)
        XCTAssertEqual(ChatParameters.level(id, config: off), "off")
        XCTAssertEqual(ChatParameters.level(id, config: ["reasoning_effort": "bad"]), "high")
        var settings = ServerSettings()
        for config in [off, high] {
            settings.modelConfigs[id] = config
            let request = ChatConfig.payload(chatID: "c", model: id, settings: settings, overrides: nil,
                                             branch: "main", serverURL: nil, message: "", messageID: "m")
            XCTAssertEqual(request["thinking"] as? Bool, config["thinking"] as? Bool)
            XCTAssertEqual(ChatConfig.dict(request["settings"])["reasoning_effort"] as? String, "xhigh")
        }
    }

    func testServicesTellTheSubscriptionFromTheKey() {
        XCTAssertEqual(HostedService.allCases.map(\.heading), ["ChatGPT · подписка", "OpenAI API", "Claude API", "Gemini API",
                                                               "OpenRouter API", "NVIDIA API", "Groq API"])
        XCTAssertEqual(HostedService.of("chatgpt/gpt-6-luna")?.byKey, false)
        XCTAssertEqual(HostedService.of("openai/gpt-6-luna")?.byKey, true)
        XCTAssertNil(HostedService.of("aistudio/gemini-helium"), "подключение удалено")
    }

    func testPickerKeepsPhonesAndPreservesUnknownSettings() {
        let options = ["pc", "phone/one.gguf", "claude/x", "groq/b", "gemini/gemini-helium", "chatgpt/demo"].map {
            ModelOption(id: $0, name: $0, group: ChatConfig.group(of: $0), loaded: false)
        }
        let picker = ModelPickerPreferences(["mode": "unified", "hidden": ["claude/x"], "hiddenSources": ["local"],
                                             "order": ["groq/b", "groq/b"], "favorites": ["chatgpt/demo", "pc"], "extra": 7])
        XCTAssertTrue(picker.unified)
        XCTAssertEqual(picker.visible(options, query: "").map(\.id), ["chatgpt/demo", "groq/b", "gemini/gemini-helium", "phone/one.gguf"])
        XCTAssertEqual(picker.visible(options, query: "  GEMINI API ").map(\.id), ["gemini/gemini-helium"])
        let changed = picker.togglingFavorite("chatgpt/demo")
        XCTAssertEqual(changed["favorites"] as? [String], ["pc"])
        XCTAssertEqual(changed["extra"] as? Int, 7)
        XCTAssertEqual(ModelPickerPreferences(changed).togglingFavorite("groq/b")["favorites"] as? [String], ["pc", "groq/b"])
    }

    func testPortraitMatchesSiteAndProfileRoundTrip() {
        XCTAssertEqual(PortraitCatalog.bodies.count, 24)
        XCTAssertEqual(PortraitCatalog.faces.count, 18)
        XCTAssertEqual(PortraitCatalog.palette.count, 12)
        let automatic = Portrait("модель🦊", profile: [:])
        XCTAssertEqual(automatic.character, "sprout")
        XCTAssertEqual(automatic.color, "#77bbff")
        XCTAssertEqual(Portrait("id", profile: ["avatar": "photo"]).mode, .photo)
        let pixel: [String: Any] = ["character": "bat", "color": "#0123ab", "faces": ["medium": "wink", "normal": "bad"]]
        let edited = Portrait("id", profile: ["avatarMode": "pixel", "avatar": "photo", "pixelAvatar": pixel])
        XCTAssertEqual(edited.mode, .pixel)
        XCTAssertEqual(edited.face(.normal), "smile")
        XCTAssertEqual(edited.face(.medium), "wink")
        XCTAssertEqual(edited.face(.high), "alarm")
        XCTAssertEqual(Portrait("id", profile: edited.patch), edited)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(edited.patch))
        XCTAssertNil(Portrait.rgb("#+11111"))
    }

    func testExpressionUsesRoundedPercentAndLastCompletion() {
        XCTAssertEqual(ContextLevel(fraction: 0.694), .normal)
        XCTAssertEqual(ContextLevel(fraction: 0.695), .medium)
        XCTAssertEqual(ContextLevel(fraction: 0.895), .high)
        XCTAssertEqual(ContextLevel(metrics: ["contextSize": 100, "promptTokens": 60, "tokens": 50,
                                               "previousToolTokens": 30, "statsVersion": 2]), .medium)
        XCTAssertEqual(ContextLevel(metrics: ["contextSize": 100, "promptTokens": 60, "tokens": 50,
                                               "lastCompletionTokens": 3]), .normal)
        XCTAssertEqual(ContextLevel(metrics: ["tokens": 95, "contextSize": 100]), .normal)
    }

    func testMixedCitationsKeepSourceNumbers() {
        let raw: [Any] = [NSNull(), ["url": "javascript:void(0)"], ["url": "https://example.org/path", "resolved_title": "Статья"],
                          ["kind": "knowledge", "title": "Файл"], ["url": "https://example.net/"]]
        let list = FeedSource.list(raw)
        XCTAssertEqual(list.map(\.id), [2, 3, 4])
        XCTAssertEqual(list.first?.title, "Статья")
        let text = "🦊 [3] [2, 3; 4, 5] [0] [99] [x]"
        let groups = Citations.find(in: text, sources: list)
        XCTAssertEqual(groups.map { String(text[$0.range]) }, ["[3]", "[2, 3; 4, 5]"])
        XCTAssertEqual(groups.map { $0.sources.map(\.id) }, [[2], [2, 4]])
        XCTAssertEqual(groups.map(\.missing), [[], [2, 4]])
        XCTAssertEqual(groups.map(\.label), ["\u{202F}example\u{202F}", "\u{202F}example\u{00A0}+1\u{202F}"])
        XCTAssertEqual(groups.first?.link?.host, "example.org")
        XCTAssertEqual(groups.last?.link.map(Citations.indices), [2, 4])
    }

    func testOnlyPublicWebResultsReachMessage() {
        let result: [String: Any] = ["kind": "search", "provider": "google", "cached": true,
                                     "results": [["title": "Сайт", "snippet": "Текст", "citation": 2, "url": "https://example.org"]]]
        let events: [[String: Any]] = [["name": "other", "web_result": result], ["name": "web_search"],
                                       ["name": "web_search", "query": "тема", "web_result": result],
                                       ["name": "fetch_url", "web_result": ["content": "Фрагмент", "links": ["file:///a", "https://example.org"]]]]
        let message = ChatMessage(json: ["id": "m", "role": "assistant", "content": "", "tool_events": events])
        XCTAssertEqual(message.webSteps.count, 2)
        XCTAssertEqual(message.webSteps.first?.detail, "Google · из кеша")
        XCTAssertEqual(message.webSteps.first?.hits.first?.title, "[2] Сайт")
        XCTAssertEqual(message.webSteps.last?.links.count, 1)
        XCTAssertEqual(message.webSteps.last?.hits.first?.text, "Фрагмент")
        XCTAssertEqual(FeedMessage.build(from: [message]).first?.webSteps, message.webSteps)
    }

    #if canImport(SwiftUI)
    func testCitationsDoNotTouchCodeFormulasLinksOrSharedCache() {
        let list = FeedSource.list([["url": "https://example.org"]])
        let plain = InlineMarkdown.render("См. [1] и `[1]`, $[1]$ и [сайт](https://example.net)")
        let linked = InlineMarkdown.citing(plain, sources: list)
        XCTAssertEqual(linked.runs.compactMap { $0.link?.host }, ["example.org", "example.net"])
        XCTAssertEqual(plain.runs.compactMap { $0.link?.host }, ["example.net"])
    }
    #endif
}
