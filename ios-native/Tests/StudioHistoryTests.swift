import XCTest
@testable import LLMChat

final class StudioHistoryTests: XCTestCase {
    @MainActor
    func testHistorySelectionSurvivesQueueRefresh() {
        let studio = StudioModel()
        var old = StudioJob(id: "old")
        old.images = 1
        old.status = "done"
        var next = StudioJob(id: "neighbor")
        next.images = 1
        next.status = "done"
        studio.select(old, from: [old, next])
        var recent = StudioJob(id: "recent")
        recent.images = 1
        recent.status = "done"
        studio.jobs = [recent]
        XCTAssertEqual(studio.selected?.id, "old")
        studio.selectNeighbor(next)
        XCTAssertEqual(studio.selected?.id, "neighbor")
        XCTAssertFalse(studio.followingRecent)
        studio.select(recent)
        XCTAssertTrue(studio.followingRecent)
        XCTAssertNil(studio.selectedID)
        XCTAssertEqual(studio.selected?.id, "recent")
    }

    @MainActor
    func testUndoStudioSettings() async {
        let studio = StudioModel()
        defer { studio.reset() }
        studio.ready = true
        studio.draft = StudioDraft(json: ["prompt": "a", "seed": "42", "size": "custom", "width": "001"])
        let initial = studio.draft
        var art = StudioJob(id: "old")
        art.prompt = "b"
        art.seed = 0
        studio.reuse(art, keepSeed: true)
        XCTAssertEqual(studio.draft.seed, "0")
        XCTAssertEqual(studio.draft.prompt, "b")
        studio.busy = true
        XCTAssertFalse(studio.canReuse)
        await studio.restore()
        XCTAssertEqual(studio.draft, initial, "настройки возвращаются и во время генерации")
        XCTAssertNil(studio.undo)
        studio.busy = false
        studio.reuse(art)
        studio.loop = true
        XCTAssertFalse(studio.canRestore, "в цикле — нет")
        studio.loop = false
        await studio.restore()
        XCTAssertEqual(studio.draft, initial)
        studio.loop = true
        studio.reuse(art)
        XCTAssertEqual(studio.draft, initial)
    }

    /// «Выбрать даты»: обе границы включаются целиком, пустая граница не ограничивает.
    func testCustomPeriod() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3 * 3600) ?? .current
        let day = 86_400.0
        // 15:00 по местному времени десятого дня; полночь местного дня — на три часа раньше полуночи UTC.
        let now = Date(timeIntervalSince1970: 10 * day + 12 * 3600)
        var filter = StudioHistoryFilter(days: 7, page: 3)
        filter.pick(days: StudioHistoryFilter.customDays, now: now, calendar: calendar)
        XCTAssertEqual(filter.page, 0)
        var raw = filter.parameters(now: now, calendar: calendar)
        XCTAssertEqual(raw["after"] as? Double, 4 * day - 3 * 3600, "свои даты начинаются с прежнего периода")
        XCTAssertEqual(raw["before"] as? Double, 11 * day - 3 * 3600, "последний день — целиком")
        filter.from = Date(timeIntervalSince1970: 10 * day)
        filter.to = Date(timeIntervalSince1970: 10 * day - 5 * 3600)
        XCTAssertTrue(filter.invalidDates(calendar: calendar))
        filter.to = Date(timeIntervalSince1970: 10 * day - 2 * 3600)
        XCTAssertFalse(filter.invalidDates(calendar: calendar), "один и тот же день")
        filter.to = nil
        raw = filter.parameters(now: now, calendar: calendar)
        XCTAssertNotNil(raw["after"])
        XCTAssertNil(raw["before"])
        filter.pick(days: 0, now: now, calendar: calendar)
        XCTAssertEqual(filter, StudioHistoryFilter())
        XCTAssertNil(filter.parameters(now: now, calendar: calendar)["after"])
    }

    @MainActor
    func testUndoTitleNamesTheChange() async {
        let studio = StudioModel()
        defer { studio.reset() }
        studio.ready = true
        var art = StudioJob(id: "a")
        art.prompt = "b"
        studio.reuse(art)
        XCTAssertEqual(studio.undo, .settings(StudioDraft(), "Настройки повторены"))
    }

    /// Свободный переводчик: направление, вид перевода и адрес Google.
    func testFreeTranslation() {
        var request = StudioTranslation.Request(prompt: "cat", translator: "m", mode: "text", source: "en")
        var body = request.body(settings: ServerSettings(), serverURL: nil)
        XCTAssertEqual(body["mode"] as? String, "text")
        XCTAssertEqual(body["source"] as? String, "en")
        XCTAssertEqual(body["target"] as? String, "ru")
        XCTAssertEqual(body["text"] as? String, "cat")
        request.source = "ru"
        body = request.body(settings: ServerSettings(), serverURL: nil)
        XCTAssertEqual(body["target"] as? String, "en")
        let url = StudioTranslation.googleURL("cat", source: "en", target: "ru")?.absoluteString ?? ""
        XCTAssertTrue(url.contains("sl=en") && url.contains("tl=ru"))
        XCTAssertEqual(StudioTranslation.limit(web: true), 5000)
        XCTAssertEqual(StudioTranslation.limit(web: false), 12_000)
    }
}
