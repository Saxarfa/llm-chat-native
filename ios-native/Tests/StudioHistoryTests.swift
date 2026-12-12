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
        await studio.restore()
        XCTAssertEqual(studio.draft, initial)
        XCTAssertNil(studio.undo)
        studio.loop = true
        studio.reuse(art)
        XCTAssertEqual(studio.draft, initial)
    }
}
