import XCTest
@testable import LLMChat

/// Ошибки студии, найденные при разборе 28.12.2026: по тесту на каждую.
@MainActor
final class StudioRepairTests: XCTestCase {
    private func app(cache: SiteCache? = nil, _ handler: @escaping StubServer.Handler) -> (AppModel, StubServer) {
        let server = StubServer(handler)
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil), cache: cache)
        app.api = server.api
        app.screen = .studio
        return (app, server)
    }

    private func job(_ id: String, _ status: String = "done", created: Double = 1, progress: Int = 0) -> [String: Any] {
        ["id": id, "status": status, "created": created, "progress": progress, "images": status == "done" ? ["x"] : [String]()]
    }

    private func art(_ id: String, created: Double = 1) -> StudioJob { StudioJob(json: job(id, created: created))! }

    private func wait(_ seconds: Double = 2, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        return done()
    }

    /// Арт дорисовался, пока открыт чат: точка у вкладки «Студия» гаснет, телефон не вибрирует.
    func testDotGoesOutOnCompletion() async {
        var status = "generating"
        let (app, _) = app { _, _, _ in ["jobs": [self.job("a", status)], "loop": ["enabled": false]] }
        await app.studio.refreshJobs()
        XCTAssertNotNil(app.studio.pendingJob)
        app.screen = .chat
        status = "done"
        await app.studio.refreshCompletedJobs()
        XCTAssertNil(app.studio.pendingJob, "событие о готовом арте не пропадает вне студии")
    }

    /// Об ошибке и отмене событий нет: их находит слежение.
    func testDotGoesOutOnError() async {
        var status = "generating"
        let (app, server) = app { _, path, _ in
            path.hasSuffix("settings") ? ["version": 1, "values": ["prompt": "a"]] : ["jobs": [self.job("a", status)], "loop": ["enabled": false]]
        }
        let studio = app.studio
        studio.watchPause = .milliseconds(30)
        let visit = Task { await studio.run() }
        let started = await wait { studio.pendingJob != nil && studio.ready }
        XCTAssertTrue(started)
        app.screen = .chat
        visit.cancel()
        await visit.value
        status = "error"
        let gone = await wait { studio.pendingJob == nil }
        XCTAssertTrue(gone, "точка гаснет без захода в студию")
        let calls = server.log.count
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(server.log.count, calls, "работы нет — запросов тоже")
        studio.reset()
    }

    /// Ошибка прошлой попытки не висит после удачной.
    func testErrorLeavesWithNextAction() async {
        var fail = true
        let (app, _) = app { method, path, _ in
            if path.hasSuffix("/loop") {
                if fail { throw APIError(status: 503, message: "ComfyUI не запущен") }
                return ["enabled": true, "paused": false]
            }
            return ["jobs": [self.job("a")], "loop": ["enabled": !fail, "paused": false], "version": 1, "values": ["prompt": "a"]]
        }
        let studio = app.studio
        defer { studio.reset() }
        await studio.loadSettings()
        await studio.refreshJobs()
        var config = StudioConfig()
        config.online = true
        config.models = [studio.draft.model]
        studio.config = config
        await studio.toggleLoop()
        XCTAssertEqual(studio.error, "ComfyUI не запущен")
        fail = false
        await studio.toggleLoop()
        XCTAssertTrue(studio.loop)
        XCTAssertNil(studio.error)
    }

    /// Последняя генерация упала, а «Сохранено» всё равно видно.
    func testFlashIsNotHiddenByOldError() {
        let studio = StudioModel()
        var broken = StudioJob(id: "a")
        broken.status = "error"
        broken.error = "Мало памяти"
        studio.jobs = [broken]
        XCTAssertEqual(studio.shownError, "Мало памяти")
        studio.show("Сохранено в «Фото»")
        XCTAssertNil(studio.shownError)
    }

    /// ПК не принял значения: набранное остаётся, запрос не повторяется, причина названа.
    func testRefusedSettingsAreNotRepeated() async {
        var sent: [Int] = []
        let (app, _) = app { method, _, body in
            guard method == "PATCH" else { return ["version": 1, "values": ["prompt": "a"]] }
            let steps = (body["values"] as? [String: Any])?["steps"] as? Int ?? 0
            sent.append(steps)
            if steps == 99 { throw APIError(status: 400, message: "Некорректные настройки генерации") }
            return ["version": 2, "values": ["prompt": "a", "steps": steps]]
        }
        let studio = app.studio
        defer { studio.reset() }
        await studio.loadSettings()
        studio.edit { $0.steps = 99 }
        _ = await studio.flush()
        try? await Task.sleep(nanoseconds: 1_900_000_000)
        XCTAssertEqual(sent, [99], "тот же запрос не повторяется")
        XCTAssertEqual(studio.syncError, "Некорректные настройки генерации")
        XCTAssertEqual(studio.draft.steps, 99)
        await studio.refreshSettings()
        XCTAssertEqual(studio.draft.steps, 99, "сверка не стирает набранное")
        studio.edit { $0.steps = 20 }
        let saved = await studio.flush()
        XCTAssertTrue(saved)
        XCTAssertNil(studio.syncError)
    }

    /// Слова активации не переполняют промпт: предел тот же, что у поля.
    func testPromptNeverOutgrowsTheServerLimit() {
        let studio = StudioModel()
        studio.ready = true
        studio.edit { $0.prompt = String(repeating: "a", count: 15_990) }
        studio.addTriggers("длинные слова активации")
        XCTAssertEqual(studio.draft.prompt.utf16.count, 16_000)
        studio.edit { $0.negative = String(repeating: "👨‍👩‍👧‍👦", count: 4_000) }
        XCTAssertTrue(studio.draft.negative.unicodeScalars.count <= 16_000)
        studio.reset()
    }

    /// Набранное без связи переживает перезапуск, а более новая правка с ПК — главнее.
    func testUnsentPromptSurvivesRestart() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SiteCache(root: folder)
        cache.open("1")
        var version = 5, prompt = "старый", online = false
        let handler: StubServer.Handler = { method, path, body in
            guard path.hasSuffix("settings") else { return ["jobs": [[String: Any]](), "loop": ["enabled": false]] }
            if method == "PATCH" {
                guard online else { throw APIError.unreachable }
                version += 1
                prompt = (body["values"] as? [String: Any])?["prompt"] as? String ?? prompt
            }
            return ["version": version, "values": ["prompt": prompt]]
        }
        let (first, _) = app(cache: cache, handler)
        await first.studio.loadSettings()
        first.studio.edit { $0.prompt = "длинный новый" }
        _ = await first.studio.flush()
        first.studio.reset()
        cache.flush()

        online = true
        let (second, _) = app(cache: cache, handler)
        let visit = Task { await second.studio.run() }
        let sent = await wait { prompt == "длинный новый" }
        XCTAssertTrue(sent, "правка ушла после перезапуска")
        XCTAssertEqual(second.studio.draft.prompt, "длинный новый")
        visit.cancel()
        await visit.value
        second.studio.reset()
        cache.flush()
        XCTAssertNil(cache.json("studio-outbox"), "отправленное на диске не остаётся")

        online = false
        let (third, _) = app(cache: cache, handler)
        await third.studio.loadSettings()
        third.studio.edit { $0.prompt = "черновик телефона" }
        _ = await third.studio.flush()
        third.studio.reset()
        cache.flush()
        online = true
        version += 1
        prompt = "правка с ПК"
        let (fourth, _) = app(cache: cache, handler)
        let last = Task { await fourth.studio.run() }
        let ready = await wait { fourth.studio.ready }
        XCTAssertTrue(ready)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(prompt, "правка с ПК")
        XCTAssertEqual(fourth.studio.draft.prompt, "правка с ПК")
        last.cancel()
        await last.value
        fourth.studio.reset()
    }

    /// Удаление в листаемой выдаче истории: сцена встаёт на соседний арт, «Вернуть» ставит удалённый на прежнее место.
    func testDeleteKeepsPlaceInHistory() async {
        let (app, _) = app { method, path, body in
            if path.hasSuffix("/restore") { return ["job": self.job("h2")] }
            if path.hasSuffix("history/delete") { return ["batch": "b", "count": 2, "ids": body["ids"] ?? []] }
            return [:]
        }
        let studio = app.studio
        defer { studio.reset() }
        studio.jobs = [art("new", created: 100)]
        let page = (0..<5).map { art("h\($0)", created: Double(50 - $0)) }
        studio.select(page[2], from: page)
        _ = await studio.delete(page[2])
        XCTAssertEqual(studio.selected?.id, "h3", "на место удалённого встаёт следующий")
        await studio.restore()
        XCTAssertEqual(studio.sceneJobs.map(\.id), ["h0", "h1", "h2", "h3", "h4"])
        studio.selectNeighbor(page[4])
        _ = await studio.delete(page[4])
        XCTAssertEqual(studio.selected?.id, "h3", "последний — предыдущий")
        studio.selectNeighbor(page[1])
        _ = await studio.delete([page[0], page[1]])
        XCTAssertEqual(studio.selected?.id, "h2")
        _ = await studio.delete([page[2], page[3]])
        XCTAssertEqual(studio.selected?.id, "new", "выдача кончилась — снова недавние")
        XCTAssertTrue(studio.followingRecent)
    }

    /// Недописанное число держало цикл на паузе, приложение закрыли: после запуска пауза снимается, чужая остаётся.
    func testLoopPauseOfClosedAppIsLifted() async {
        var tabs: Set<String> = []
        var enabled = true
        let handler: StubServer.Handler = { method, path, body in
            if path.hasSuffix("settings") {
                if method == "PATCH", let tab = body["source_tab"] as? String {
                    if body["pause_loop"] as? Bool == true { tabs.insert(tab) } else { tabs.remove(tab) }
                }
                return ["version": 1, "values": ["prompt": "a", "seed": "7"]]
            }
            return ["jobs": [self.job("a")], "loop": ["enabled": enabled, "paused": !tabs.isEmpty]]
        }
        let (first, _) = app(handler)
        await first.studio.loadSettings()
        await first.studio.refreshJobs()
        XCTAssertTrue(first.studio.loop)
        first.studio.edit { $0.seed = "" }
        _ = await first.studio.flush()
        XCTAssertEqual(tabs.count, 1)
        first.studio.reset()

        let (second, server) = app(handler)
        await second.studio.refreshJobs()
        await second.studio.loadSettings()
        let lifted = await wait(1) { tabs.isEmpty }
        XCTAssertTrue(lifted, "пауза прежнего запуска снята")
        tabs = ["tab_site"]
        second.studio.reset()
        let (third, _) = app(handler)
        await third.studio.loadSettings()
        await third.studio.refreshJobs()
        await third.studio.refreshJobs()
        XCTAssertEqual(tabs, ["tab_site"], "пауза открытого сайта не наша")
        XCTAssertTrue(third.studio.loopPaused)
        third.studio.reset()
        enabled = false
        _ = server
    }

    /// Закрытое раньше ответа окно LoRA — не ошибка; карточки видны и без ComfyUI.
    func testLorasSurviveClosedWindow() async {
        var comfy = true
        let (app, _) = app { _, path, _ in
            if path.hasSuffix("lora-library") { return ["notes": [[String: Any]](), "sets": [["id": "s", "name": "Набор", "architecture": "anima", "loras": [["name": "a.safetensors"]]] as [String: Any]]] }
            guard comfy else { throw APIError(status: 502, message: "нет") }
            try await Task.sleep(nanoseconds: 300_000_000)
            return ["loras": [["name": "a.safetensors"]]]
        }
        let studio = app.studio
        let window = Task { await studio.loadLoras() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        window.cancel()
        await window.value
        XCTAssertNil(studio.lorasError)
        comfy = false
        await studio.loadLoras()
        XCTAssertEqual(studio.lorasError, "Не удалось загрузить LoRA из ComfyUI.")
        XCTAssertTrue(studio.libraryReady)
        XCTAssertEqual(studio.loraSets.count, 1)
        studio.reset()
    }

    /// Из «Истории» открыт единственный арт: сравнивать его есть с чем.
    func testComparisonOfSingleArt() {
        let one = art("old"), recent = [art("new"), art("old"), art("mid")]
        let list = StudioComparison.choice(scene: [one], recent: recent)
        XCTAssertEqual(list.map(\.id), ["old", "new", "mid"])
        XCTAssertEqual(StudioComparison(jobs: list, initial: "old")?.b.id, "new")
        XCTAssertEqual(StudioComparison.choice(scene: recent, recent: []).count, 3)
    }

    /// Пачка в «Фото»: не вышедшие арты — отдельно, повтор берёт только их.
    func testExportNamesWhatIsLeft() async {
        let studio = StudioModel()
        let result = await studio.each(["a", "b", "c"].map { art($0) }, title: "") { $0.id == "b" ? nil : $0.id }
        XCTAssertEqual(result.items, ["a", "c"])
        XCTAssertEqual(result.left, ["b"])
        XCTAssertFalse(result.cancelled)
    }

    /// Повтор загрузки миниатюры: обрыв — ещё раз, отказ — нет.
    func testThumbnailRetries() async {
        var tries = 0
        let value = await StudioModel.patient { () async throws -> Int in
            tries += 1
            if tries == 1 { throw APIError.unreachable }
            return 7
        }
        XCTAssertEqual(value, 7)
        XCTAssertEqual(tries, 2)
        let missing = await StudioModel.patient { () async throws -> Int in throw APIError(status: 404, message: "") }
        XCTAssertNil(missing)
    }

    /// Ход генерации не переписывает на диск всю историю.
    func testProgressDoesNotRewriteHistory() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SiteCache(root: folder)
        cache.open("1")
        var progress = 1, status = "generating"
        let (app, _) = app(cache: cache) { _, _, _ in
            ["jobs": [self.job("b", status, created: 2, progress: progress), self.job("a")], "loop": ["enabled": false]]
        }
        func saved() -> Int? { cache.flush(); return ((cache.json("studio-jobs")?["jobs"] as? [[String: Any]])?.first?["progress"] as? NSNumber)?.intValue }
        await app.studio.refreshJobs()
        XCTAssertEqual(saved(), 1)
        progress = 50
        await app.studio.refreshJobs()
        XCTAssertEqual(app.studio.pendingJob?.progress, 50)
        XCTAssertEqual(saved(), 1, "готовые те же — файл не переписан")
        status = "done"
        await app.studio.refreshJobs()
        XCTAssertEqual(saved(), 50)
    }

    /// Окно перевода закрыли раньше ответа: ответ ждёт в студии, а к другому тексту не относится.
    func testTranslationSurvivesClosedWindow() async {
        let work = StudioTranslationWork()
        let first = StudioTranslation.Request(prompt: "кот", translator: "m", mode: "text", source: "ru")
        work.text = "кот"
        work.start(first, failed: "Не вышло") { _ in
            try await Task.sleep(nanoseconds: 50_000_000)
            return "cat"
        }
        work.settle(for: first)
        let done = await wait { !work.busy }
        XCTAssertTrue(done)
        XCTAssertEqual(work.result, "cat")
        work.settle(for: StudioTranslation.Request(prompt: "пёс", translator: "m", mode: "text", source: "ru"))
        XCTAssertNil(work.result, "перевод другого текста уходит")
        XCTAssertEqual(work.text, "кот")

        work.start(first, failed: "Не вышло") { _ in throw CancellationError() }
        let failed = await wait { !work.busy }
        XCTAssertTrue(failed)
        XCTAssertEqual(work.failure, "Не вышло")
        work.reset()
        XCTAssertEqual(work.text, "")
        XCTAssertNil(work.failure)
    }

    /// Два одинаковых референса — разные строки, а удаление не меняет ключи оставшихся.
    func testReferenceRowsKeepIdentity() {
        let list = ["a", "b", "a"].compactMap { StudioReference(json: ["id": $0, "source": "upload"]) }
        guard list.count == 3 else { return XCTFail("референсы не разобраны") }
        let rows = StudioKlein.rows(list)
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        XCTAssertEqual(StudioKlein.rows(Array(list.dropFirst())).map(\.id).first, rows[1].id)
    }
}
