import XCTest

/// 0.10: капсула ввода — меню «+», очередь вопросов, кружок контекста; «Настройки модели» из шапки.
final class ComposerUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=\(scene)"]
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

    private func text(_ app: XCUIApplication, contains part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    /// Выбор шаблона меняет обе вкладки; повторное открытие видит сохранённую раскладку.
    func testModelPanelEditor() {
        let app = launch("models")
        let panel = element(app, "picker.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        panel.tap()
        // Настройка вида лежит под списком «Мои модели».
        let layout = element(app, "shelf.layout")
        for _ in 0..<8 where !(layout.exists && layout.isHittable) { app.swipeUp() }
        layout.tap()
        let templates = element(app, "panel.template")
        XCTAssertTrue(templates.waitForExistence(timeout: 5))
        templates.tap()
        let compact = app.buttons["Компактный"].firstMatch
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        compact.tap()
        let tools = app.buttons["Поле ввода"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 5))
        tools.tap()
        XCTAssertTrue(element(app, "panel.tool.search").waitForExistence(timeout: 5))
        snap("ui-panel-tools")
        element(app, "panel.done").tap()
        XCTAssertTrue(element(app, "picker.block.all").waitForExistence(timeout: 5))
        panel.tap()
        XCTAssertTrue(templates.waitForExistence(timeout: 5))
        XCTAssertTrue(templates.label.contains("Компактный"))
        snap("ui-panel-compact")
    }

    /// «+» открывает шторку: вложения плитками, поиск, рассуждения, память, базы знаний.
    func testToolsMenu() {
        let app = launch("thread")
        let plus = element(app, "composer.tools")
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        XCTAssertTrue(element(app, "tools.photo").waitForExistence(timeout: 5), "кнопка «Фото» в заголовке")
        XCTAssertTrue(element(app, "tools.camera").exists, "строка «Камера» в первой карточке")
        XCTAssertTrue(element(app, "tools.file").exists, "строка «Добавить файлы»")
        XCTAssertTrue(app.staticTexts["Добавление в сессию"].exists)
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Память")).firstMatch.exists)
        sleep(1)
        snap("ui-c1-tools")

        // Поиск — для этого чата: выбор из меню сразу виден в строке.
        element(app, "tools.search").tap()
        let always = app.buttons["Всегда"].firstMatch
        XCTAssertTrue(always.waitForExistence(timeout: 3))
        always.tap()
        XCTAssertTrue(app.staticTexts["Всегда"].waitForExistence(timeout: 3), "в строке поиска — «Всегда»")

        element(app, "tools.knowledge").tap()
        XCTAssertTrue(app.staticTexts["Использовать базу знаний"].waitForExistence(timeout: 5), "экран баз знаний")
        sleep(1)
        snap("ui-c2-knowledge")
        app.buttons["Назад"].firstMatch.tap()
        XCTAssertTrue(element(app, "tools.knowledge").waitForExistence(timeout: 5))
    }

    /// Пока модель отвечает, набранный вопрос встаёт в очередь; его можно убрать.
    func testQueue() {
        let app = launch("streaming")
        let input = element(app, "chat.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Остановить ответ"].firstMatch.exists)
        input.tap()
        app.skipKeyboardTip()
        input.typeText("А что с водой?")
        let queue = app.buttons["Добавить в очередь"].firstMatch
        XCTAssertTrue(queue.waitForExistence(timeout: 3), "рядом со «Стоп» — кнопка очереди")
        queue.tap()
        XCTAssertTrue(text(app, contains: "В очереди").waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Остановить ответ"].firstMatch.exists, "ответ идёт дальше")
        sleep(1)
        snap("ui-c3-queue")
        app.buttons["Убрать из очереди"].firstMatch.tap()
        let row = text(app, contains: "В очереди")
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: row)
        wait(for: [gone], timeout: 6)
    }

    /// Кружок контекста с процентами — в раскрытой карточке между чипом модели и микрофоном (03.12.2026).
    func testContextRing() {
        let app = launch("thread")
        let input = element(app, "chat.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "composer.context").exists, "в строке-капсуле кружка нет")
        XCTAssertTrue(element(app, "chat.new").exists, "новая сессия в шапке")
        element(app, "chat.more").tap()
        let context = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Контекст'")).firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 3), "контекст доступен из меню")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
        input.tap()
        app.skipKeyboardTip()
        let ring = element(app, "composer.context")
        XCTAssertTrue(ring.waitForExistence(timeout: 5), "кружок в раскрытой карточке")
        XCTAssertEqual(ring.label, "Контекст: 30%")
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель:'")).firstMatch
        XCTAssertLessThan(chip.frame.maxX, ring.frame.maxX)
        XCTAssertLessThan(ring.frame.midX, element(app, "composer.mic").frame.midX)
        sleep(1)
        snap("ui-c6-ring")
        ring.tap()
        XCTAssertTrue(element(app, "context.details").waitForExistence(timeout: 5), "нажатие открывает окно «Контекст»")
        XCTAssertTrue(text(app, contains: "30%").exists)
        XCTAssertTrue(app.staticTexts["Свободно"].exists)
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Сжимать старую переписку")).firstMatch
            .waitForExistence(timeout: 5), "сжатие включается и выключается тут же")
        sleep(1)
        snap("ui-c7-context")
        element(app, "context.summary").tap()
        XCTAssertTrue(app.buttons["Убрать выжимку"].firstMatch.waitForExistence(timeout: 5), "текст выжимки и «Убрать»")
        sleep(1)
        snap("ui-c8-summary")
    }

    /// Пустое поле с клавиатурой раскрывается в карточку, а без клавиатуры складывается.
    func testCardFolds() {
        let app = launch("thread")
        let input = element(app, "chat.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        app.skipKeyboardTip()
        snap("ui-c4a-focus")
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Модель:'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "пустое поле с клавиатурой раскрывается в карточку")
        // Клавиатура только что запущенного симулятора подвисает на первой букве и теряет остальные (run 47161369316):
        // первая буква — здесь, проверка набора ниже остаётся строгой.
        app.typeText("а")
        sleep(2)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        sleep(1)
        snap("ui-c4-card")
        // Пустая карточка сворачивается после ухода клавиатуры и раскрывается повторно.
        // Клавиатуру убирает касание по ленте под последним ответом — по пустой полосе на месте прежней подписи
        // «…может ошибаться», в 24 pt под рядом значков. Ближе — зона нажатия «Поделиться» (run 44785519114 открыл её),
        // касание по абзацу ответа обрывало набор после повторного фокуса (runs 44775968054, 44781171155,
        // 44790993032), фиксированная точка попадала в таблицу, короткий свайп клавиатуру не убирает.
        let shares = app.buttons.matching(NSPredicate(format: "label == 'Поделиться'")).allElementsBoundByIndex
        guard let lastShare = shares.max(by: { $0.frame.minY < $1.frame.minY }) else {
            return XCTFail("ряд значков под последним ответом")
        }
        lastShare.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: chip)
        wait(for: [closed], timeout: 20)
        // Набор сразу после повторного фокуса обрывался на первых буквах (runs 44775968054, 44781171155):
        // ждём, пока клавиатура уйдёт и вернётся целиком.
        let keyboard = app.keyboards.firstMatch
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: keyboard)
        wait(for: [hidden], timeout: 20)
        input.tap()
        // Системная подсказка клавиатуры («Continue») может всплыть и при повторном показе.
        app.skipKeyboardTip()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "клавиатура снова на экране")
        sleep(1)
        input.typeText("Первая строка\nВторая строка")
        snap("ui-c4b-typed")
        // Медленная машина CI дописывает буквы уже после набора: ждём, потерянные не появятся и так.
        let typed = expectation(for: NSPredicate(format: "value == %@", "Первая строка\nВторая строка"), evaluatedWith: input)
        wait(for: [typed], timeout: 20)
        XCTAssertEqual(input.value as? String, "Первая строка\nВторая строка", "перенос строки сохраняется")
        XCTAssertTrue(app.buttons["Отправить"].firstMatch.isEnabled)
        XCTAssertLessThanOrEqual(chip.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        snap("ui-c4b-multiline")
    }

    /// «⋯» в шапке открывает «Настройки модели»: значения сохраняются за моделью.
    func testModelSettingsFromHeader() {
        let app = launch("thread")
        let more = app.buttons["Ещё"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let button = app.buttons["Настройки модели"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        XCTAssertTrue(app.staticTexts["Настройки модели"].waitForExistence(timeout: 5))
        XCTAssertFalse(text(app, contains: "только для этого чата").exists, "надписей про временные настройки нет")
        XCTAssertFalse(app.staticTexts["Веб-поиск"].exists, "поиск переехал в меню «+»")
        let plus = app.buttons["Увеличить: Temperature"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        XCTAssertTrue(text(app, contains: "Своё значение").waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Вернуть значения по умолчанию"].firstMatch.exists)
        sleep(1)
        snap("ui-c5-model-settings")
    }
}
