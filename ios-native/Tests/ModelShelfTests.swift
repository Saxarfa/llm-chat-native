import XCTest
@testable import LLMChat

/// «Мои модели» и расчёт нижней панели.
final class ModelShelfTests: XCTestCase {
    private let all = (1...10).map { "m\($0)" }

    func testSuggestedListIsShortAndKeepsTheCurrentModel() {
        let list = ModelShelf().list(available: all, favorites: ["m9"], recent: ["m7", "gone"], current: "m10")
        XCTAssertEqual(list, ["m1", "m2", "m3", "m7", "m9", "m10"], "подобранное — в порядке каталога")
        XCTAssertEqual(ModelShelf().list(available: ["a", "b"], current: "a"), ["a", "b"], "немногое показывается целиком")
    }

    func testPickedListKeepsItsOrderAndWaitsForMissingModels() {
        let shelf = ModelShelf(picked: ["m5", "gone", "m2"])
        XCTAssertEqual(shelf.list(available: all, favorites: ["m9"], current: "m2"), ["m5", "m2"])
        XCTAssertEqual(shelf.list(available: all, current: "m8"), ["m8", "m5", "m2"], "открытая модель видна всегда")
        XCTAssertEqual(shelf.picked?.count, 3)
        XCTAssertEqual(shelf.list(available: ["phone"], current: "m5"), ["phone"], "без ПК остаётся то, что есть")
    }

    func testGroupsBySource() {
        let phone = PhoneModelID.make(file: "sample.gguf")
        let options = ["groq/x", "claude/claude-opus-5-6", "qwen", phone, "chatgpt/gpt"].map {
            ModelOption(id: $0, name: $0, group: ChatConfig.group(of: $0), loaded: false)
        }
        let groups = ModelGroup.chat(options)
        XCTAssertEqual(groups.map(\.title), ["На телефоне", "На компьютере", "ChatGPT · подписка", "Claude API", "Groq API"])
        XCTAssertEqual(groups.compactMap { $0.matching("opus") }.map(\.title), ["Claude API"])
        XCTAssertEqual(groups.compactMap { $0.matching("groq") }.flatMap(\.items).map(\.id), ["groq/x"])
        XCTAssertEqual(groups.compactMap { $0.matching(" ") }.count, 5)
    }

    func testMainBlockShowsPickedModels() {
        let catalog = PanelCatalog(all.map { ModelOption(id: $0, name: $0, group: .local, loaded: false) }, preferences: ModelPickerPreferences(nil))
        let sections = catalog.sections(ModelPanel().blocks, current: "m1", recent: [], mine: ["m4", "gone", "m2"])
        XCTAssertEqual(sections["main"]?.map(\.modelID), ["m4", "m2"])
    }

    @MainActor
    func testShelvesAreSeparate() {
        let app = AppModel(preview: .chat)
        app.saveShelf(["a"], agent: false)
        app.saveShelf(["b"], agent: true)
        XCTAssertEqual(app.chatShelf.picked, ["a"])
        XCTAssertEqual(app.agentShelf.picked, ["b"])
        app.saveShelf(nil, agent: false)
        XCTAssertNil(app.chatShelf.picked)
    }

    // MARK: - Нижняя панель

    private let layout = SectionLayout(bar: CGRect(x: 42, y: 850, width: 336, height: 44), count: 4, screen: 420)

    func testFingerPicksTheTabUnderIt() {
        XCTAssertEqual([0, 45, 130, 200, 260, 377, 419].map { layout.index($0) }, [0, 0, 1, 1, 2, 3, 3])
        XCTAssertEqual(layout.center(0), 84)
        XCTAssertEqual(layout.plate(0), 78)
        XCTAssertEqual(layout.plate(200), 200)
        XCTAssertEqual(layout.plate(419), 342)
        XCTAssertTrue(layout.reaches(CGPoint(x: 100, y: 800)))
        XCTAssertFalse(layout.reaches(CGPoint(x: 100, y: 700)), "увели высоко вверх — выбор отменён")
    }

    func testMenuStaysOnScreenAndPicksRows() {
        for index in 0..<4 {
            let menu = layout.menu(index, rows: 5)
            XCTAssertGreaterThanOrEqual(menu.minX, SectionLayout.margin)
            XCTAssertLessThanOrEqual(menu.maxX, 420 - SectionLayout.margin)
            XCTAssertEqual(menu.maxY, layout.bar.midY - SectionLayout.menuGap)
        }
        let menu = layout.menu(0, rows: 5)
        XCTAssertEqual(layout.row(CGPoint(x: 100, y: menu.minY + 10), in: menu, rows: 5), 0)
        XCTAssertEqual(layout.row(CGPoint(x: 100, y: menu.maxY - 10), in: menu, rows: 5), 4)
        XCTAssertNil(layout.row(CGPoint(x: 100, y: menu.maxY + 20), in: menu, rows: 5))
        XCTAssertNil(layout.row(CGPoint(x: 400, y: menu.midY), in: menu, rows: 5))
    }
}
