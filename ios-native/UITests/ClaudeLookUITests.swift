import XCTest

/// 0.11: вид как в приложении Claude — настройки с разделами и темой, «Недавние» с поиском,
/// «⋯» в шапке чата, ряд действий под ответом.
final class ClaudeLookUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=\(scene)"]
        app.launch()
        return app
    }

    /// Регрессия 0.14: ввод и отправка не должны оказываться под экранной клавиатурой.
    private func assertAboveKeyboard(_ control: XCUIElement, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(control.isHittable, "элемент доступен для нажатия", file: file, line: line)
        XCTAssertFalse(control.frame.isEmpty, file: file, line: line)
        XCTAssertLessThanOrEqual(control.frame.maxY, keyboard.frame.minY + 1,
                                 "элемент целиком над клавиатурой", file: file, line: line)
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

    /// Настройки: плитки темы переключают тему, «Компьютер» показывает задачи и останавливает их,
    /// «Модели» ведут в профиль модели.
    func testSettingsPages() {
        let app = launch("settings")
        XCTAssertTrue(element(app, "settings.root").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Внешний вид"].exists || app.staticTexts["Аккаунт"].exists)
        sleep(1)
        snap("ui-l1-settings")

        let root = element(app, "settings.root")
        root.swipeUp()
        let dark = element(app, "appearance.dark")
        let oled = element(app, "appearance.oled")
        XCTAssertTrue(oled.waitForExistence(timeout: 6))
        dark.tap()
        oled.tap()
        XCTAssertTrue(oled.isSelected)
        snap("ui-settings-oled")
        let light = app.buttons["Тема: Светлая"].firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 5))
        light.tap()
        XCTAssertTrue(light.isSelected, "светлая тема выбрана")
        sleep(1)
        snap("ui-l2-settings-light")
        app.buttons["Тема: Тёмная"].firstMatch.tap()
        XCTAssertFalse(element(app, "settings.instruction").exists, "«Общей инструкции» больше нет")

        // Шрифт ответов: плитка выбирается и запоминается.
        let sans = app.buttons["Шрифт ответов: Без засечек"].firstMatch
        if !sans.isHittable { root.swipeUp() }
        XCTAssertTrue(sans.waitForExistence(timeout: 5))
        sans.tap()
        XCTAssertTrue(sans.isSelected, "шрифт без засечек выбран")
        sleep(1)
        snap("ui-l2b-answer-font")
        app.buttons["Шрифт ответов: С засечками"].firstMatch.tap()
        // Листаем вверх, только пока «Компьютер» не виден: лишний свайп вниз у верхнего края
        // закрывал сам лист настроек (сборка 0.15.0, run 43779695585).
        let computer = element(app, "settings.computer")
        for _ in 0..<3 where !computer.isHittable { root.swipeDown() }

        computer.tap()
        XCTAssertTrue(app.staticTexts["Сервисы"].waitForExistence(timeout: 5))
        let stops = app.buttons.matching(identifier: "computer.stop")
        XCTAssertEqual(stops.count, 2, "две задачи можно остановить")
        sleep(1)
        snap("ui-l3-computer")
        // С 0.16 строки выше: кнопка остановки у самого низа экрана — сначала долистать к задачам.
        app.staticTexts["Сервисы"].swipeUp()
        sleep(1)
        stops.firstMatch.tap()
        let one = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: stops)
        wait(for: [one], timeout: 8)
        app.buttons["Назад"].firstMatch.tap()

        element(app, "settings.models").tap()
        let row = app.buttons.matching(identifier: "models.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        // Страница модели — сразу всё: фото, название, системный промпт и параметры ответа.
        XCTAssertTrue(element(app, "model.page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Системный промпт"].exists)
        XCTAssertTrue(element(app, "param.temperature.field").exists, "параметры ответа прямо на странице")
        XCTAssertFalse(element(app, "profile.parameters").exists, "отдельного окна параметров больше нет")
        sleep(1)
        snap("ui-l4-model-profile")
        element(app, "model.page").swipeUp()
        sleep(1)
        snap("ui-l5-model-parameters")
    }

    /// Поиск в шторке открывает лист поиска, как у Claude: «Недавние» и поле сверху, набор сужает список.
    func testSessionSearch() {
        let app = launch("sidebar")
        let search = app.buttons["Поиск сессий"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let field = element(app, "search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.buttons.matching(identifier: "search.row").count, 5)
        sleep(1)
        snap("ui-l5-search")
        app.skipKeyboardTip()
        field.typeText("плов")
        let rows = app.buttons.matching(identifier: "search.row")
        let filtered = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: rows)
        wait(for: [filtered], timeout: 5)
        snap("ui-l5b-search-keyboard")
    }

    /// Значок у «Недавних» в шторке открывает «Недавние» со временем у каждой сессии; строка поиска внизу открывает тот же лист.
    func testRecentsPage() {
        let app = launch("sidebar")
        let all = app.buttons["sidebar.all"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        sleep(1)
        all.tap()
        let field = element(app, "recents.search")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.buttons.matching(identifier: "recents.row").count, 5)
        XCTAssertTrue(element(app, "recents.filter").exists, "справа в шапке — «⋯» с фильтром")
        sleep(1)
        snap("ui-l5-recents")
        field.tap()
        XCTAssertTrue(element(app, "search.field").waitForExistence(timeout: 5), "строка поиска открывает лист поиска")
    }

    /// Капсула: без клавиатуры — строка без модели, с клавиатурой — карточка с моделью,
    /// с текстом «Отправить» становится доступной.
    func testComposerStates() {
        let app = launch("chat")
        let input = element(app, "chat.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Модель:")).firstMatch
        let send = app.buttons["Отправить"].firstMatch
        XCTAssertFalse(chip.exists, "в строке-капсуле модели нет")
        XCTAssertTrue(app.buttons["Надиктовать сообщение"].firstMatch.exists)
        XCTAssertFalse(send.exists, "в пустой капсуле диктовка")
        XCTAssertLessThan(input.frame.maxY, element(app, "tab.chat").frame.minY, "панель разделов под капсулой")
        sleep(1)
        snap("ui-k1-pill")
        input.tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "с клавиатурой — карточка с моделью")
        sleep(1)
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled, "отправлять нечего")
        snap("ui-k2-keyboard")
        app.skipKeyboardTip()
        input.typeText("Привет")
        XCTAssertTrue(send.isEnabled)
        sleep(1)
        assertAboveKeyboard(send, in: app)
        XCTAssertFalse(element(app, "tab.chat").exists, "с клавиатурой панели разделов нет")
        snap("ui-k3-text")
    }

    /// Лента уходит под шапку; когда она отлистана вверх, над полем ввода есть кнопка «вниз».
    func testFeedDownButtonAndKeyboard() {
        let app = launch("threadTop")
        let down = element(app, "feed.down")
        XCTAssertTrue(down.waitForExistence(timeout: 10), "лента не у низа — кнопка «вниз»")
        sleep(1)
        snap("ui-k4-thread-top")
        down.tap()
        sleep(1)
        snap("ui-k4b-after-down")
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: down)
        wait(for: [gone], timeout: 5)
        element(app, "chat.input").tap()
        app.skipKeyboardTip()
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель:'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "при фокусе раскрывается карточка с моделью")
        sleep(1)
        assertAboveKeyboard(element(app, "chat.input"), in: app)
        // Лента стояла у конца — конец переписки (последний абзац ответа) остаётся над полем ввода,
        // а не уходит под клавиатуру (в 0.16.4 уходил, и кнопки «вниз» не было).
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'почти всегда верный выбор'")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 3), "последний абзац последнего ответа")
        XCTAssertLessThanOrEqual(tail.frame.maxY, element(app, "chat.input").frame.minY,
                                 "конец ленты над полем ввода")
        snap("ui-k5-thread-keyboard")
    }

    /// «⋯» в шапке чата и ряд значков под ответом.
    func testHeaderMenuAndAnswerActions() {
        let app = launch("thread")
        XCTAssertTrue(app.buttons["Поделиться"].firstMatch.waitForExistence(timeout: 10), "«Поделиться» под ответом")
        XCTAssertTrue(app.buttons["Прочитать вслух"].firstMatch.exists)
        XCTAssertTrue(element(app, "composer.mic").exists, "микрофон для диктовки")
        app.buttons["Ещё"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Переименовать"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Ветки сессии"].firstMatch.exists)
        sleep(1)
        snap("ui-l6-header-menu")
    }

    /// Капсула и выбор модели как у Claude (просьба пользователя 22.11.2026): касание капсулы — клавиатура и карточка
    /// с моделью и уровнем. Чип раскрывает окно модели, клавиатура уходит.
    /// выбрали модель — окно закрывается, клавиатура и карточка возвращаются; уровень — так же; отправка — капсула вниз.
    func testCapsuleModelFlow() {
        let app = launch("thread")
        let input = element(app, "chat.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        app.skipKeyboardTip()
        let keyboard = app.keyboards.firstMatch
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель:'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "с клавиатурой — карточка с моделью")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-f1-card")

        chip.tap()
        let title = app.staticTexts["Модель"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: keyboard)
        wait(for: [hidden], timeout: 12)
        sleep(1)
        snap("ui-f2-picker-full")
        let height = app.windows.firstMatch.frame.height
        XCTAssertLessThan(title.frame.minY, height * 0.3, "окно сразу во весь экран")

        // Нижняя позиция панели остаётся доступной жестом.
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 0, dy: height * 0.31)))
        sleep(1)
        XCTAssertGreaterThan(title.frame.minY, height * 0.3)
        snap("ui-f3-picker-half")
        let low = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        low.press(forDuration: 0.15, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -height * 0.4)))
        sleep(1)
        XCTAssertLessThan(title.frame.minY, height * 0.3)

        // Модель выбрана — окно закрылось, клавиатура и карточка с новой моделью вернулись.
        let opus = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Claude Opus 5.5'")).firstMatch
        XCTAssertTrue(opus.waitForExistence(timeout: 5), "модели Claude — в главной карточке")
        opus.tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: title)
        wait(for: [closed], timeout: 5)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "после выбора клавиатура вернулась")
        let claude = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель: Claude Opus 5.5'")).firstMatch
        XCTAssertTrue(claude.waitForExistence(timeout: 5), "в карточке — выбранная модель")
        XCTAssertTrue(claude.label.contains("Средний"), "уровень Claude по умолчанию — «Средний»")
        sleep(1)
        snap("ui-f4-picked")

        // Уровень рассуждений: та же логика — окно, клавиатура уходит; закрыли — вернулась, на чипе новый уровень.
        claude.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let reasoning = element(app, "picker.reasoning")
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5))
        if !reasoning.isHittable {
            let top = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            top.press(forDuration: 0.1, thenDragTo: top.withOffset(CGVector(dx: 0, dy: -height * 0.45)))
            sleep(1)
        }
        reasoning.tap()
        let high = app.buttons["Высокий"].firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 5))
        snap("ui-f5-levels")
        high.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "после выбора уровня — снова главная страница окна")
        sleep(1)
        app.buttons["Закрыть"].firstMatch.tap()
        let closedAgain = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: title)
        wait(for: [closedAgain], timeout: 5)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "клавиатура вернулась")
        let level = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель: Claude Opus 5.5' AND label CONTAINS 'Высокий'")).firstMatch
        XCTAssertTrue(level.waitForExistence(timeout: 5), "на чипе — новый уровень")
        snap("ui-f6-level")

        // Набор после возврата клавиатуры доходит до поля целиком; отправка — клавиатура уходит, капсула опускается.
        sleep(1)
        input.typeText("Привет")
        // Симулятор CI подвисает и дописывает буквы позже; потерянные не вернутся — проверка строгая.
        let typed = expectation(for: NSPredicate(format: "value == %@", "Привет"), evaluatedWith: input)
        wait(for: [typed], timeout: 20)
        XCTAssertEqual(input.value as? String, "Привет", "набор после возврата клавиатуры")
        XCTAssertTrue(app.buttons["Отправить"].firstMatch.isEnabled)
        app.buttons["Отправить"].firstMatch.tap()
        let down = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: keyboard)
        wait(for: [down], timeout: 5)
        sleep(1)
        snap("ui-f7-sent")
    }

    /// Выбор модели: свой короткий список и весь каталог отдельной страницей.
    func testModelPickerPages() {
        let app = launch("models")
        let other = element(app, "picker.other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        sleep(1)
        snap("ui-m1-picker")
        other.tap()
        XCTAssertTrue(element(app, "phone.manage").waitForExistence(timeout: 5), "модели телефона — на странице «Все модели»")
        sleep(1)
        snap("ui-m2-other")
    }

    /// «Мои модели»: лишняя убирается нажатием, список в окне выбора сразу такой же.
    func testModelShelf() {
        let app = launch("models")
        let edit = element(app, "picker.edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        let sonnet = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Claude Sonnet 5.5'")).firstMatch
        XCTAssertTrue(sonnet.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(element(app, "shelf.done").waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-m3-shelf")
        // Строки ниже экрана список ещё не создал.
        let row = element(app, "shelf.claude/claude-sonnet-5-5")
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        element(app, "shelf.done").tap()
        XCTAssertTrue(sonnet.waitForNonExistence(timeout: 6), "убранной модели в списке нет")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Claude Opus 5.5'")).firstMatch.exists)
        snap("ui-m4-mine")
    }
}
