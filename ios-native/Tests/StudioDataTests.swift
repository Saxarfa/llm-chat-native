import XCTest
@testable import LLMChat

/// Разбор ответов студии так, как их отдаёт JSONSerialization (числа приходят как NSNumber).
final class StudioDataTests: XCTestCase {
    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    /// 0 и 1 — числа, а не true/false: CLIP 0 не должен откатываться к силе модели.
    func testZeroAndOneAreNumbers() {
        let values = json(#"{"zero": 0, "one": 1, "half": 0.5, "flag": true, "off": false, "text": "1.25"}"#)
        XCTAssertEqual(StudioValue.double(values["zero"]), 0)
        XCTAssertEqual(StudioValue.double(values["one"]), 1)
        XCTAssertEqual(StudioValue.double(values["half"]), 0.5)
        XCTAssertNil(StudioValue.double(values["flag"]))
        XCTAssertNil(StudioValue.double(values["off"]))
        XCTAssertEqual(StudioValue.double(values["text"]), 1.25)
        XCTAssertEqual(StudioValue.int(values["one"]), 1)
    }

    func testLoraClipZeroSurvivesServerRoundTrip() {
        let values = json(#"{"name": "silvana-style-AB10-01.safetensors", "strength": 1, "strength_clip": 0}"#)
        let lora = StudioLora(json: values)
        XCTAssertEqual(lora?.strength, 1)
        XCTAssertEqual(lora?.strengthClip, 0)
        XCTAssertEqual(lora?.clip, 0)
        XCTAssertEqual(lora?.json["strength_clip"] as? Double, 0)
    }

    func testMalformedStoredParametersBlockGeneration() {
        for raw in ["1e80", "inf", "nan", "1.5", ""] {
            let draft = StudioDraft(json: ["steps": raw])
            XCTAssertNotNil(draft.problem(models: nil))
        }
        for size in ["512", "512x", "1024xx1024", "badx512x512"] {
            let draft = StudioDraft(json: ["size": size])
            XCTAssertNotNil(draft.problem(models: nil))
        }
    }

    @MainActor
    func testSettingsRefreshPreservesUnfinishedNumbers() {
        let studio = StudioModel()
        studio.ready = true
        studio.edit { $0.size = "custom"; $0.width = "001"; $0.seed = "" }
        studio.receive(["version": 1, "source_tab": "other", "values": ["width": 1024, "seed": "7"] as [String: Any]])
        XCTAssertEqual(studio.draft.width, "001")
        XCTAssertEqual(studio.draft.seed, "")
        XCTAssertNotNil(studio.problem)
        studio.edit { $0.width = "832"; $0.seed = "0" }
        XCTAssertNil(studio.problem)
        XCTAssertEqual(studio.draft.parameters["seed"] as? Int, 0)
        studio.reset()
    }

    /// Черновик поменяли на ПК, пока телефон спал: сверка его приносит, а набранное здесь остаётся сверху.
    @MainActor
    func testSettingsCatchUpAfterSleep() async {
        var version = 1
        var values: [String: Any] = ["prompt": "старый", "steps": 30, "cfg": 4.0]
        let server = StubServer { method, _, body in
            if method == "PATCH" {
                version += 1
                values.merge(body["values"] as? [String: Any] ?? [:]) { _, new in new }
            }
            return ["version": version, "values": values]
        }
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        app.api = server.api
        let studio = app.studio
        defer { studio.reset() }
        await studio.refreshSettings()
        XCTAssertEqual(server.log, [], "до первой загрузки сверять нечего")
        await studio.loadSettings()
        XCTAssertEqual(studio.draft.prompt, "старый")
        version = 2
        values["prompt"] = "новый"
        await studio.refreshSettings()
        XCTAssertEqual(studio.draft.prompt, "новый")
        studio.edit { $0.cfg = 5 }
        version = 3
        values["prompt"] = "ещё новее"
        await studio.refreshSettings()
        XCTAssertEqual(studio.draft.prompt, "ещё новее")
        XCTAssertEqual(studio.draft.cfg, 5)
        _ = await studio.flush()
        XCTAssertEqual(values["prompt"] as? String, "ещё новее", "правка числа не возвращает старый промпт")
        XCTAssertEqual(values["cfg"] as? Double, 5)
        XCTAssertNil(studio.syncError)
    }

    func testModelStrengthZeroIsKept() {
        let lora = StudioLora(json: json(#"{"name": "a.safetensors", "strength": 0, "strength_clip": 1}"#))
        XCTAssertEqual(lora?.strength, 0)
        XCTAssertEqual(lora?.clip, 1)
    }

    /// Клавиша «Готово» в промпте прячет клавиатуру; вставленный многострочный текст остаётся.
    func testPromptReturnPress() {
        XCTAssertTrue(StudioPromptInput.isReturnPress(old: "1girl, sky", new: "1girl, sky\n"))
        XCTAssertTrue(StudioPromptInput.isReturnPress(old: "1girl, sky", new: "1girl,\n sky"))
        XCTAssertTrue(StudioPromptInput.isReturnPress(old: "", new: "\n"))
        XCTAssertFalse(StudioPromptInput.isReturnPress(old: "1girl", new: "1girl,"))
        XCTAssertFalse(StudioPromptInput.isReturnPress(old: "a", new: "a\nb\nc"))
        XCTAssertFalse(StudioPromptInput.isReturnPress(old: "abc", new: "ab"))
    }

    /// Последние промпты: новый первым, повтор поднимается, пустые не запоминаются, не больше восьми.
    func testPromptHistory() {
        var list = StudioPromptHistory.add("закат", to: [])
        list = StudioPromptHistory.add("дракон", to: list)
        list = StudioPromptHistory.add("  закат  ", to: list)
        XCTAssertEqual(list, ["закат", "дракон"])
        XCTAssertEqual(StudioPromptHistory.add("   ", to: list), list)
        let many = (1...12).reduce([String]()) { StudioPromptHistory.add("p\($1)", to: $0) }
        XCTAssertEqual(many.count, StudioPromptHistory.limit)
        XCTAssertEqual(many.first, "p12")
    }

    /// Пресеты меняют только шаги; совпадение с черновиком — выбранный пресет, иначе «Свои».
    func testPresets() {
        var draft = StudioDraft()
        XCTAssertEqual(StudioPreset.match(draft)?.id, "balance", "умолчание 30 шагов — «Баланс»")
        draft.steps = 40
        XCTAssertEqual(StudioPreset.match(draft)?.id, "quality")
        draft.steps = 33
        XCTAssertNil(StudioPreset.match(draft))
        draft.model = "waiIllustriousSDXL_v170.safetensors"
        XCTAssertEqual(StudioPreset.list(for: draft.model).first { $0.id == "balance" }?.steps, 28)
        for (name, steps) in [("anima-turbo-v1.2b.safetensors", 8), ("flux3-image-klein-int8-convrot.safetensors", 16),
                              ("flux3-image-klein-base-bf16.safetensors", 50)] {
            XCTAssertEqual(StudioPreset.list(for: name).first { $0.id == "balance" }?.steps, steps, "норма движка")
        }
    }

    /// Очередь, листание сцены и замок seed — в режиме снимков, без сервера.
    @MainActor
    func testQueueSwipeAndSeedLock() {
        let studio = StudioModel()
        studio.loadPreview()
        XCTAssertEqual(studio.selected?.id, "p0")
        studio.select(studio.completed[1])
        XCTAssertEqual(studio.selected?.id, "p1")
        studio.select(studio.completed[0])
        XCTAssertEqual(studio.selected?.id, "p0")
        XCTAssertNil(studio.selectedID, "выбор первого арта снова включает показ самого нового")

        XCTAssertFalse(studio.seedLocked)
        studio.toggleSeedLock()
        XCTAssertTrue(studio.seedLocked)
        XCTAssertEqual(studio.draft.seed, String(418_204_771), "закрепляется seed арта на сцене")
        studio.toggleSeedLock()
        XCTAssertEqual(studio.draft.seed, "-1")

        var running = StudioJob(id: "r")
        running.status = "generating"
        running.created = 10
        running.progress = 64
        var waiting = StudioJob(id: "w")
        waiting.status = "queued"
        waiting.created = 20
        studio.jobs.insert(contentsOf: [waiting, running], at: 0)
        XCTAssertEqual(studio.activeJobs.map(\.id), ["r", "w"])
        XCTAssertEqual(studio.pendingJob?.id, "r", "идёт тот, что не ждёт в очереди")
        XCTAssertFalse(studio.queueFull)

        var preparing = StudioJob(id: "prep")
        preparing.status = "preparing"
        studio.jobs = [preparing, waiting, running]
        XCTAssertEqual(studio.pendingJob?.id, running.id)
        // Готовый арт уходит из очереди в готовые под тем же номером: в ленте это одна плитка.
        running.status = "done"
        running.images = 1
        studio.jobs = [waiting, running]
        XCTAssertEqual(studio.activeJobs.map(\.id), ["w"])
        XCTAssertEqual(studio.completed.map(\.id), ["r"])
    }

    // MARK: - FLUX 3 Klein

    private var kleinValues: [String: Any] {
        ["prompt": "a", "model": "flux3-image-klein-int8-convrot.safetensors", "size": "ref", "width": 1024, "height": 1024,
         "upsample_prompt": true, "references": [["id": "job:1", "source": "job", "job_id": "1", "width": 832, "height": 1216] as [String: Any]],
         "bboxes": [["x": 0.1, "y": 0.2, "w": 0.3, "h": 0.4, "type": "text", "text": "Привет", "desc": ""] as [String: Any]]]
    }

    func testKleinSettingsReachServer() {
        let draft = StudioDraft(json: kleinValues)
        XCTAssertNil(draft.problem(models: nil))
        let sent = draft.parameters
        XCTAssertEqual(sent["size"] as? String, "ref")
        XCTAssertEqual(sent["upsample_prompt"] as? Bool, true)
        XCTAssertEqual((sent["references"] as? [[String: Any]])?.first?["job_id"] as? String, "1")
        XCTAssertEqual((sent["bboxes"] as? [[String: Any]])?.first?["text"] as? String, "Привет")
        XCTAssertEqual(sent["width"] as? Int, 848)
        XCTAssertEqual(sent["height"] as? Int, 1232)
        // Другим движкам эти поля не уходят.
        var anima = draft
        anima.model = "anima_baseV10.safetensors"
        anima.size = "1024x1024"
        XCTAssertNil(anima.parameters["references"])
    }

    func testKleinModel() {
        let name = "flux3-image-klein-base-int8-convrot.safetensors"
        XCTAssertEqual(StudioModels.engine(name), "flux3-klein-base")
        XCTAssertEqual(StudioModels.engine("flux3-image-klein-bf16.safetensors"), "flux3-klein")
        XCTAssertEqual(StudioModels.name(name), "FLUX 3 Klein Base · INT8")
        XCTAssertEqual(StudioModels.alignment(name), 16)
        XCTAssertEqual(StudioModels.groups([name, "anima_baseV10.safetensors"]).map(\.title), ["FLUX 3 · Image Klein", "Anima"])
        var draft = StudioDraft(json: ["prompt": "a", "model": name, "size": "custom", "width": 1000, "height": 1000])
        XCTAssertEqual(draft.problem(models: nil), "Размеры должны быть от 256 до 4096 px и кратны 16.")
        draft.size = "ref"
        XCTAssertEqual(draft.problem(models: nil), "Для формата «По референсу» добавьте хотя бы один референс.")
    }

    func testKleinArtIsRepeatedWhole() {
        var raw = kleinValues
        raw["id"] = "art"
        raw["width"] = 848
        raw["height"] = 1232
        guard let job = StudioJob(json: raw) else { return XCTFail("арт не разобран") }
        var draft = StudioDraft()
        draft.reuse(job, keepSeed: false)
        XCTAssertEqual(draft.size, "ref")
        XCTAssertEqual(draft.references, job.references)
        XCTAssertEqual(draft.boxes.count, 1)
        XCTAssertTrue(draft.upsample)
    }
}
