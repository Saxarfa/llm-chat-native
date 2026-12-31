import XCTest
@testable import LLMChat

/// «Агент» ПК: сборка сессии из потока, блоки ленты и подписи.
final class AgentTests: XCTestCase {
    private func item(_ json: [String: Any]) -> AgentItem { AgentItem(json)! }

    private func command(_ id: String, state: String = "ok", output: String = "Код выхода: 0 · 2,1 с\nготово") -> [String: Any] {
        ["id": id, "kind": "call", "name": "run_command", "command": "npm test", "target": "npm test", "state": state, "output": output]
    }

    func testSlashCommands() {
        let state = AgentStatus(["models": ["example/one"], "efforts": ["low", "high"]])
        let options = SlashCommand.agent(state, skills: [SlashCommand("review", "Обзор", skill: true)])
        XCTAssertEqual(SlashCommand.suggestions("/thi", from: options).map(\.id), ["/thinking", "/thinking low", "/thinking high"])
        XCTAssertEqual(SlashCommand.parse("/compact   первое и второе", from: options)?.argument, "первое и второе")
        XCTAssertEqual(SlashCommand.parse("/model example/one", from: options)?.argument, "example/one")
        XCTAssertEqual(SlashCommand.parse("/review код", from: options)?.skill, true)
        XCTAssertNil(SlashCommand.parse("см. /clear", from: options))
        XCTAssertNil(SlashCommand.parse("/tmp/example", from: options))
        XCTAssertNil(SlashCommand.parse("/clear файл", from: options))
    }

    func testHelperRunsAndFailure() {
        let text = "Чтение\nЧтение\nЧтение\nЧтение — не вышло\nПоиск\nПоиск\nЧтение"
        XCTAssertEqual(AgentText.helperSteps(text), "Чтение ×2\nЧтение — не вышло\nПоиск ×2\nЧтение")
        XCTAssertTrue(item(["kind": "call", "id": "c9.1", "name": "Task"]).isHelper)
    }

    func testProjectHistory() {
        let record = item(["kind": "user", "id": "u1", "editable": true, "rewind": true,
                           "files": [["name": "a.txt", "id": "files/a"]], "pictures": [["blob": "art1"]]])
        XCTAssertTrue(record.rewind && record.editable)
        XCTAssertEqual(record.attachments.map(\.name), ["a.txt"])
        XCTAssertEqual(record.pictures, ["art1"])
        let state = AgentStatus(["contextParts": ["tools": 72, "messages": 20], "contextWindow": 1000,
                                 "compactAt": 800, "mcp": [["name": "helper", "tools": 2, "of": 4]]])
        XCTAssertEqual(state.servers, ["helper · инструментов 2 из 4"])
        XCTAssertTrue(state.estimated)
        XCTAssertEqual(state.used, 92)
        XCTAssertEqual(state.compactAt, 800)
    }

    func testTurnIsAssembled() {
        var feed = AgentFeed()
        feed.apply(["type": "snapshot", "items": [["id": "u1", "kind": "user", "text": "Поправь"]], "status": ["session": "s", "folder": "D:\\a", "busy": true]])
        XCTAssertTrue(feed.started)
        XCTAssertEqual(feed.phase(), "Работает")
        feed.apply(["type": "items", "items": [command("c2.0", state: "run", output: "")]])
        XCTAssertEqual(feed.phase(), "Выполняет команду")
        feed.apply(["type": "output", "id": "c2.0", "text": "раз\n"])
        feed.apply(["type": "output", "id": "c2.0", "text": "два\n"])
        XCTAssertEqual(feed.outputs["c2.0"], "раз\nдва\n")
        feed.apply(["type": "items", "items": [command("c2.0")]])
        XCTAssertEqual(feed.items.count, 2, "шаг заменяется, а не дописывается")
        XCTAssertNil(feed.outputs["c2.0"], "вывод готового шага лежит в нём самом")
        let start = Date()
        feed.apply(["type": "live", "text": "Гот"], now: start)
        feed.apply(["type": "live", "text": "ово"], now: start)
        XCTAssertEqual(feed.live, "Готово")
        XCTAssertEqual(feed.phase(start), "Пишет ответ")
        XCTAssertEqual(feed.phase(start.addingTimeInterval(3)), "Работает")
        feed.apply(["type": "items", "items": [["id": "t3.0", "kind": "text", "text": "Готово"], ["id": "e4", "kind": "end", "text": "Готово."]]])
        XCTAssertEqual(feed.live, "", "готовый ответ заменяет живой")
        XCTAssertEqual(feed.lastAnswer, "Готово")
        feed.apply(["type": "status", "status": ["session": "s", "busy": false]])
        XCTAssertNil(feed.phase())
    }

    /// Запрос повторён после обрыва: ответ пишется сначала и не склеивается с началом прежнего.
    func testRepeatedRequestStartsTheAnswerOver() {
        var feed = AgentFeed()
        feed.apply(["type": "snapshot", "items": [["id": "u1", "kind": "user", "text": "Поправь"]], "status": ["session": "s", "busy": true]])
        feed.apply(["type": "live", "text": "Сейчас по"])
        feed.apply(["type": "items", "items": [["id": "n4", "kind": "note", "text": "Файл изменён"]]])
        XCTAssertEqual(feed.live, "Сейчас по", "другая заметка ответу не мешает")
        for _ in 0..<2 {
            feed.apply(["type": "items", "items": [["id": "r3", "kind": "note", "text": "Повтор запроса"]]])
            XCTAssertTrue(feed.restarted)
            XCTAssertEqual(feed.live, "")
            feed.apply(["type": "live", "text": "Сейчас посмотрю"])
            XCTAssertFalse(feed.restarted)
            XCTAssertEqual(feed.live, "Сейчас посмотрю")
        }
    }

    /// Скорость локальной модели приходит пустым событием: новым словом она не считается, и статус «Работает» виден.
    func testSpeedIsNotAWord() {
        var feed = AgentFeed()
        let start = Date()
        feed.apply(["type": "snapshot", "items": [[String: Any]](), "status": ["session": "s", "busy": true]], now: start)
        feed.apply(["type": "live", "text": "Готово"], now: start)
        for second in 1...4 {
            feed.apply(["type": "live", "text": "", "tokensPerSecond": 31.5], now: start.addingTimeInterval(Double(second)))
        }
        XCTAssertEqual(feed.phase(start.addingTimeInterval(4)), "Работает")
        feed.apply(["type": "thinking"], now: start)
        feed.apply(["type": "live", "text": "", "tokensPerSecond": 31.5], now: start)
        XCTAssertTrue(feed.thinking, "и размышлений не прерывает")
        XCTAssertNil(feed.speedWords, "скорость показана только у модели на ПК")
        feed.apply(["type": "status", "status": ["session": "s", "provider": "local", "tokensPerSecond": 40.04]])
        XCTAssertEqual(feed.speedWords, "40 ток/с")
        feed.apply(["type": "live", "text": "", "tokensPerSecond": 31.5])
        XCTAssertEqual(feed.speedWords, "31,5 ток/с")
        feed.apply(["type": "status", "status": ["session": "s", "provider": "local"]])
        XCTAssertNil(feed.speedWords)
    }

    /// «Стоп» уходит сразу, картинки очереди скачиваются потом и встают по порядку; о потерянных сказано.
    @MainActor
    func testStopDoesNotWaitForPictures() async {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, path, _ in
            if path.hasSuffix("/b2") { throw APIError(status: 404, message: "Нет картинки") }
            return ["path": path]
        }
        app.api = server.api
        let agent = app.agent
        let picture: (String) -> [String: Any] = { ["blob": $0, "media": "image/png"] }
        agent.receive(["type": "snapshot", "items": [[String: Any]](), "status": ["session": "s", "folder": "D:\\a", "busy": true, "queued": [
            ["id": "u8", "kind": "user", "text": "раз", "pictures": [picture("b1"), picture("b2")]] as [String: Any],
            ["id": "u9", "kind": "user", "text": "два", "pictures": [picture("b3")]] as [String: Any],
        ]] as [String: Any]])
        await agent.stop()
        let calls = server.log.filter { $0.contains("/withdraw") || $0.contains("/stop") || $0.contains("/picture/") }
        XCTAssertEqual(Array(calls.prefix(3)), ["POST /api/agent/withdraw", "POST /api/agent/withdraw", "POST /api/agent/stop"])
        XCTAssertEqual(Set(calls.dropFirst(3)), ["GET /api/agent/picture/b1", "GET /api/agent/picture/b2", "GET /api/agent/picture/b3"])
        XCTAssertEqual(agent.draft, "раз\n\nдва")
        XCTAssertEqual(agent.pictures.map { String(decoding: $0.data, as: UTF8.self).contains("b1") }, [true, false])
        XCTAssertEqual(agent.problem, "Вернулись не все картинки: 2 из 3.")
    }

    /// Удаление из любого проекта: открытая уступает место новой, отказ виден, удалённое возвращается.
    @MainActor
    func testSessionsAreRemovedAndRestored() async {
        var sent: [[String: Any]] = []
        let listed: [String: Any] = ["projects": [["folder": "D:\\a", "sessions": [["name": "s1", "title": "Раз"], ["name": "s2", "title": "Два"]]]]]
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, path, body in
            if path.hasSuffix("_sessions") { sent = body["sessions"] as? [[String: Any]] ?? [] }
            if path == "/api/agent/projects" { return listed }
            return path == "/api/agent/delete_sessions"
                ? ["done": ["s1"], "failed": [["session": "s7", "error": "Сессия ещё работает."]]] : ["done": ["s1"], "failed": [Any]()]
        }
        app.api = server.api
        let agent = app.agent
        agent.folder = "D:\\a"
        agent.receive(["type": "snapshot", "items": [[String: Any]](), "status": ["session": "s1", "folder": "D:\\a"]])
        await agent.remove([AgentSessionRef(folder: "D:\\a", session: "s1"), AgentSessionRef(folder: "D:\\b", session: "s7")])
        let calls = server.log.filter { !$0.hasSuffix("/projects") }
        XCTAssertEqual(calls, ["POST /api/agent/new", "POST /api/agent/delete_sessions"])
        XCTAssertEqual(sent.compactMap { $0["folder"] as? String }, ["D:\\a", "D:\\b"])
        XCTAssertEqual(agent.removed, [AgentSessionRef(folder: "D:\\a", session: "s1")])
        XCTAssertEqual(agent.problem, "Сессия ещё работает.")
        await agent.restoreRemoved()
        XCTAssertEqual(sent.compactMap { $0["session"] as? String }, ["s1"])
        XCTAssertTrue(agent.removed.isEmpty)
        let project = AgentProject(["folder": "D:\\a", "sessions": [["name": "s1"], ["name": "s2"]]] as [String: Any])!
        XCTAssertEqual(AgentProject.without([AgentSessionRef(folder: "d:/A", session: "s1")], [project]).first?.sessions.map(\.id), ["s2"])
    }

    /// Чужие инструменты названы по-русски (`agentToolNames.test.ts`).
    func testToolNames() {
        XCTAssertEqual(AgentToolNames.name("mcp__browse__execute", running: true), "Работает в браузере")
        XCTAssertEqual(AgentToolNames.name("mcp__browse__execute"), "Браузер")
        XCTAssertEqual(AgentToolNames.name("mcp__Claude_Browser__navigate", running: true), "Открывает страницу")
        XCTAssertEqual(AgentToolNames.name("ToolSearch", running: true), "Подбирает инструменты")
        XCTAssertEqual(AgentToolNames.name("mcp__notion__create_page"), "notion · create page")
        XCTAssertEqual(AgentToolNames.name("mcp__0b840c8e-7a37-4910-b599-f9e3e7e8c28b__search_threads"), "search threads")
        XCTAssertEqual(AgentToolNames.name("constructor"), "constructor")
        XCTAssertNil(AgentToolNames.phase("mcp__notion__create_page"))
        XCTAssertEqual(item(["id": "c1.0", "kind": "call", "name": "mcp__browse__execute", "state": "ok"]).symbol, "macwindow")
        XCTAssertEqual(item(["id": "c1.0", "kind": "call", "name": "read_file", "target": "src/a.ts"]).title, "a.ts")
    }

    /// Лимиты названы так же, как на сайте (`agentLimits.test.ts`).
    func testLimits() {
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        func stamp(_ day: Int, _ hour: Int) -> String { ISO8601DateFormatter().string(from: date(day, hour)).replacingOccurrences(of: "Z", with: ".123456Z") }
        let now = date(27, 1, 30)
        let rows = AgentLimits.claude([
            ["kind": "session", "percent": 11, "resets_at": stamp(27, 4), "model": NSNull()],
            ["kind": "weekly_all", "percent": 16.4, "resets_at": stamp(29, 1)],
            ["kind": "weekly_scoped", "percent": 0, "resets_at": stamp(29, 1), "model": "Fable"],
            ["kind": "weekly_scoped", "percent": 91, "model": "Opus"],
            ["kind": "session", "percent": 70, "resets_at": stamp(26, 4)],
            ["kind": "monthly", "percent": 120],
        ] as [[String: Any]], now: now)
        XCTAssertEqual(rows, [AgentLimitRow(name: "5 ч", percent: 11, resets: "сброс в 04:00"),
                              AgentLimitRow(name: "Неделя", percent: 16, resets: "сброс 29 дек., 01:00"),
                              AgentLimitRow(name: "Неделя · Opus", percent: 91), AgentLimitRow(name: "Лимит", percent: 100)])
        XCTAssertEqual(AgentLimits.tight(rows)?.name, "Лимит")
        XCTAssertNil(AgentLimits.tight([AgentLimitRow(name: "5 ч", percent: 79)]))
        XCTAssertEqual(rows[2].words, "Недельный лимит Opus: 91%")
        XCTAssertEqual(rows[0].words, "Лимит 5 ч: 11%, сброс в 04:00")
        let status = AgentStatus(["model": "gpt", "providers": ["gpt": "chatgpt"], "chatgpt": ["limits": [
            "primary": ["used_percent": 26, "minutes": 10_080], "secondary": ["used_percent": 3.2, "minutes": 300]]]])
        XCTAssertEqual(AgentLimitRow.short(status.limits), "5 ч 3% · Неделя 26%")
        XCTAssertNil(AgentLimits.subscription("local"))
    }

    /// Прежние лимиты сервер отдаёт сразу и просит спросить ещё раз; второй вид в ту же минуту не спрашивает.
    @MainActor
    func testLimitsAreAskedOnce() async {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, path, _ in
            let old = path.contains("now=1")
            return ["limits": [["kind": "session", "percent": old ? 5 : 7]], "stale": old]
        }
        app.api = server.api
        await app.agent.usage.ask("claude_code", from: app)
        await app.agent.usage.ask("claude_code", from: app)
        XCTAssertEqual(server.log, ["GET /api/agent/limits?of=claude_code&now=1", "GET /api/agent/limits?of=claude_code"])
        XCTAssertEqual(app.agent.usage.rows["claude_code"]?.first?.percent, 7)
    }

    func testFindingsAndChangedInstructions() {
        let record = item(["id": "f1", "kind": "findings", "findings": [
            ["file": "src/a.ts", "line": 12, "severity": "important", "summary": "Пустой список", "scenario": "Нет заметок"], ["file": "b.ts", "severity": "nit", "summary": "Имя"]]])
        XCTAssertEqual(record.findings.map(\.place), ["src/a.ts:12", "b.ts"])
        XCTAssertEqual(record.findings.map(\.level), ["Важно", "Мелочь"])
        XCTAssertEqual(record.findings[0].words, "src/a.ts:12\nПустой список\nНет заметок")
        let asked = AgentQuestion(["folder": "D:\\a", "trusted": true, "instructions": "текст",
                                   "diff": ["files": [["path": "AGENTS.md", "added": 1, "rows": [[1, "+", "а"]] as [[Any]]] as [String: Any]]]] as [String: Any])
        XCTAssertEqual(asked?.files.first?.rows.count, 1)
    }

    /// Только что начатой сессии в списке проекта ещё нет — переименовать её всё равно можно.
    @MainActor
    func testNewSessionIsRenamed() async {
        var sent: [String: Any] = [:]
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, path, body in
            if path == "/api/agent/rename" { sent = body }
            return ["ok": true]
        }
        app.api = server.api
        await app.agent.rename("s9", in: "D:\\a", to: " Поиск ")
        XCTAssertEqual(sent["session"] as? String, "s9")
        XCTAssertEqual(sent["title"] as? String, "Поиск")
    }

    func testCardAndQuestionWaitForThePerson() {
        var feed = AgentFeed()
        feed.apply(["type": "snapshot", "items": [["id": "c5.1", "kind": "question", "state": "run",
                                                   "questions": [["question": "Какой?", "options": [["label": "А"], ["label": "Б"]], "multiSelect": false]]]],
                    "status": ["session": "s", "busy": true]])
        XCTAssertEqual(feed.question?.call.reply, 5)
        XCTAssertEqual(feed.question?.call.index, 1)
        XCTAssertEqual(feed.question?.questions.first?.options, ["А", "Б"])
        XCTAssertNil(feed.phase(), "пока ждут человека, статуса нет")
        feed.apply(["type": "card", "card": ["id": "k", "call": ["reply": 7, "index": 0], "op": "run", "lines": ["Удалить файл"], "command": ["text": "rm a"]]])
        XCTAssertEqual(feed.card?.reply, 7)
        XCTAssertEqual(feed.card?.command, "rm a")
        feed.apply(["type": "card", "card": NSNull()])
        XCTAssertNil(feed.card)
    }

    func testBlocksJoinSteps() {
        let items = [item(["id": "u1", "kind": "user", "text": "x"]), item(command("c2.0")), item(["id": "r3", "kind": "reasoning", "text": "думаю"]),
                     item(command("c4.0")), item(["id": "t5.0", "kind": "text", "text": "ответ"]), item(command("c6.0"))]
        XCTAssertEqual(AgentBlock.blocks(items).map(\.id), ["u1", "s:c2.0", "t5.0", "s:c6.0"])
    }

    /// Подробная лента: размышления видны, каждый шаг сам по себе, план скрыт.
    func testDetailedFeed() {
        let list: [[String: Any]] = [["id": "u1", "kind": "user", "text": "x"], ["id": "r2", "kind": "reasoning", "text": "думаю"], command("c3.0"),
                                     ["id": "d4", "kind": "todos"], command("c5.0"), ["id": "r6", "kind": "reasoning", "text": ""]]
        XCTAssertEqual(AgentBlock.blocks(list.map(item), detailed: true).map(\.id), ["u1", "r2", "s:c3.0", "s:c5.0"])
        var feed = AgentFeed()
        feed.detailed = true
        feed.apply(["type": "snapshot", "status": ["session": "s", "busy": true], "items": Array(list.prefix(3)), "reasoning": ["request": 4, "text": "а"]])
        let shown = feed.whole()
        feed.apply(["type": "thinking", "request": 4, "text": "б"])
        XCTAssertEqual(feed.reasoning, "аб")
        feed.apply(["type": "thinking", "request": 5, "text": "в"])
        XCTAssertEqual(feed.reasoning, "в")
        feed.apply(["type": "items", "items": [command("c5.0")]])
        XCTAssertEqual(feed.reasoning, "", "готовые размышления приходят своей частью")
        guard let (keep, tail) = feed.tail(after: shown) else { return XCTFail("изменения не замечены") }
        XCTAssertEqual((Array(shown.prefix(keep)) + tail).map(\.id), ["u1", "r2", "s:c3.0", "s:c5.0"])
    }

    /// Панель «Браузер» (`browser tabs` в `agentStream.test.ts`).
    func testBrowserPage() {
        let page = AgentBrowserPage(json: ["running": true, "seq": 4, "url": "file:///a.html", "device": "phone", "width": 390, "height": 844,
                                           "tabs": [["id": "1", "title": " Проба ", "shown": "index.html", "active": true], ["id": "2", "title": "  ", "shown": "localhost:5173/"], ["id": "3"]] as [[String: Any]],
                                           "pointer": ["x": 5, "y": 6.5, "n": 2] as [String: Any]] as [String: Any])
        XCTAssertEqual(page.tabs.map(\.label), ["Проба", "localhost:5173/", "Новая вкладка"])
        XCTAssertTrue(page.phone && !page.blank && page.tabs[0].active)
        XCTAssertEqual(page.pointer?.number, 2)
        XCTAssertTrue(AgentBrowserPage(json: ["running": true, "url": "about:blank"]).blank)
        let element = AgentBrowserElement(["selector": "body > p", "text": "Привет", "html": "<p title=\"`\">"] as [String: Any])
        XCTAssertEqual(element?.words(page: "a.html"), "Элемент страницы a.html: `body > p` · «Привет» · `<p title=\"'\">`")
        XCTAssertNil(AgentBrowserElement(NSNull()))
    }

    func testBrowserInputIsJoined() {
        var queue: [AgentBrowserInput] = []
        let steps: [AgentBrowserInput] = [.click(x: 1, y: 2, count: 1), .wheel(x: 1, y: 1, dx: 0, dy: 10), .wheel(x: 2, y: 2, dx: 1, dy: 5), .text("д"), .text("а"), .enter]
        for next in steps { AgentBrowserInput.add(next, to: &queue) }
        XCTAssertEqual(queue, [.click(x: 1, y: 2, count: 1), .wheel(x: 2, y: 2, dx: 1, dy: 15), .text("да"), .enter])
        XCTAssertEqual(queue[0].events.compactMap { $0["kind"] as? String }, ["move", "down", "up"])
        XCTAssertEqual(queue[3].events.compactMap { $0["vk"] as? Int }, [13, 13])
    }

    // MARK: - Визуализации (`agentVisual.test.ts`)

    private let example = "```visualize График\n<div id=\"graph\"></div>\n```"

    private func reply(_ id: String, _ key: String, _ title: String = "График") -> AgentItem {
        let text = example.replacingOccurrences(of: "График", with: (key.isEmpty ? "" : "id=\(key) ") + title).replacingOccurrences(of: "graph", with: id)
        return item(["id": id, "kind": "text", "text": text])
    }

    func testVisualBlocks() {
        let two = AgentVisual.blocks("Введение\r\n" + example.replacingOccurrences(of: "\n", with: "\r\n") + "\nИтог\n" + example)
        XCTAssertEqual(two.keys.sorted(), [1, 3])
        XCTAssertTrue(two.values.allSatisfy { $0.title == "График" && $0.ready && $0.html == "<div id=\"graph\"></div>" })
        for text in [example.replacingOccurrences(of: "visualize", with: "html"), example.replacingOccurrences(of: "visualize", with: "visualize-me"),
                     "> " + example.replacingOccurrences(of: "\n", with: "\n> "), "- " + example.replacingOccurrences(of: "\n", with: "\n  "),
                     "````md\n" + example + "\n````"] {
            XCTAssertTrue(AgentVisual.blocks(text).isEmpty, text)
        }
        for tail in ["", "``", "```ещё текст", "~~~", "    ```"] {
            XCTAssertEqual(AgentVisual.blocks(String(example.dropLast(3)) + tail).values.map(\.closed), [false], tail)
        }
        XCTAssertNil(AgentVisual.size("42"))
        XCTAssertNil(AgentVisual.size(-1))
        XCTAssertEqual([1, 179.3, 999_999].map { AgentVisual.size($0) }, [64, 180, 800])
        XCTAssertEqual(AgentVisual.identity("id=Plot График").key, "plot")
        XCTAssertEqual(AgentVisual.identity("").title, "Визуализация")
        for dark in [true, false] {
            let page = AgentVisual.page("<b>пример</b>", dark: dark) ?? ""
            XCTAssertTrue(page.contains("default-src 'none'") && page.hasSuffix("<b>пример</b>"))
        }
    }

    func testVisualVersions() {
        var history = AgentVisual.History()
        let one = reply("a", "plot"), other = reply("b", "second"), newer = reply("c", "plot", "Гистограмма")
        let entries = history.entries([one, other, newer])
        XCTAssertEqual(entries["a"]?.versions.map(\.id), ["a", "c"])
        XCTAssertEqual(entries["c"]?.at, 1)
        XCTAssertEqual(entries["b"]?.versions.count, 1)
        XCTAssertEqual(history.pending(" id=plot Гистограмма"), "Обновляю визуализацию")
        XCTAssertEqual(history.pending(" id=another График"), "Создаю визуализацию")
        XCTAssertEqual(history.entries([one, item(["id": "clear", "kind": "note", "cleared": true]), newer])["c"]?.at, 0)
        // Прежние ответы без имени связывает только явная просьба о правке того же названия.
        let edit = item(["id": "u2", "kind": "user", "text": "Улучши"]), plain = reply("a", ""), second = reply("b", "")
        XCTAssertEqual(history.entries([plain, second])["b"]?.at, 0)
        XCTAssertEqual(history.entries([plain, edit, second])["b"]?.at, 1)
        XCTAssertEqual(history.entries([plain, edit, reply("c", "plot")])["c"]?.at, 1)
        XCTAssertEqual(history.entries([plain, edit, reply("b", "", "Таблица")])["b"]?.at, 0)
        // Оборванный, вложенный и неоднозначный ответы прежнего окна не заменяют.
        for text in [String(one.text.dropLast(3)), "~~~~md\n" + one.text + "\n~~~~", one.text + "\n" + example] {
            let found = history.entries([one, edit, item(["id": "b", "kind": "text", "text": text])])
            XCTAssertEqual(found["a"]?.versions.count, 1)
            XCTAssertNil(found["b"])
        }
    }

    /// Код примера в живой ответ не попадает, чтение навыка в ленте не показано.
    @MainActor
    func testVisualIsNotWrittenOut() {
        let live = "Вот пример:\n\n```visualize id=plot График\n<div>"
        let start = AgentVisual.start(in: live)
        XCTAssertEqual(start.map { String(live[..<$0.place]) }, "Вот пример:\n\n")
        XCTAssertNil(AgentVisual.start(in: "Блок ```visualize в строке"))
        XCTAssertNil(AgentVisual.start(in: "```visualize-me\n"))
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        agent.hide()
        agent.receive(["type": "snapshot", "items": [["id": "u1", "kind": "user", "text": "Нарисуй"]], "status": ["session": "s", "folder": "D:\\a", "busy": true]])
        agent.receive(["type": "live", "text": live])
        XCTAssertEqual(agent.live.content.source, "Вот пример:\n\n")
        let skill = item(["id": "c1.0", "kind": "call", "name": "read_file", "target": "C:\\x\\visualize\\SKILL.md", "state": "ok"])
        XCTAssertTrue(AgentBlock.blocks([skill]).isEmpty)
        XCTAssertEqual(AgentBlock.blocks([skill], detailed: true).count, 1)
        XCTAssertEqual(skill.title, "Навык визуализации")
    }

    /// Файл через «@» (`agentStream.test.ts`).
    func testMention() {
        XCTAssertEqual(AgentMention.at("глянь @src/ap", 13), AgentMention.Spot(start: 6, query: "src/ap"))
        XCTAssertNil(AgentMention.at("почта a@b", 9))
        XCTAssertNil(AgentMention.at("@a b", 4))
        let next = AgentMention.put("глянь @src/ap и всё", 13, "src/app.ts")
        XCTAssertEqual(next.text, "глянь @src/app.ts и всё")
        XCTAssertEqual(next.caret, 18)
        XCTAssertEqual(AgentMention.put("@", 1, "my dir/a.ts").text, "@\"my dir/a.ts\" ")
        XCTAssertEqual(AgentMention.put("👍 @a", 5, "b.ts").text, "👍 @b.ts ")
        XCTAssertEqual(AgentMention.name("src/app.ts").name, "app.ts")
        XCTAssertEqual(AgentMention.name("src/core/").name, "core/")
        XCTAssertEqual(AgentMention.name("src/core/").place, "src")
    }

    func testSpending() {
        let samples = [(100, 0), (150, 100), (120, 90), (400, 110)].enumerated().map { AgentSample(offset: $0.offset, total: $0.element.0, cached: $0.element.1) }
        XCTAssertEqual(AgentSpending.bars(samples, .added, most: 10).map(\.value), [0, 50, 0, 280])
        XCTAssertEqual(AgentSpending.bars(samples, .added, most: 2), [.init(from: 1, to: 2, value: 50), .init(from: 3, to: 4, value: 280)])
        XCTAssertEqual(AgentSpending.bars(samples, .total, most: 2).map(\.value), [150, 400])
        XCTAssertEqual(AgentSpending.bars(samples, .cached, most: 10).map(\.value), [0, 100, 90, 110])
        XCTAssertTrue(AgentSpending.bars([], .total, most: 10).isEmpty)
        XCTAssertEqual(AgentStatus(["contextUsage": ["input": 10, "cache_read": 80, "cache_write": 10, "output": 5]]).cacheRate, 0.8)
    }

    func testFailures() {
        XCTAssertNil(item(command("c1.0")).failure)
        XCTAssertEqual(item(command("c1.0", output: "Код выхода: 101 · 1 с\nerror")).failure, "код 101")
        XCTAssertEqual(item(command("c1.0", state: "cancelled")).failure, "Не выполнено")
        XCTAssertEqual(item(command("c1.0")).printed, "готово")
        XCTAssertEqual(item(["id": "c1.0", "kind": "call", "name": "read_file", "output": "Код выхода в тексте"]).printed, "Код выхода в тексте")
    }

    func testSummaryAndTitles() {
        let edit = item(["id": "c1.0", "kind": "call", "name": "edit_file", "target": "src\\a.ts", "state": "ok",
                         "diff": ["files": [["path": "src/a.ts", "what": "changed", "added": 2, "removed": 1, "rows": [[1, "-", "а"], NSNull(), [3, "+", "б"]]]]]])
        XCTAssertEqual(edit.files.first?.rows.count, 3)
        XCTAssertNil(edit.files.first?.rows[1])
        XCTAssertEqual(edit.title, "a.ts")
        XCTAssertEqual(AgentText.summary([edit, item(command("c2.0")), item(command("c3.0"))]), "a.ts · 2 команды")
        XCTAssertEqual(AgentText.summary([item(command("c2.0"))]), "1 команда")
        XCTAssertEqual(AgentText.shortCommand("\n cd a \nls"), "cd a …")
        XCTAssertEqual(AgentText.modelName("claude-code/claude-opus-5-6"), "Opus 5.6")
        XCTAssertEqual(AgentText.modelName("claude-opus-5"), "Opus 5")
        XCTAssertEqual(AgentText.modelName("gpt-6.1-sol"), "GPT-6.1 Sol")
        XCTAssertEqual(AgentText.modelName("qwen4-35b-a3b"), "qwen4-35b-a3b")
        XCTAssertEqual(AgentText.sessionTitle("поправь поиск"), "Поправь поиск")
        XCTAssertEqual(AgentText.sessionTitle("npm test"), "npm test")
        XCTAssertEqual(AgentText.forkTitle("Ветка · Ветка · Поиск"), "Ветка · Поиск")
        XCTAssertEqual(AgentText.userWords("Проверь\n\n[Проверка] Найди ошибки в этих изменениях."), "Проверь")
        XCTAssertEqual(AgentText.userWords("Обычный [План] текст"), "Обычный [План] текст")
        XCTAssertEqual(AgentText.lastLines("а\nб\nв\n\n", 2), "б\nв")
        XCTAssertEqual(AgentText.lastLines("а\n\nб", 2), "\nб")
        XCTAssertEqual(AgentText.lastLines("одна", 6), "одна")
        XCTAssertEqual(AgentText.lastLines("\n\n", 3), "")
    }

    /// Лента, собранная по кускам с конца, та же, что собранная целиком.
    func testTailMatchesTheWholeFeed() {
        var feed = AgentFeed(), shown: [AgentBlock] = []
        func step(_ items: [[String: Any]], keep expected: Int) {
            feed.apply(["type": "items", "items": items])
            guard let (keep, tail) = feed.tail(after: shown) else { return XCTFail("изменения не замечены") }
            XCTAssertEqual(keep, expected)
            shown.replaceSubrange(keep..., with: tail)
            XCTAssertEqual(shown, AgentBlock.blocks(feed.items))
        }
        step([["id": "u1", "kind": "user", "text": "Сделай"]], keep: 0)
        step([["id": "r1", "kind": "reasoning", "text": "…"], command("c1", state: "run")], keep: 1)
        step([command("c1"), command("c2", state: "run")], keep: 1)
        step([["id": "d1", "kind": "todos"], command("c2"), command("c3")], keep: 1)
        step([["id": "t1", "kind": "text", "text": "Готово"]], keep: 1)
        step([["id": "u2", "kind": "user", "text": "Ещё"]], keep: 3)
        step([command("c1", output: "Код выхода: 1 · 1 с")], keep: 1)
        XCTAssertNil(feed.tail(after: shown))
    }

    func testOpeningIsMeasuredByHeight() {
        let short = (0..<200).map { AgentBlock.item(item(["id": "t\($0)", "kind": "text", "text": "Да"])) }
        let long = short.map { AgentBlock.item(item(["id": $0.id, "kind": "text", "text": String(repeating: "слово ", count: 2000)])) }
        XCTAssertEqual(200 - AgentBudget.openingSkip(long), 3)
        let taken = 200 - AgentBudget.openingSkip(short)
        XCTAssertTrue(taken > 10 && taken < 40)
        XCTAssertEqual(AgentBudget.openingSkip(Array(short.prefix(2))), 0)
        XCTAssertEqual(AgentBudget.openingSkip([]), 0)
        XCTAssertEqual(AgentBudget.count(short, before: 1, budget: AgentBudget.portion, least: 2, most: 30), 1)
    }

    func testFolders() {
        XCTAssertTrue(AgentText.sameFolder("D:\\App\\LLM Chat\\", "d:/app/llm chat"))
        XCTAssertFalse(AgentText.sameFolder("D:\\app", nil))
        XCTAssertEqual(AgentText.inside("C:\\", "Users"), "C:\\Users")
        XCTAssertEqual(AgentText.inside("C:\\Users", "qa"), "C:\\Users\\qa")
        XCTAssertEqual(AgentText.folderName("D:\\app\\LLM Chat"), "LLM Chat")
    }

    func testStatus() {
        let status = AgentStatus(["context": 0, "contextParts": ["system": 400, "tools": 600], "contextWindow": 10_000, "style": "classic", "styleChosen": NSNull(),
                                  "models": ["qwen", "claude-opus-5-5"], "providers": ["qwen": "local", "claude-opus-5-5": "claude"]])
        XCTAssertEqual(status.share, 0.1)
        XCTAssertTrue(status.needsStyle(started: false))
        XCTAssertFalse(status.needsStyle(started: true))
        XCTAssertTrue(AgentStatus(["style": "freehand"]).needsStyle(started: true))
        XCTAssertEqual(status.groups().map(\.title), ["Claude API", "Локальные"])
        let code = AgentStatus(["model": "claude-code/a", "models": ["claude-code/a", "claude-code/b", "claude-code/c"],
                                "providers": ["claude-code/a": "claude_code", "claude-code/b": "claude_code", "claude-code/c": "claude_code"]])
        let menu = ModelPickerPreferences(["hidden": ["claude-code/a"], "order": ["claude-code/c"]] as [String: Any])
        XCTAssertEqual(code.groups(menu.agentModels).first?.models, ["claude-code/c", "claude-code/b", "claude-code/a"], "текущая модель видна и скрытой")
    }

    func testAnswersAndForeignFiles() {
        let asked = item(["id": "c1.0", "kind": "question", "answer": "Человек выбрал: «YAML».\nЧеловек ответил: и покороче"])
        XCTAssertEqual(AgentText.answers(asked), ["YAML — и покороче"])
        let two = item(["id": "c1.0", "kind": "question", "answer": "Вопрос: Раз?\nЧеловек выбрал: «А», «Б».\nВопрос: Два?\nЧеловек ответил: да"])
        XCTAssertEqual(AgentText.answers(two), ["А, Б", "да"])
        let items = [item(["id": "e1", "kind": "end", "text": "Готово."]),
                     item(["id": "n2", "kind": "note", "bad": true, "text": "Правки хода не отменены: после хода изменены: a.txt, b.txt."])]
        XCTAssertEqual(AgentFeed.foreign(items, after: "e1"), "a.txt, b.txt")
        XCTAssertNil(AgentFeed.foreign(items, after: "n2"))
    }

    /// Размеры сжатия — по замерам журнала; само оно началось, если шло посреди хода.
    func testCompactionSizes() {
        var feed = AgentFeed()
        feed.apply(["type": "snapshot", "status": ["session": "s"], "contextSamples": [["offset": 1, "total": 900], ["offset": 4, "total": 120]],
                    "items": [["id": "u1", "kind": "user", "text": "а"], ["id": "t1", "kind": "text", "text": "б"],
                              ["id": "s1", "kind": "summary", "text": "в"], ["id": "t2", "kind": "text", "text": "г"]]])
        XCTAssertEqual(feed.compaction("s1"), AgentCompaction(before: 900, after: 120, auto: true))
        feed.apply(["type": "items", "items": [["id": "e1", "kind": "end"], ["id": "s2", "kind": "summary", "text": "д"]]])
        XCTAssertEqual(feed.compaction("s2"), AgentCompaction(before: 120, after: nil, auto: false))
        feed.apply(["type": "items", "items": [["id": "t3", "kind": "text", "text": "е"]], "contextSamples": [["offset": 7, "total": 40]]])
        XCTAssertEqual(feed.compaction("s2").after, 40)
        XCTAssertEqual(AgentText.clock(11), "11 с")
        XCTAssertEqual(AgentText.clock(125), "2 мин 05 с")
    }

    private func sample(_ session: String, _ items: [[String: Any]], compacting: Bool = false) -> [String: Any] {
        ["type": "snapshot", "items": items, "status": ["session": session, "folder": "D:\\a", "busy": compacting, "compacting": compacting] as [String: Any]]
    }

    /// Выбранная сессия встаёт сразу: новая — пустой страницей, недавняя — своей лентой.
    @MainActor
    func testTurnShowsTheChosenSessionAtOnce() {
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        agent.receive(sample("a", [["id": "u1", "kind": "user", "text": "первая"]]))
        agent.turn(to: "b", in: "D:\\a")
        XCTAssertEqual(agent.session, "b")
        XCTAssertTrue(agent.loading)
        XCTAssertTrue(agent.blocks.isEmpty)
        XCTAssertFalse(agent.ready, "пока сервер не ответил, действия закрыты")
        agent.receive(sample("b", [["id": "u1", "kind": "user", "text": "вторая"]]))
        XCTAssertFalse(agent.loading)
        XCTAssertTrue(agent.ready)
        agent.turn(to: "a", in: "D:\\a")
        XCTAssertFalse(agent.loading)
        XCTAssertEqual(agent.session, "a")
        guard case .item(let item)? = agent.blocks.first else { return XCTFail("лента пуста") }
        XCTAssertEqual(item.text, "первая")
    }

    /// Список проектов уступает место новой сессии, только когда пришёл её снимок: набранное не достаётся прежней.
    @MainActor
    func testHomeAndNewSession() async {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, path, _ in path == "/api/agent/open" ? ["folder": "D:\\b"] : ["ok": true] }
        app.api = server.api
        let agent = app.agent
        XCTAssertTrue(agent.home)
        agent.receive(sample("a", [["id": "u1", "kind": "user", "text": "первая"]]))
        XCTAssertTrue(agent.home, "снимок сам сессию не открывает")
        await agent.open("D:\\a", session: "a")
        XCTAssertFalse(agent.home)
        agent.goHome()
        XCTAssertTrue(agent.home)
        await agent.renew(in: "D:\\b")
        XCTAssertTrue(agent.home)
        let before = agent.blank
        agent.receive(sample("b", []))
        XCTAssertFalse(agent.home)
        XCTAssertEqual(agent.blank, before + 1)
        agent.goHome()
        agent.receive(sample("b", []))
        XCTAssertTrue(agent.home, "повторный снимок со списка не уводит")
        // Та же папка: сервер начинает сессию на месте, и прежняя ещё может прислать снимок.
        agent.receive(sample("b", [["id": "u1", "kind": "user", "text": "вторая"]]))
        await agent.renew(in: "D:\\a")
        agent.receive(sample("b", [["id": "u1", "kind": "user", "text": "вторая"]]))
        XCTAssertTrue(agent.home)
        agent.receive(sample("c", []))
        XCTAssertFalse(agent.home)
    }

    /// Отказ сервера возвращает к списку, если открывали с него.
    @MainActor
    func testFailedOpenReturnsHome() async {
        let app = AppModel(preview: nil, store: PhoneStore(folder: nil))
        let server = StubServer { _, _, _ in throw APIError(status: 500, message: "Нет") }
        app.api = server.api
        await app.agent.open("D:\\a", session: "a")
        XCTAssertTrue(app.agent.home)
        XCTAssertEqual(app.agent.problem, "Нет")
    }

    /// Вопрос и часы хода над полем: в копии без связи и после конца хода их нет.
    @MainActor
    func testQuestionAndClockOfTheTurn() {
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        let asked: [[String: Any]] = [["id": "u1", "kind": "user", "text": "а"],
                                      ["id": "c2.0", "kind": "question", "state": "run", "questions": [["question": "Какой?"]]]]
        func update(_ busy: Bool, _ ms: Int) -> [String: Any] {
            ["type": "snapshot", "items": asked, "status": ["session": "s", "folder": "D:\\a", "busy": busy, "busyMs": ms] as [String: Any]]
        }
        agent.receive(update(true, 60_000))
        XCTAssertEqual(agent.asked?.id, "c2.0")
        XCTAssertEqual(agent.began.map { Date().timeIntervalSince($0) } ?? 0, 60, accuracy: 5)
        let first = agent.began
        agent.receive(update(true, 60_500))
        XCTAssertEqual(agent.began, first, "мелкая разница часы не дёргает")
        agent.receive(update(false, 0))
        XCTAssertNil(agent.asked)
        XCTAssertNil(agent.began)
    }

    @MainActor
    func testCompactionIsFollowed() {
        let agent = AppModel(preview: nil, store: PhoneStore(folder: nil)).agent
        let said: [[String: Any]] = [["id": "u1", "kind": "user", "text": "а"]]
        agent.receive(sample("a", said, compacting: true))
        XCTAssertNotNil(agent.squeezing)
        agent.receive(["type": "items", "items": [["id": "s1", "kind": "summary", "text": "итог"]]])
        XCTAssertNil(agent.squeezing, "пересказ пришёл раньше состояния")
        XCTAssertEqual(agent.squeezed?.item, "s1")
        agent.squeezeSeen("s1")
        XCTAssertNil(agent.squeezed)
        // Остановлено: пересказа нет, доигрывать нечего.
        agent.receive(sample("b", said, compacting: true))
        XCTAssertNotNil(agent.squeezing)
        agent.receive(sample("b", said))
        XCTAssertNil(agent.squeezing)
        XCTAssertNil(agent.squeezed)
    }
}
