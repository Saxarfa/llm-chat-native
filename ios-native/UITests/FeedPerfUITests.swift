import XCTest

/// 0.17.6: вход в длинную сессию и прокрутка к началу (`--preview=longThread`). Приложение с `--measure-hitches`
/// секунду после каждой смены сессии считает кадры (`HitchMeter`); итог — в журнале теста и в `perf-*.txt`
/// рядом со снимками. Порогов у замера нет: цифры сравниваются между сборками на одной машине CI.
final class FeedPerfUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=longThread", "--measure-hitches"] + extra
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

    /// Шторка чата и «Агента»: кадры за секунду после каждого открытия и закрытия.
    func testDrawerFrames() {
        for scene in ["longThread", "agent"] {
            let app = XCUIApplication()
            app.launchArguments = ["--preview=\(scene)", "--measure-hitches"]
            app.launch()
            // В сессии «Агента» шторку открывает её название.
            let menu = scene == "agent" ? element(app, "agent.sessions") : app.buttons["Меню"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10))
            sleep(2)
            for _ in 0..<4 {
                menu.tap()
                sleep(2)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
                sleep(2)
            }
            save(element(app, "perf.report").label, as: "perf-drawer-" + scene)
            app.terminate()
        }
    }

    /// Переход между сессиями «Агента»: кадры за секунду от нажатия на строку.
    func testAgentSwitchFrames() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=agent", "--measure-hitches"]
        app.launch()
        let menu = element(app, "agent.sessions")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        sleep(2)
        for title in ["Тёмная тема", "Поправить поиск по заметкам", "Тёмная тема", "График температуры"] {
            menu.tap()
            let row = app.buttons.matching(identifier: "agent.session").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            sleep(1)
            row.tap()
            sleep(2)
        }
        save(element(app, "perf.report").label, as: "perf-agent-switch")
    }

    /// Листание артов на сцене студии.
    func testArtFrames() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=studio", "--measure-hitches"]
        app.launch()
        let canvas = element(app, "studio.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        sleep(2)
        for step in 0..<6 {
            if step < 3 { canvas.swipeLeft() } else { canvas.swipeRight() }
            sleep(2)
        }
        let thumbs = app.buttons.matching(identifier: "studio.thumb.strip")
        XCTAssertTrue(thumbs.element(boundBy: 0).isSelected, "три арта вперёд и три назад")
        save(element(app, "perf.report").label, as: "perf-art")
    }

    /// Самый ранний построенный вопрос (они в дереве доступности, даже если за краем экрана).
    private func earliestBuilt(_ app: XCUIApplication) -> Int? {
        let texts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Вопрос '"))
        return texts.allElementsBoundByIndex.compactMap { Int($0.label.dropFirst("Вопрос ".count).prefix { $0.isNumber }) }.min()
    }

    private func question(_ app: XCUIApplication, _ number: Int) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Вопрос \(number):")).firstMatch
    }

    /// Протяжка ленты пальцем вниз (к началу) на `distance` pt с остановкой в конце: без инерции после отрыва.
    private func drag(_ app: XCUIApplication, by distance: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    /// Нажатие на часы (пункт 7 аудита): iOS прокручивает к началу, только если на экране одна прокрутка со
    /// `scrollsToTop` (`--dump-scrolls`), — ею должна быть лента; вложенные (код), поле ввода и закрытая шторка —
    /// без него. Само нажатие на строку состояния XCUITest в симуляторе iOS 26 не воспроизводит (0.17.6: ни касание
    /// по координатам, ни строка через SpringBoard ленту не двигали) — попытки только записываются, проверка — на iPhone.
    func testStatusBarScrollsToTop() {
        let app = launch(["--dump-scrolls"])
        let last = question(app, 24)
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        sleep(2)
        let first = earliestBuilt(app) ?? 0
        let before = visibleQuestions(app)
        let scrolls = element(app, "perf.scrolls").label
        save(scrolls, as: "perf-scrolls")
        let lines = scrolls.split(separator: "\n")
        XCTAssertTrue(lines.first?.contains("top=1") == true, "на часы отвечает одна прокрутка: \(scrolls)")
        XCTAssertTrue(lines.dropFirst().first?.hasPrefix("HostingScrollView 0,0 ") == true, "и это лента во весь экран: \(scrolls)")
        XCTAssertFalse(before.contains(first), "лента открылась у конца сессии: вопрос \(first) не на экране, \(before)")
        var tries: [String] = []
        for y in [12, 24, 40] where !visibleQuestions(app).contains(first) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 70, dy: CGFloat(y))).tap()
            sleep(2)
            tries.append("y\(y):\(visibleQuestions(app).contains(first) ? "к началу" : "нет")")
        }
        save("first=\(first) before=\(before) tries=\(tries)", as: "perf-status-bar")
        snap("ui-p3-status-bar")

        // Что лента делает дальше (0.17.7): кнопка `perf.top` запускает ту же анимированную прокрутку UIKit, что и
        // нажатие на часы. Лента открыта у конца ответа и «идёт за текстом» — раньше она тут же возвращалась вниз;
        // а доехав до верха построенной части, вставала, хотя переписка начинается выше.
        XCTAssertGreaterThan(first, 1, "при входе построен только конец сессии")
        let top = element(app, "perf.top")
        XCTAssertTrue(top.waitForExistence(timeout: 5))
        top.tap()
        sleep(6)
        let built = earliestBuilt(app) ?? 0
        let seen = visibleQuestions(app)
        snap("ui-p3-top")
        save("built=\(built) seen=\(seen)\n" + element(app, "perf.report").label, as: "perf-top")
        XCTAssertEqual(built, 1, "переписка достроена до начала")
        XCTAssertTrue(seen.contains(1), "лента доехала до первого вопроса: на экране \(seen)")
    }

    /// Ранние сообщения достраиваются сами, когда лента подходит к верху, и то, что на экране, не прыгает. Ленту ведут
    /// пальцем к началу протяжками одной длины; та, во время которой встала порция, сдвигает самый ранний построенный
    /// вопрос на столько же, на сколько обычные: порция легла над ним, а лента сдвинулась на её высоту в том же кадре.
    /// Дальше — быстрые смахивания к началу: порции встают и на ходу; замер кадров каждой порции — в `perf-earlier`.
    func testEarlierMessagesLoadInPlace() {
        let app = launch()
        loadPortionInPlace(app, name: "perf-earlier-drag")
        snap("ui-p4-earlier-landed")

        let afterDrags = earliestBuilt(app) ?? 0
        for _ in 0..<12 {
            app.swipeDown(velocity: .fast)
        }
        sleep(1)
        let afterSwipes = earliestBuilt(app) ?? 0
        snap("ui-p5-earlier-swipes")
        save("afterDrags=\(afterDrags) afterSwipes=\(afterSwipes)\n" + element(app, "perf.report").label, as: "perf-earlier")
        XCTAssertLessThan(afterSwipes, afterDrags, "на быстрых смахиваниях ранние сообщения тоже достраиваются")
    }

    /// Кадр с порцией строится 0,7 с (`--slow-portion`). В 0.22.1 лента за это время брала следующую порцию, теряла
    /// сдвиг первой и прыгала на её высоту.
    func testSlowPortionKeepsPlace() {
        loadPortionInPlace(launch(["--slow-portion"]), name: "perf-earlier-slow")
    }

    /// Ведёт ленту к началу протяжками, пока не встанет порция, и сверяет: она сдвинула ленту не больше обычного.
    private func loadPortionInPlace(_ app: XCUIApplication, name: String) {
        let last = question(app, 24)
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        sleep(2)
        let opened = earliestBuilt(app) ?? 0
        XCTAssertGreaterThan(opened, 12, "при входе построен только конец длинной сессии: с вопроса \(opened)")
        let anchor = question(app, opened)
        var moves: [Int] = []
        var landed: Int?
        for _ in 0..<14 {
            let built = earliestBuilt(app)
            let before = anchor.frame.minY
            drag(app, by: 320)
            sleep(1)
            let move = Int(anchor.frame.minY - before)
            if earliestBuilt(app) != built {
                landed = move
                break
            }
            moves.append(move)
        }
        save("opened=\(opened) moves=\(moves) landed=\(landed.map { "\($0)" } ?? "-") built=\(earliestBuilt(app) ?? 0)",
             as: name)
        guard let landed else {
            XCTFail("за 14 протяжек к началу ранние сообщения не достроились: \(moves)")
            return
        }
        let usual = moves.last ?? 300
        XCTAssertLessThan(abs(landed - usual), 120, "лента не прыгнула: протяжка с порцией сдвинула \(landed) pt, обычная — \(usual)")
    }
}
