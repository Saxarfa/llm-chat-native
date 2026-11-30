import XCTest

/// 0.17.6: вход в длинную сессию и прокрутка к началу (`--preview=longThread`). Приложение с `--measure-hitches`
/// секунду после каждой смены сессии считает кадры (`HitchMeter`); итог — в журнале теста и в `perf-*.txt`
/// рядом со снимками. Порогов у замера нет: цифры сравниваются между сборками на одной машине CI.
final class FeedPerfUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=longThread", "--measure-hitches"]
        app.launch()
        return app
    }

    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = screensFolder {
            try? shot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    private func save(_ text: String, as name: String) {
        print("PERF \(name)\n\(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = screensFolder {
            try? text.write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        }
    }

    private var screensFolder: URL? {
        guard let folder = ProcessInfo.processInfo.environment["SCREENS_DIR"], !folder.isEmpty else { return nil }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Номера вопросов «Вопрос N», которые сейчас на экране.
    private func visibleQuestions(_ app: XCUIApplication) -> [Int] {
        let height = app.frame.height
        let texts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос '"))
        return texts.allElementsBoundByIndex.compactMap { text -> Int? in
            let frame = text.frame
            guard frame.maxY > 0, frame.minY < height else { return nil }
            let digits = text.label.dropFirst("Вопрос ".count).prefix { $0.isNumber }
            return Int(digits)
        }.sorted()
    }

    /// Шесть переходов шторкой между двумя длинными сессиями; после каждого — секунда замера кадров.
    func testSwitchLongChats() {
        let app = launch()
        let menu = app.buttons["Меню"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        sleep(2)
        snap("ui-p1-long-thread")
        let titles = ["Идеи для обложки альбома", "Как устроен WAL в SQLite"]
        for round in 0..<6 {
            menu.tap()
            let row = app.buttons[titles[round % 2]].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "сессия в шторке")
            sleep(1)
            row.tap()
            // Без запросов к приложению, пока идёт замер: обход дерева доступности сам тормозит ленту.
            sleep(2)
        }
        snap("ui-p2-after-switches")
        save(element(app, "perf.report").label, as: "perf-switch")
    }

    /// Самый ранний построенный вопрос (они в дереве доступности, даже если за краем экрана).
    private func earliestBuilt(_ app: XCUIApplication) -> Int? {
        let texts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос '"))
        return texts.allElementsBoundByIndex.compactMap { Int($0.label.dropFirst("Вопрос ".count).prefix { $0.isNumber }) }.min()
    }

    private func tapClock(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 70, dy: 20)).tap()
    }

    /// Нажатие на часы прокручивает ленту к началу построенной части: самый ранний построенный вопрос — на экране.
    /// (Ответы длиннее экрана, поэтому у конца сессии ни одного «Вопрос N» не видно.)
    func testStatusBarScrollsToTop() {
        let app = launch()
        let last = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос 24:'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        sleep(2)
        let first = earliestBuilt(app) ?? 0
        let before = visibleQuestions(app)
        XCTAssertFalse(before.contains(first), "лента открылась у конца сессии: вопрос \(first) не на экране, \(before)")
        tapClock(app)
        sleep(2)
        let after = visibleQuestions(app)
        save("first=\(first) before=\(before) after=\(after)", as: "perf-status-bar")
        snap("ui-p3-status-bar")
        XCTAssertTrue(after.contains(first), "после нажатия на часы на экране начало построенной части: \(after)")
    }

    /// Ранние сообщения достраиваются сами, когда лента подходит к верху, и то, что на экране, не прыгает:
    /// после нажатия на часы у верха стоит самый ранний построенный вопрос, а достроенные над ним — за краем экрана.
    /// Дальше смахиваниями вниз — до первого вопроса сессии; замер кадров каждой порции — в `perf-earlier`.
    func testEarlierMessagesLoadInPlace() {
        let app = launch()
        let last = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос 24:'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        sleep(2)
        let opened = earliestBuilt(app) ?? 0
        XCTAssertGreaterThan(opened, 12, "при входе построен только конец длинной сессии: с вопроса \(opened)")
        tapClock(app)
        sleep(3)
        let top = visibleQuestions(app)
        let loaded = earliestBuilt(app) ?? 0
        snap("ui-p4-earlier-at-top")
        save("opened=\(opened) loaded=\(loaded) visible=\(top)", as: "perf-earlier-top")
        XCTAssertLessThan(loaded, opened, "у верха ленты достроились ранние сообщения")
        XCTAssertTrue(top.contains(opened), "на экране остался вопрос, у которого остановилась прокрутка: \(top)")
        XCTAssertFalse(top.contains(loaded), "достроенные сообщения — над экраном, лента не прыгнула: \(top)")

        let first = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос 1:'")).firstMatch
        for _ in 0..<40 where !first.exists {
            app.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(first.exists, "смахиваниями дошли до первого вопроса сессии")
        sleep(1)
        snap("ui-p5-earlier-first")
        save(element(app, "perf.report").label, as: "perf-earlier")
    }
}
