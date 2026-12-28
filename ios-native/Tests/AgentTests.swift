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
