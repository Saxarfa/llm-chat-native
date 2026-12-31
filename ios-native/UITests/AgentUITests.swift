import XCTest

/// «Агент» ПК на вымышленной сессии (`--preview=agent`): экран, шаги, вопрос и список сессий.
final class AgentUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=\(scene)"]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func snap(_ name: String) {
        let screen = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screen)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        guard let folder = ProcessInfo.processInfo.environment["SCREENS_DIR"], !folder.isEmpty else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screen.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
    }

    func testOpenAgentFromTabs() {
        let app = launch("chat")
        let row = element(app, "tab.agent")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        sleep(1)
        row.tap()
        XCTAssertTrue(app.buttons["Меню"].firstMatch.waitForExistence(timeout: 5))
    }

    /// Шторка — своя у чата и у «Агента», и меняется вместе с разделом в обе стороны.
    func testDrawerFollowsTheSection() {
        let app = launch("chat")
        let menu = app.buttons["Меню"].firstMatch
        let chats = element(app, "sidebar.all"), agent = element(app, "agent.search")
        // Построены обе шторки, ненужная стоит за краем экрана.
        func shown(_ item: XCUIElement) -> Bool {
            item.exists && item.frame.midX > 0 && item.frame.midX < app.windows.firstMatch.frame.width
        }
        func open(_ name: String) {
            XCTAssertTrue(menu.waitForExistence(timeout: 10))
            sleep(1)
            menu.tap()
            sleep(1)
            snap(name)
        }
        func close() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            sleep(1)
        }
        XCTAssertTrue(element(app, "tab.agent").waitForExistence(timeout: 10))
        open("ui-drawer-1-chat")
        XCTAssertTrue(shown(chats))
        XCTAssertFalse(shown(agent))
        close()
        element(app, "tab.agent").tap()
        open("ui-drawer-2-agent")
        XCTAssertTrue(shown(agent), "у «Агента» своя шторка\n" + app.debugDescription)
        XCTAssertFalse(shown(chats), "сессий чата в ней нет")
        close()
        // И свайпом от левого края.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
        sleep(1)
        snap("ui-drawer-2b-agent-swipe")
        XCTAssertTrue(shown(agent))
        XCTAssertFalse(shown(chats))
        close()
        element(app, "tab.chat").tap()
        open("ui-drawer-3-back")
        XCTAssertTrue(shown(chats), "у чата снова своя")
        XCTAssertFalse(shown(agent))
    }

    func testSessionShowsStepsAndQuestion() {
        let app = launch("agent")
        XCTAssertTrue(element(app, "agent.sessions").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Чем выделять найденные слова?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Цветом фона"].exists)
        sleep(1)
        snap("ui-agent-01-session")
        let steps = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 команда'")).firstMatch
        if steps.isHittable {
            steps.tap()
            sleep(1)
            snap("ui-agent-02-steps")
        }
        let input = element(app, "agent.input")
        XCTAssertTrue(input.exists)
        app.staticTexts["Уточнить задачу"].firstMatch.tap()
        app.skipKeyboardTip()
        input.typeText("и в заголовках")
        XCTAssertTrue(element(app, "agent.send").waitForExistence(timeout: 3), "во время работы сообщение встаёт в очередь")
        XCTAssertTrue(element(app, "agent.stop").exists)
        XCTAssertTrue(app.staticTexts["Чем выделять найденные слова?"].isHittable, "вопрос стоит над полем и с клавиатурой")
        // Поле стоит над клавиатурой: обёртка экрана однажды лишила его безопасной зоны.
        XCTAssertTrue(element(app, "agent.send").isHittable, "кнопка не закрыта клавиатурой")
        snap("ui-agent-03-typing")
    }

    func testSlideAndRelease() {
        let app = launch("chat")
        let chat = element(app, "tab.chat")
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        let studio = element(app, "tab.studio")
        let workspace = element(app, "tab.workspace")
        let middle = CGVector(dx: 0.5, dy: 0.5)
        workspace.coordinate(withNormalizedOffset: middle).press(forDuration: 0.45, thenDragTo: studio.coordinate(withNormalizedOffset: middle))
        XCTAssertTrue(element(app, "studio.prompt").waitForExistence(timeout: 8))
        XCTAssertTrue(studio.isSelected)
    }

    /// Удержание открытой вкладки показывает меню: палец поднимается на строку и отпускает её.
    func testHoldOpensQuickActions() {
        let app = launch("thread")
        let chat = element(app, "tab.chat")
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        sleep(1)
        let middle = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Нижняя строка меню — «Новая сессия»: 34 pt зазора, 8 pt поля и половина строки.
        middle.press(forDuration: 0.9, thenDragTo: middle.withOffset(CGVector(dx: 10, dy: -66)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        snap("ui-sections-new")
        // Приветствие собрано из слов, поэтому тип элемента не важен.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Привет'")).firstMatch.waitForExistence(timeout: 8),
                      "открылась новая сессия\n" + app.debugDescription)
        // Отпустили на самой панели — меню закрылось, раздел прежний.
        chat.press(forDuration: 0.9)
        sleep(1)
        XCTAssertTrue(chat.isSelected)
        XCTAssertTrue(element(app, "chat.input").exists)
    }

    /// Снимки протяжки и меню: палец в этот момент держит само приложение (`--section=`).
    func testSectionPoses() {
        for pose in ["slide", "menu"] {
            let app = XCUIApplication()
            app.launchArguments = ["--preview=chat", "--section=" + pose]
            app.launch()
            sleep(3)
            snap("ui-sections-" + pose)
            app.terminate()
        }
    }

    func testAgentDrawerAndCommands() {
        let app = launch("agent")
        let title = element(app, "agent.sessions")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        XCTAssertTrue(element(app, "agent.search").waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["График температуры"].exists)
        snap("ui-agent-drawer")
        app.buttons["Закрыть"].firstMatch.tap()
        sleep(1)
        app.staticTexts["Уточнить задачу"].firstMatch.tap()
        app.skipKeyboardTip()
        let input = element(app, "agent.input")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12))
        input.typeText("/")
        XCTAssertTrue(element(app, "command.new").waitForExistence(timeout: 20), "в поле «\(input.value as? String ?? "")»")
        input.typeText("con")
        let context = element(app, "command.context")
        XCTAssertTrue(context.waitForExistence(timeout: 12))
        snap("ui-agent-commands")
        XCTAssertTrue(context.isHittable)
        XCTAssertTrue(element(app, "agent.send").isHittable)
        context.tap()
        XCTAssertTrue(app.staticTexts["Занято токенов"].waitForExistence(timeout: 8))
        snap("ui-agent-context")
    }

    func testAgentPicture() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=agent", "--sample-art"]
        app.launch()
        let picture = element(app, "agent.picture")
        XCTAssertTrue(picture.waitForExistence(timeout: 10))
        sleep(1)
        snap("ui-agent-art")
        picture.tap()
        let close = element(app, "viewer.close")
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        snap("ui-agent-viewer")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(picture.isHittable)
    }

    /// Сжатие контекста: сцена, затем на её месте черта с итогом.
    func testCompactionScene() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=agent", "--sample-compaction"]
        app.launch()
        XCTAssertTrue(element(app, "agent.squeezing").waitForExistence(timeout: 8))
        sleep(1)
        snap("ui-agent-squeezing")
        let line = element(app, "agent.summary")
        XCTAssertTrue(line.waitForExistence(timeout: 20))
        snap("ui-agent-squeeze-end")
        sleep(3)
        XCTAssertFalse(element(app, "agent.squeezing").exists)
        snap("ui-agent-squeezed")
        line.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "слова ищутся по отдельности")).firstMatch.waitForExistence(timeout: 5))
        snap("ui-agent-squeezed-open")
    }

    /// Пример живёт в ленте своей страницей, прежняя версия открывается по ссылке.
    func testVisual() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview=agent", "--sample-visual"]
        app.launch()
        XCTAssertTrue(app.webViews.sliders.firstMatch.waitForExistence(timeout: 20))
        sleep(1)
        snap("ui-agent-visual")
        app.buttons["Развернуть пример"].tap()
        // «Закрыть» есть и у шторки за краем экрана.
        let close = app.buttons.matching(NSPredicate(format: "label == 'Закрыть' AND identifier != 'agent.drawer'")).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        sleep(1)
        snap("ui-agent-visual-large")
        close.tap()
        let old = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Версия 1")).firstMatch
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.sliders.firstMatch.waitForExistence(timeout: 5))
    }

    /// Нажатая сессия открывается сразу: её название, затем лента, а возврат в прежнюю не ждёт.
    func testSwitchSession() {
        let app = launch("agent")
        // В сессии вместо «Меню» — «Назад», шторку открывает название.
        let menu = element(app, "agent.sessions")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        for (title, words) in [("Тёмная тема", "Вопрос 24"), ("Поправить поиск по заметкам", "Добавь подсветку найденного")] {
            sleep(1)
            menu.tap()
            let row = app.buttons.matching(identifier: "agent.session").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            sleep(1)
            row.tap()
            XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 5), title)
            sleep(1)
            snap("ui-agent-switch-" + (title == "Тёмная тема" ? "1" : "2"))
            XCTAssertTrue(element(app, "agent.sessions").label.contains(title))
        }
    }

    /// Проекты → сессия → назад → новая сессия с готовым к набору полем.
    func testProjectsHome() {
        let app = launch("agentSessions")
        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(identifier: "agent.home.session").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        XCTAssertTrue(row("Тёмная тема").waitForExistence(timeout: 10))
        XCTAssertTrue(row("График температуры").exists)
        XCTAssertTrue(element(app, "tab.chat").exists)
        sleep(1)
        snap("ui-agent-04-sessions")
        row("Тёмная тема").tap()
        XCTAssertTrue(app.staticTexts["Вопрос 24"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "tab.chat").exists, "в сессии вкладок нет")
        XCTAssertTrue(element(app, "agent.model").exists, "модель видна без клавиатуры")
        snap("ui-agent-05-from-home")
        element(app, "agent.back").tap()
        let fresh = app.buttons.matching(identifier: "agent.home.new").matching(NSPredicate(format: "label CONTAINS %@", "Погода")).firstMatch
        XCTAssertTrue(fresh.waitForExistence(timeout: 5))
        sleep(1)
        fresh.tap()
        XCTAssertTrue(app.staticTexts["Задача для агента"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12), "в новой сессии сразу набирают задачу\n" + app.debugDescription)
        XCTAssertTrue(element(app, "agent.sessions").label.contains("Погода"))
        snap("ui-agent-06-new")
    }

    /// Идущий ход: этап, команда и «Стоп» над полем.
    func testProgressBar() {
        let app = launch("agentLive")
        XCTAssertTrue(element(app, "agent.status").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "agent.stop").isHittable)
        snap("ui-agent-07-progress")
    }
}
