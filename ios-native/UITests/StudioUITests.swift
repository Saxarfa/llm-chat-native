import XCTest

/// Сценарии с нажатиями в симуляторе. Приложение запускается в режиме снимков
/// (`--preview=<сцена>`): данные вымышленные, сети нет, генерация в студии изображается.
/// Каждый шаг снимается: PNG кладётся в папку из `SCREENS_DIR` (workflow передаёт её
/// через `TEST_RUNNER_SCREENS_DIR`) и прикладывается к результату теста.
final class StudioUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=\(scene)", "--probe-caret"]
        app.launch()
        return app
    }

    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENS_DIR"], !folder.isEmpty {
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
        }
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func text(_ app: XCUIApplication, beginsWith prefix: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func button(_ app: XCUIApplication, contains part: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 10) {
        let done = expectation(for: NSPredicate(format: format), evaluatedWith: element)
        wait(for: [done], timeout: timeout)
    }

    /// Сетка истории: квадратные ячейки в три колонки, без наложений (в 0.7 миниатюры раздувались).
    private func checkHistoryGrid(_ app: XCUIApplication) {
        let cells = app.buttons.matching(identifier: "studio.history.cell")
        XCTAssertGreaterThanOrEqual(cells.count, 3)
        let column = (app.windows.firstMatch.frame.width - 32) / 3 + 1
        var frames: [CGRect] = []
        for index in 0..<min(cells.count, 6) {
            let frame = cells.element(boundBy: index).frame
            XCTAssertLessThanOrEqual(frame.width, column, "ячейка \(index) шире колонки: \(frame)")
            XCTAssertEqual(frame.width, frame.height, accuracy: 2, "ячейка \(index) не квадратная: \(frame)")
            frames.append(frame)
        }
        for a in frames.indices {
            for b in frames.indices where b > a {
                XCTAssertFalse(frames[a].insetBy(dx: 1, dy: 1).intersects(frames[b]),
                               "ячейки \(a) и \(b) наложились: \(frames[a]) / \(frames[b])")
            }
        }
    }

    private func closeSheet(_ app: XCUIApplication) {
        app.swipeDown(velocity: .fast)
        sleep(1)
    }

    /// Шторка снимается, раздел открывается нижней панелью, ею же — обратно в чат.
    func testOpenStudioFromSidebar() {
        let app = launch("chat")
        let menu = app.buttons["Меню"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        XCTAssertTrue(app.buttons["Поиск сессий"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-01-sidebar")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        sleep(1)
        element(app, "tab.studio").tap()
        XCTAssertTrue(element(app, "studio.create").waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-02-studio")
        element(app, "tab.chat").tap()
        XCTAssertTrue(element(app, "chat.input").waitForExistence(timeout: 5))
    }

    func testIdeaKeepsDraftAndArtwork() {
        let app = launch("studio")
        let ideas = element(app, "studio.ideas")
        XCTAssertTrue(ideas.waitForExistence(timeout: 10))
        let prompt = element(app, "studio.prompt")
        let original = prompt.value as? String ?? ""
        ideas.tap()
        let use = element(app, "studio.idea.use")
        XCTAssertTrue(use.waitForExistence(timeout: 5))
        let center = app.windows.firstMatch.frame.midX
        let beacon = element(app, "studio.idea.StudioBeacon")
        XCTAssertTrue(beacon.waitForExistence(timeout: 5))
        XCTAssertEqual(beacon.frame.midX, center, accuracy: 3)
        XCTAssertTrue(app.staticTexts["Маяк на краю света"].exists)
        snap("ui-studio-ideas")
        element(app, "studio.idea.track").swipeLeft()
        snap("ui-studio-ideas-swiped")
        XCTAssertTrue(app.staticTexts["Лето на Ривьере"].waitForExistence(timeout: 5))
        let riviera = element(app, "studio.idea.StudioRiviera")
        XCTAssertEqual(riviera.frame.midX, center, accuracy: 3)
        use.tap()
        XCTAssertTrue(element(app, "studio.details").waitForExistence(timeout: 5))
        let value = prompt.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix(original))
        XCTAssertTrue(value.contains("Italian Riviera"))
        XCTAssertFalse(app.buttons["Остановить генерацию"].exists)
    }

    func testPromptCaret() {
        let app = launch("studio")
        let prompt = element(app, "studio.prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let small = prompt.frame.height
        prompt.tap()
        app.skipKeyboardTip()
        XCTAssertTrue(element(app, "studio.thumb").waitForExistence(timeout: 5))
        XCTAssertGreaterThan(prompt.frame.height, small + 60)
        prompt.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 3, dy: 15)).tap()
        prompt.typeText("123 ")
        let typed = expectation(for: NSPredicate(format: "value BEGINSWITH %@", "123 "), evaluatedWith: prompt)
        wait(for: [typed], timeout: 10)
        // Второе касание должно попасть между уже набранными цифрами «1» и «2».
        prompt.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 14, dy: 17)).tap()
        snap("ui-studio-middle")
        let position = prompt.label
        prompt.typeText("5")
        snap("ui-studio-caret")
        XCTAssertTrue(position.hasPrefix("Промпт · 1 ·"), "\(position), \(prompt.frame)")
        let middle = expectation(for: NSPredicate(format: "value BEGINSWITH %@", "1523 "), evaluatedWith: prompt)
        wait(for: [middle], timeout: 10)
    }

    /// Промпт → «Создать» → ход генерации → готовый арт на сцене.
    func testGenerateArt() {
        let app = launch("studio")
        let prompt = element(app, "studio.prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        prompt.tap()
        app.skipKeyboardTip()
        // Касание после текста ставит курсор в конец даже в пустой нижней части редактора.
        XCTAssertTrue(element(app, "studio.thumb").waitForExistence(timeout: 5))
        snap("ui-studio-expanded")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThanOrEqual(prompt.frame.maxY, keyboard.frame.minY + 1)
        }
        let count = (prompt.value as? String ?? "").utf16.count
        prompt.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.9)).tap()
        snap("ui-studio-end")
        let position = prompt.label
        prompt.typeText(", дракон в облаках")
        snap("ui-studio-insertion")
        XCTAssertTrue(position.hasPrefix("Промпт · \(count) ·"), "\(position), \(prompt.frame)")
        // Медленная машина CI дописывает буквы уже после набора.
        let typed = expectation(for: NSPredicate(format: "value ENDSWITH %@", ", дракон в облаках"), evaluatedWith: prompt)
        wait(for: [typed], timeout: 15)
        XCTAssertTrue((prompt.value as? String ?? "").hasSuffix(", дракон в облаках"),
                      "набранное в конце промпта: \(prompt.value as? String ?? "")")
        // Пока набирается промпт, сцены нет, а последний арт — миниатюрой в строке чипов (как на сайте).
        XCTAssertTrue(element(app, "studio.thumb").waitForExistence(timeout: 3))
        sleep(1)
        XCTAssertFalse(element(app, "studio.canvas").exists, "сцена должна прятаться на время набора")
        XCTAssertFalse(element(app, "tab.studio").exists, "с клавиатурой панели разделов нет")
        snap("ui-03-typing")
        // Клавиша ввода подписана «Готово»: нажатие прячет клавиатуру, перевода строки нет.
        prompt.typeText("\n")
        XCTAssertFalse((prompt.value as? String ?? "").contains("\n"), "«Готово» не вставляет перевод строки")
        XCTAssertTrue(element(app, "studio.canvas").waitForExistence(timeout: 3))
        // Клавиатура ещё уезжает, а поле сжимается: даём студии встать на место.
        sleep(1)

        let create = element(app, "studio.create")
        XCTAssertTrue(create.isEnabled)
        let thumbs = app.buttons.matching(identifier: "studio.thumb.strip")
        let before = thumbs.count
        create.tap()
        let stop = app.buttons["Остановить генерацию"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "плитка идущего арта в ленте")
        XCTAssertFalse(text(app, beginsWith: "Создаю арт").exists, "строки состояния нет")
        snap("ui-04-generating")
        // Готовый арт встаёт на место своей плитки: пустая с крестиком не остаётся (замечание 28.12.2026).
        wait(stop, "exists == false", timeout: 15)
        wait(thumbs.element(boundBy: 0), "selected == true")
        // Подписи артов с одним промптом равны, поэтому новый виден по числу плиток.
        XCTAssertEqual(thumbs.count, before + 1, "новый арт встал в ленту")
        sleep(1)
        snap("ui-05-done")
    }

    /// Формат, настройки, LoRA, история, сведения об арте и просмотр на весь экран.
    func testStudioPanels() {
        let app = launch("studio")
        let format = element(app, "studio.format")
        XCTAssertTrue(format.waitForExistence(timeout: 10))

        // Свайп вправо по ленте артов листает её, а не вытягивает боковое меню.
        // Открытое меню сдвигает экран студии вправо — по этому и проверяем.
        let strip = element(app, "studio.filmstrip")
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        let left = format.frame.minX
        strip.swipeRight()
        sleep(1)
        snap("ui-05b-swipe-strip")
        XCTAssertTrue(format.exists && abs(format.frame.minX - left) < 2,
                      "свайп по ленте артов сдвинул экран (открылось меню): \(format.frame.minX) vs \(left)")

        // Свайп влево по сцене листает арты, как в «Фото» (16.11.2026): выбран второй в ленте, меню закрыто.
        let thumbs = app.buttons.matching(identifier: "studio.thumb.strip")
        XCTAssertTrue(thumbs.element(boundBy: 0).isSelected, "сначала на сцене самый новый арт")
        element(app, "studio.canvas").swipeLeft()
        sleep(1)
        snap("ui-05c-swipe-stage")
        XCTAssertTrue(thumbs.element(boundBy: 1).isSelected, "свайп по сцене не перелистнул арт")
        XCTAssertEqual(format.frame.minX, left, accuracy: 2, "свайп по сцене открыл меню")
        element(app, "studio.canvas").swipeRight()
        wait(thumbs.element(boundBy: 0), "selected == true")
        thumbs.element(boundBy: 1).tap()
        wait(thumbs.element(boundBy: 1), "selected == true")

        // Контроль: свайп от самого левого края меню по-прежнему открывает,
        // иначе проверка ленты выше ничего не доказывает.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4)))
        sleep(1)
        XCTAssertTrue(!format.exists || format.frame.minX > left + 100, "свайп от края не открыл меню")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        sleep(1)
        XCTAssertTrue(format.waitForExistence(timeout: 3))
        let deadline = Date().addingTimeInterval(3)
        while abs(format.frame.minX - left) > 2, Date() < deadline { usleep(200_000) }
        XCTAssertEqual(format.frame.minX, left, accuracy: 2, "меню не закрылось")

        format.tap()
        XCTAssertTrue(app.staticTexts["Формат изображения"].waitForExistence(timeout: 5))
        snap("ui-06-format")
        button(app, contains: "Портрет").tap()
        wait(format, "label CONTAINS 'Портрет'")

        element(app, "studio.add").tap()
        let settings = app.buttons["Настройки генерации"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Настройки генерации"].waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-07-settings")
        closeSheet(app)

        element(app, "studio.loras").tap()
        XCTAssertTrue(text(app, beginsWith: "Выбрано").waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-08-loras")
        closeSheet(app)

        element(app, "studio.history").tap()
        XCTAssertTrue(app.staticTexts["История артов"].waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-09-history")
        checkHistoryGrid(app)
        closeSheet(app)

        element(app, "studio.details").tap()
        XCTAssertTrue(app.staticTexts["Об этом арте"].waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-10-details")
        button(app, contains: "На весь экран").tap()
        let close = element(app, "viewer.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-11-viewer")
        close.tap()
    }

    /// Открытие арта со сцены (переделано 18.11.2026: картинка открывалась ниже нужного и через
    /// полсекунды прыгала на место). Картинка вылетает из сцены, встаёт ровно по центру экрана и
    /// дальше не двигается, когда приходит оригинал; закрытие возвращает её на сцену.
    func testViewerOpensInPlace() {
        let app = launch("studio")
        let canvas = element(app, "studio.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        sleep(1)
        canvas.tap()
        snap("ui-14a-open")
        let picture = element(app, "viewer.image")
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        snap("ui-14b-open")
        usleep(200_000)
        snap("ui-14c-open")
        sleep(1)
        let settled = picture.frame
        snap("ui-14d-open")
        sleep(2)
        let later = element(app, "viewer.image").frame
        snap("ui-14e-open")
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(settled.midY, later.midY, accuracy: 1, "картинка сдвинулась после открытия: \(settled) → \(later)")
        XCTAssertEqual(settled.height, later.height, accuracy: 1, "картинка поменяла размер: \(settled) → \(later)")
        XCTAssertEqual(later.midY, window.midY, accuracy: 2, "картинка не по центру по высоте: \(later) в \(window)")
        XCTAssertEqual(later.midX, window.midX, accuracy: 2, "картинка не по центру по ширине: \(later) в \(window)")
        let close = element(app, "viewer.close")
        close.tap()
        usleep(150_000)
        snap("ui-14f-closing")
        wait(close, "exists == false", timeout: 5)
        snap("ui-14g-closed")
        XCTAssertTrue(element(app, "studio.canvas").waitForExistence(timeout: 3))
    }

    /// Арт на весь экран: фон размыт, смахивание вниз закрывает просмотр (с 0.13).
    func testViewerSwipeToClose() {
        let app = launch("studioArt")
        let close = element(app, "viewer.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        sleep(1)
        // Кнопка на экране: в первой сборке 0.13 размытый фон раздвигал просмотр и она уезжала за край.
        XCTAssertTrue(app.windows.firstMatch.frame.contains(close.frame), "«Закрыть» за краем экрана: \(close.frame)")
        XCTAssertTrue(close.isHittable)
        snap("ui-12-viewer-blur")
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        wait(close, "exists == false", timeout: 5)
        XCTAssertTrue(element(app, "studio.canvas").waitForExistence(timeout: 3), "после смахивания — снова студия")
        snap("ui-13-viewer-closed")
    }
}
