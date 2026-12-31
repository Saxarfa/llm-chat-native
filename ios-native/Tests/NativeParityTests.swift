import UIKit
import XCTest
@testable import LLMChat

/// Только локальные данные: без аккаунта, открытия адресов или генерации.
final class NativeParityTests: XCTestCase {
    /// Система вытеснила байты фото: они берутся заново из переписки, а у ещё не принятого вопроса — из него самого.
    @MainActor
    func testEvictedPhotoComesBack() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let url = "data:image/png;base64," + (try XCTUnwrap(picture.pngData())).base64EncodedString()
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        app.activeChatID = "c"
        let file: [String: Any] = ["name": "a.png", "dataUrl": url]
        let message: [String: Any] = ["id": "u1", "role": "user", "content": "что это", "attachments": [file]]
        app.rawChats["c"] = AppModel.RawChat(messages: [message], updatedAt: 1)
        let key = ChatMessage.attachmentKey(message: "u1", index: 0)
        XCTAssertNil(ImageStore.data(key))
        let thumb = await app.attachmentImage(key, thumb: true)
        XCTAssertNotNil(thumb)
        XCTAssertNotNil(ImageStore.data(key))
        let stranger = await app.attachmentImage(ChatMessage.attachmentKey(message: "u1", index: 1), thumb: true)
        XCTAssertNil(stranger)

        let item = QueuedMessage(text: "", attachments: [DraftAttachment(name: "b.png", dataURL: url, kind: .image)])
        app.outgoing["c"] = item
        let sending = await app.attachmentImage(ChatMessage.attachmentKey(message: item.messageID, index: 0), thumb: false)
        XCTAssertNotNil(sending)
    }

    let gemini = "gemini/gemini-4-carbon"
    let removed = "aistudio/gemini-omni-1.2-flash"

    /// Подключение AI Studio удалено: модель не выбрать, но прежние ответы и настройки читаются.
    func testRemovedStudioModels() {
        for (id, name) in [(removed, "Gemini Omni 1.2 Flash"), ("aistudio/gemini-nano-banana-3", "Nano Banana 3"),
                           ("aistudio/gemini-4-carbon", "Gemini 4 Carbon"), ("aistudio/gemini-4-argon", "Gemini 4 Argon")] {
            XCTAssertFalse(ChatConfig.selectable(id))
            XCTAssertEqual(ChatConfig.modelName(id, profiles: [:]), name)
            XCTAssertTrue(ChatParameters.allSpecs(for: id, onPhone: false).isEmpty)
            XCTAssertNil(ChatParameters.reasoning(id))
        }
        XCTAssertEqual(ServerSettings(json: ["settings": ["model": removed]]).usualModel, ChatConfig.fallbackModel)
        XCTAssertEqual(ServerSettings(json: ["settings": ["model": gemini]]).usualModel, gemini)
        let actor = ActorPreset(json: ["id": "a", "name": "A", "image_settings": ["source": "aistudio", "steps": 30] as [String: Any]])
        XCTAssertEqual(actor?.imageSettings["source"] as? String, "local")
        XCTAssertEqual(actor?.imageSettings["steps"] as? Int, 30)
    }

    /// «Картинки» актёра (`workspacePresets.test.ts`).
    func testActorImages() {
        let usual = ActorImages([:])
        XCTAssertEqual([usual.width, usual.height, usual.steps, usual.seed], [1024, 1024, 30, -1])
        XCTAssertEqual(usual.loras.map(\.name), ["silvana-style-AB10-01.safetensors"])
        XCTAssertNil(usual.problem)
        var images = ActorImages(["model": "flux3-image-klein-bf16.safetensors", "size": "832x1216", "loras": [] as [Any], "cfg": 1, "steps": 4])
        XCTAssertEqual(images.size, "832x1216")
        XCTAssertTrue(images.loras.isEmpty)
        XCTAssertEqual(ActorImages(images.json), images)
        images.width = 840
        XCTAssertEqual(images.problem, "Ширина и высота — от 256 до 4 096 пикселей, кратные 16.")
        var actor = ActorPreset()
        actor.images = usual
        XCTAssertEqual(actor.imageSettings["source"] as? String, "local")
    }

    func testVectorDownloadIsRecognized() throws {
        let vector = try XCTUnwrap(FeedArt(json: ["id": "layer", "media_kind": "svg", "status": "done", "image_count": 1]))
        XCTAssertTrue(vector.isSVG && vector.ready && !vector.isVideo)
    }

    func testThinkingOffUsesLowestAvailableLevel() {
        for (id, level) in [(gemini, "low"), ("gemini/gemini-4-neon", "low"), ("gemini/gemini-helium", "minimal")] {
            var settings = ServerSettings()
            settings.modelConfigs[id] = ["thinking": false, "reasoning_strength": "high"]
            let config = ChatConfig.config(model: id, settings: settings, overrides: [:])
            XCTAssertEqual(config["reasoning_strength"] as? String, level)
        }
    }

    func testFilePickerAndModelChanges() throws {
        let base = AttachmentPrep.extensions(for: "local-model")
        XCTAssertTrue(base.isSuperset(of: ["pdf", "jsonl", "docx", "xlsx", "pptx", "swift"]))
        XCTAssertFalse(base.contains("mov"))
        XCTAssertTrue(AttachmentPrep.extensions(for: gemini).isSuperset(of: ["mp4", "mov", "ogg"]))
        XCTAssertEqual(AttachmentPrep.extensions(for: removed), base)
        let movie = try AttachmentPrep.document(Data("0000ftyp0000".utf8), name: "A.MOV", model: gemini)
        XCTAssertEqual(movie.kind, .video)
        XCTAssertNil(AttachmentPrep.problem([movie], model: "gemini/test"))
        XCTAssertEqual(AttachmentPrep.problem([movie], model: removed), "Видео поддерживают модели Gemini API.")
        let audio = try AttachmentPrep.document(Data("OggS".utf8), name: "A.ogg", model: gemini)
        XCTAssertEqual(AttachmentPrep.problem([audio], model: "claude/test"), "Аудио поддерживают модели Gemini API.")
        XCTAssertNil(AttachmentPrep.problem([audio], model: gemini))
        XCTAssertThrowsError(try AttachmentPrep.document(Data("bad".utf8), name: "bad.mp4", model: gemini))
        let video = try AttachmentPrep.document(Data("0000ftyp0000".utf8), name: "film.mp4", model: gemini)
        XCTAssertNil(AttachmentPrep.problem([video], model: gemini))
        XCTAssertNotNil(AttachmentPrep.problem([video], model: "phone/test"))
    }

    func testFileSizeLimits() throws {
        for (kind, limit) in [("md", 5), ("swift", 5), ("pptx", 15), ("wav", 24), ("webm", 32), ("pdf", 64)] {
            try AttachmentPrep.check(kind, size: limit << 20, model: gemini)
            XCTAssertThrowsError(try AttachmentPrep.check(kind, size: (limit << 20) + 1, model: gemini))
        }
        XCTAssertThrowsError(try AttachmentPrep.check("mp4", size: 1, model: removed))
    }

    func testDocumentValidation() throws {
        for name in ["Dockerfile", "Makefile", ".env", ".gitignore", "test.swift"] {
            let item = try AttachmentPrep.document(Data("abc".utf8), name: name, model: gemini)
            XCTAssertEqual(item.dataURL, "data:text/plain;base64,YWJj")
        }
        let office = try AttachmentPrep.document(Data([80, 75, 3, 4]), name: "table.xlsx", model: gemini)
        XCTAssertTrue(office.dataURL.contains("spreadsheetml.sheet"))
        for name in ["x.pdf", "x.docx", "x.md", "x.js", "x.bin"] {
            XCTAssertThrowsError(try AttachmentPrep.document(Data([0xff, 0]), name: name, model: gemini))
        }
    }

    func testCostByRequestAndLocalHour() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 1800))
        func entry(_ time: Int, kind: String = "answer") -> [String: Any] {
            ["createdAt": time, "kind": kind, "cost": ["input": 0.002], "tokens": ["input": 10, "webSearch": 2]]
        }
        let cost = ChatCost(json: ["models": [
            ["model": "a", "entries": [entry(1_800_000), entry(1_799_000)]],
            ["model": "b", "entries": [entry(1_801_000, kind: "suggestions")]]
        ]])
        XCTAssertEqual(cost.answers, 2)
        XCTAssertEqual(cost.buckets(minutes: 0).map { $0.start.timeIntervalSince1970 }, [1799, 1800, 1801])
        let hours = cost.buckets(minutes: 60, calendar: calendar)
        XCTAssertEqual(hours.map(\.requests), [1, 2])
        let last = try XCTUnwrap(hours.last)
        XCTAssertEqual(last.answers, 1)
        XCTAssertEqual(last.total, 0.004, accuracy: 0.000001)
        XCTAssertEqual(ChatCost.tokenTotal(last.tokens), 20)
        XCTAssertEqual(last.lines.first?.amount, 20)
        XCTAssertEqual(cost.buckets(minutes: 1440, calendar: calendar).count, 1)
        XCTAssertEqual(ChatCost.cents(0.006), "$0,01")
        XCTAssertEqual(ChatCost.money(0.006), "$0,006")
    }

    func testStudioHistoryFilterAndPaging() throws {
        let filter = StudioHistoryFilter(query: " abc ", favorites: true, model: "x", kind: "generation", days: 7, oldest: true, page: 2)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let raw = filter.parameters(now: Date(timeIntervalSince1970: 864_123), calendar: calendar)
        XCTAssertEqual(raw["q"] as? String, "abc")
        XCTAssertEqual(raw["offset"] as? Int, 80)
        XCTAssertEqual(raw["order"] as? String, "oldest")
        XCTAssertEqual(raw["after"] as? Double, 345_600)
        XCTAssertNil(StudioHistoryFilter().parameters()["after"])
        XCTAssertEqual(StudioHistoryPage(json: ["total": 80]).lastPage, 1)
        XCTAssertEqual(StudioHistoryPage(json: ["total": 81]).lastPage, 2)
        XCTAssertEqual(StudioHistoryPage(json: [:]).lastPage, 0)
    }

    func testStudioReusePreservesZeroAndSourceSize() throws {
        var draft = StudioDraft()
        draft.loras = [StudioLora(name: "old")]
        var job = try XCTUnwrap(StudioJob(json: ["id": "art", "width": 2048, "height": 2048, "seed": 0,
                                                "source_width": 832, "source_height": 1216, "denoise": 0, "loras": []]))
        draft.reuse(job, keepSeed: true)
        XCTAssertEqual(draft.seed, "0")
        XCTAssertEqual(draft.dimensions.0, 832)
        XCTAssertEqual(draft.dimensions.1, 1216)
        XCTAssertEqual(draft.denoise, 0)
        XCTAssertTrue(draft.loras.isEmpty)
        job.loras = nil
        draft.reuse(job, keepSeed: false)
        XCTAssertEqual(draft.seed, "-1")
        XCTAssertEqual(draft.loras.first?.name, "silvana-style-AB10-01.safetensors")
        job.model = "MiaoMiao_Harem_Anima_v1.6.safetensors"
        draft.reuse(job, keepSeed: false)
        XCTAssertTrue(draft.loras.isEmpty)
    }

    func testTranslatorSettingsAndGoogleFallback() throws {
        let google = StudioTranslation.google
        let catalog = StudioTranslation(json: ["models": [["id": "translator", "name": "T"]], "default_model": "translator"],
                                        models: [ModelOption(id: gemini, name: "Gemini", group: .hosted, loaded: false)],
                                        preferred: "removed", active: removed)
        XCTAssertEqual(catalog.initial, "translator")
        XCTAssertTrue(catalog.web(google))
        XCTAssertEqual(catalog.options.map(\.id), [google, "translator", gemini])
        let request = StudioTranslation.Request(prompt: "a+b & c", translator: google)
        let url = try XCTUnwrap(StudioTranslation.googleURL(request.prompt))
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        XCTAssertTrue(url.absoluteString.contains("%26"))
        let body = request.body(settings: ServerSettings(), serverURL: nil)
        XCTAssertNil(body["settings"])
        XCTAssertEqual(body["mode"] as? String, "prompt")
        let local = StudioTranslation.Request(prompt: "1", translator: catalog.initial)
        XCTAssertNotNil(local.body(settings: ServerSettings(), serverURL: nil)["settings"])
    }

    func testMemoryFilterAndRemovedPresets() {
        var snapshot = MemorySnapshot()
        snapshot.facts = [MemoryFact(id: "a", text: "Факт"), MemoryFact(id: "b", scope: "gone", text: "Факт"),
                          MemoryFact(id: "c", scope: "gone", text: "Другое")]
        XCTAssertEqual(snapshot.scopes(presets: [Choice("p", "Имя")], selected: "gone").map(\.id), ["", "p", "gone"])
        XCTAssertEqual(snapshot.matching(scope: "gone", query: "  фАКТ ").map(\.id), ["b"])
        XCTAssertEqual(snapshot.matching(scope: "", query: "").map(\.id), ["a"])
    }

    func testKnowledgePaginationDoesNotMixVersions() throws {
        let doc = KnowledgeDocument(id: "a", title: "A", version: 1)
        let json: [String: Any] = ["document": ["id": "a", "version": 2], "next_offset": 30,
                                   "chunks": [["id": "x", "text": "1", "ordinal": 0, "page": 3]]]
        let first = try XCTUnwrap(KnowledgePage(json: json, for: doc, offset: 0))
        XCTAssertEqual(first.excerpts.first?.caption, "Фрагмент 1 · Страница 3")
        XCTAssertEqual(first.next, 30)
        XCTAssertNil(KnowledgePage(json: json, for: doc, offset: 30))
        let last = try XCTUnwrap(KnowledgePage(json: json, for: first.document, offset: 30))
        XCTAssertNil(last.next)
    }
}
