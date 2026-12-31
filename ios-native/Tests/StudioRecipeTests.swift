import XCTest
@testable import LLMChat

/// Пресеты настроек, карточки LoRA и сравнение артов.
final class StudioRecipeTests: XCTestCase {
    private func recipe(_ values: [String: Any], version: Int = 3) -> StudioRecipe? {
        StudioRecipe(json: ["id": "r", "name": "Портрет", "version": version, "values": values] as [String: Any])
    }

    func testNewRecipeBody() {
        var draft = StudioDraft(json: ["prompt": "кот", "size": "832x1216", "width": 1024, "height": 1024, "seed": "42"])
        draft.loras = [StudioLora(name: "a.safetensors", strength: 0.8, strengthClip: nil)]
        var editor = StudioRecipeEditor(mode: .create, draft: draft)
        XCTAssertFalse(editor.canSave, "без названия")
        editor.name = "  Кот "
        XCTAssertTrue(editor.canSave)
        let body = editor.body
        XCTAssertEqual(Set(body.keys), ["id", "name", "values"], "лишних полей сервер не принимает")
        XCTAssertNotNil(UUID(uuidString: body["id"] as? String ?? ""))
        XCTAssertEqual(body["name"] as? String, "Кот")
        let values = body["values"] as? [String: Any] ?? [:]
        XCTAssertEqual(Set(values.keys), ["prompt", "negative", "model", "sampler", "scheduler", "denoise", "size", "width", "height",
                                          "steps", "cfg", "seed", "loras", "fast_mode"])
        XCTAssertEqual(values["width"] as? Int, 832, "стороны — из формата, а не из полей своего размера")
        XCTAssertEqual(values["height"] as? Int, 1216)
        XCTAssertEqual(values["seed"] as? String, "-1", "без галочки seed случайный")
        XCTAssertEqual((values["loras"] as? [[String: Any]])?.first?["strength_clip"] as? Double, 0.8)
        editor.fixed = true
        XCTAssertEqual((editor.body["values"] as? [String: Any])?["seed"] as? String, "42")
        for seed in ["", "-1", "1.5", "9007199254740992", "12345678901234567", "٣"] {
            editor.seed = seed
            XCTAssertFalse(editor.canSave, seed)
        }
        editor.seed = "9007199254740991"
        XCTAssertTrue(editor.canSave)
    }

    func testUpdateAndRenameBody() {
        guard let saved = recipe(["prompt": "a", "seed": "7"]) else { return XCTFail("пресет не разобран") }
        let update = StudioRecipeEditor(mode: .update, draft: StudioDraft(), recipe: saved)
        XCTAssertEqual(update.id, "r")
        XCTAssertTrue(update.fixed)
        XCTAssertEqual(update.seed, "7")
        XCTAssertEqual(Set(update.body.keys), ["version", "name", "values"])
        XCTAssertEqual(update.body["version"] as? Int, 3)
        // Название меняется и при ошибке в текущих настройках: они с ним не уходят.
        var broken = StudioDraft()
        broken.steps = 0
        let rename = StudioRecipeEditor(mode: .rename, draft: broken, recipe: saved)
        XCTAssertEqual(Set(rename.body.keys), ["version", "name"])
        XCTAssertTrue(rename.canSave)
        XCTAssertFalse(StudioRecipeEditor(mode: .update, draft: broken, recipe: saved).canSave)
    }

    /// Сервер заменяет настройки пресета целиком: без поля обновление с телефона стирало «Быстрый режим».
    func testFastModeSurvivesUpdate() {
        guard let saved = recipe(["prompt": "a", "seed": "-1", "fast_mode": true]) else { return XCTFail("пресет не разобран") }
        XCTAssertTrue(saved.draft.fast)
        var draft = saved.draft
        draft.steps = 20
        let update = StudioRecipeEditor(mode: .update, draft: draft, recipe: saved)
        XCTAssertEqual((update.body["values"] as? [String: Any])?["fast_mode"] as? Bool, true)
        XCTAssertEqual(draft.parameters["fast_mode"] as? Bool, true)
        XCTAssertEqual(draft.values["fast_mode"] as? Bool, true)
        // Другому движку поле не уходит и пресет не меняет.
        draft.model = "anima-turbo-v1.2b.safetensors"
        XCTAssertNil(draft.parameters["fast_mode"])
        XCTAssertNil(draft.values["fast_mode"])
        XCTAssertFalse(draft.recipe(seed: "-1").fast)
        // «Повторить настройки» берёт режим у арта.
        var reused = StudioDraft()
        reused.reuse(StudioJob(json: ["id": "1", "model": "anima_baseV10.safetensors", "fast_mode": true])!, keepSeed: false)
        XCTAssertTrue(reused.fast)
        reused.reuse(StudioJob(json: ["id": "2", "model": "anima_baseV10.safetensors"])!, keepSeed: false)
        XCTAssertFalse(reused.fast)
    }

    func testKleinRecipe() {
        let klein: [String: Any] = ["prompt": "a", "model": "flux3-image-klein-bf16.safetensors", "size": "ref", "upsample_prompt": true,
                                    "references": [["id": "job:1", "source": "job", "job_id": "1", "width": 832, "height": 1216] as [String: Any]],
                                    "bboxes": [["x": 0.1, "y": 0.2, "w": 0.3, "h": 0.4] as [String: Any]]]
        var editor = StudioRecipeEditor(mode: .create, draft: StudioDraft(json: klein))
        editor.name = "a"
        XCTAssertNil(editor.problem)
        let values = editor.body["values"] as? [String: Any] ?? [:]
        XCTAssertEqual(values["width"] as? Int, 848)
        XCTAssertEqual(values["size"] as? String, "ref")
        XCTAssertEqual((values["references"] as? [Any])?.count, 1)
        XCTAssertEqual((values["bboxes"] as? [Any])?.count, 1)
        XCTAssertEqual(values["upsample_prompt"] as? Bool, true)
        // У пресета другого движка остатков FLUX нет.
        var anima = StudioDraft(json: klein)
        anima.model = "anima_baseV10.safetensors"
        anima.size = "1024x1024"
        XCTAssertTrue(anima.recipe(seed: "-1").references.isEmpty)
    }

    func testChangedRecipe() {
        guard let saved = recipe(["prompt": "a", "size": "832x1216", "width": 832, "height": 1216, "seed": "-1",
                                  "loras": [["name": "l", "strength": 0.5, "strength_clip": NSNull()] as [String: Any]]]) else {
            return XCTFail("пресет не разобран")
        }
        var draft = saved.draft
        draft.seed = "15"
        draft.width = "1000"
        draft.loras[0].strengthClip = 0.5
        XCTAssertFalse(saved.differs(from: draft), "случайный seed, чужие стороны и CLIP по умолчанию — не отличия")
        draft.cfg = 5
        XCTAssertTrue(saved.differs(from: draft))
        guard let fixed = recipe(["prompt": "a", "seed": "5"]) else { return XCTFail("пресет не разобран") }
        draft = fixed.draft
        XCTAssertFalse(fixed.differs(from: draft))
        draft.seed = "6"
        XCTAssertTrue(fixed.differs(from: draft))
    }

    /// Сервер заменяет карточку целиком — превью с сайта уходит обратно.
    func testLoraNoteKeepsPreview() {
        var note = LoraNote(json: ["name": "a", "description": "d", "favorite": false, "preview": "data:image/jpeg;base64,AA=="] as [String: Any])
        note?.favorite = true
        XCTAssertEqual(note?.json["preview"] as? String, "data:image/jpeg;base64,AA==")
        XCTAssertEqual(note?.json["favorite"] as? Bool, true)
        XCTAssertEqual(note?.json["triggers"] as? String, "")
        XCTAssertNil(LoraNote(json: ["description": "x"]))
    }

    private func art(_ id: String, _ change: (inout StudioJob) -> Void = { _ in }) -> StudioJob {
        var job = StudioJob(id: id)
        change(&job)
        return job
    }

    /// Пределы и поиск уже сделанного увеличения (`ArtUpscaler.tsx`).
    func testUpscale() {
        let limits = StudioUpscale(json: ["models": [["id": "x", "name": "X"]], "max_side": 4096, "max_pixels": 16_777_216,
                                          "max_native_pixels": 20_000_000] as [String: Any])
        XCTAssertEqual(limits.models.map(\.name), ["X"])
        XCTAssertTrue(limits.fits(art("a"), 4))
        XCTAssertFalse(limits.fits(art("a") { $0.width = 1216 }, 4))
        XCTAssertTrue(limits.fits(art("a") { $0.width = 1216 }, 2))
        XCTAssertFalse(limits.fits(art("a") { $0.width = 1500 }, 2), "модель увеличивает вчетверо при любом масштабе")
        func made(_ id: String, _ status: String) -> StudioJob {
            StudioJob(json: ["id": id, "source_id": "a", "operation": "upscale", "status": status])!
        }
        XCTAssertEqual(StudioUpscale.existing(of: "a", in: [made("1", "error"), made("2", "done"), made("3", "queued")])?.id, "3")
        XCTAssertEqual(StudioUpscale.existing(of: "a", in: [made("1", "error"), made("2", "done")])?.id, "2")
        XCTAssertNil(StudioUpscale.existing(of: "b", in: [made("2", "done")]))
    }

    func testComparisonPair() {
        let upscale = StudioJob(json: ["id": "u", "source_id": "c", "operation": "upscale", "upscale_scale": 2, "upscale_model": "x"])!
        let jobs = [art("a"), upscale, art("b"), art("c")]
        XCTAssertNil(StudioComparison(jobs: [art("a")], initial: "a"))
        XCTAssertEqual(StudioComparison(jobs: jobs, initial: "u")?.b.id, "c", "к апскейлу — оригинал")
        XCTAssertEqual(StudioComparison(jobs: jobs, initial: "c")?.b.id, "a", "у последнего соседа справа нет")
        var pair = StudioComparison(jobs: jobs, initial: "a")!
        XCTAssertEqual(pair.b.id, "u")
        XCTAssertFalse(pair.select(jobs[1]))
        XCTAssertTrue(pair.select(jobs[2]))
        XCTAssertEqual([pair.a.id, pair.b.id], ["a", "b"])
        XCTAssertTrue(pair.select(jobs[0]), "второй арт пары — поменять местами")
        XCTAssertEqual([pair.a.id, pair.b.id], ["b", "a"])
        pair.replacesB = false
        XCTAssertTrue(pair.select(jobs[3]))
        XCTAssertEqual([pair.a.id, pair.b.id], ["c", "a"])
    }

    func testComparisonRows() {
        let a = art("a") { $0.seed = 0; $0.cfg = 4; $0.steps = 30; $0.prompt = "кот"; $0.loras = [] }
        let b = art("b") { $0.seed = 0; $0.cfg = 4.5; $0.steps = 30; $0.prompt = "кот"; $0.loras = [StudioLora(name: "x.safetensors", strength: 0.8)] }
        let rows = StudioComparison(jobs: [a, b], initial: "a")!.rows
        XCTAssertEqual(rows.filter(\.different).map(\.label), ["CFG", "LoRA"])
        XCTAssertEqual(rows.first { $0.label == "CFG" }?.a, "4")
        XCTAssertEqual(rows.first { $0.label == "Seed" }?.a, "0")
        XCTAssertEqual(rows.first { $0.label == "LoRA" }?.a, "Нет")
        XCTAssertEqual(rows.first { $0.label == "LoRA" }?.b, "x · 0.8 / CLIP 1")
        XCTAssertEqual(rows.first { $0.label == "Семплер" }?.a, "—")
        XCTAssertNil(rows.first { $0.label == "Апскейл" })
    }

    func testComparisonLayout() {
        let stage = CGSize(width: 380, height: 450)
        XCTAssertFalse(StudioComparison.stacked(ratio: 832.0 / 1216, in: stage, gap: 8))
        XCTAssertTrue(StudioComparison.stacked(ratio: 1216.0 / 832, in: stage, gap: 8))
        XCTAssertFalse(StudioComparison.stacked(ratio: 0, in: stage, gap: 8))
    }

    func testComparisonZoom() {
        let start = StudioCompareView()
        XCTAssertEqual(start.panned(dx: 0.3, dy: 0.3), start, "без увеличения арт не сдвигается")
        let near = start.zoomed(to: 2, at: CGPoint(x: 0.25, y: -0.25))
        XCTAssertEqual(near.zoom, 2)
        XCTAssertEqual(near.x, -0.25)
        XCTAssertEqual(near.y, 0.25)
        XCTAssertEqual(near.panned(dx: -5, dy: 5).x, -0.5)
        XCTAssertEqual(near.zoomed(to: 0.2), start)
        XCTAssertEqual(start.zoomed(to: 50).zoom, 8)
    }

    func testExportText() {
        var export = StudioExport(title: "Сохраняю арты:", total: 3)
        XCTAssertEqual(export.text, "Сохраняю арты: 1 из 3")
        export.done = 3
        XCTAssertEqual(export.text, "Сохраняю арты: 3 из 3")
    }
}
