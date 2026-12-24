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

    func testOpenAgentFromSidebar() {
        let app = launch("sidebar")
        let row = element(app, "sidebar.agent")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        sleep(1)
        row.tap()
        XCTAssertTrue(app.buttons["Меню"].firstMatch.waitForExistence(timeout: 5))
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
        app.staticTexts["Задача для агента"].firstMatch.tap()
        app.skipKeyboardTip()
        input.typeText("и в заголовках")
        XCTAssertTrue(element(app, "agent.send").waitForExistence(timeout: 3), "во время работы сообщение встаёт в очередь")
        XCTAssertTrue(element(app, "agent.stop").exists)
        // Поле стоит над клавиатурой: обёртка экрана однажды лишила его безопасной зоны.
        XCTAssertTrue(element(app, "agent.send").isHittable, "кнопка не закрыта клавиатурой")
        snap("ui-agent-03-typing")
    }

    func testSessionsSheet() {
        let app = launch("agentSessions")
        XCTAssertTrue(app.staticTexts["Тёмная тема"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["График температуры"].exists)
        sleep(1)
        snap("ui-agent-04-sessions")
    }
}
