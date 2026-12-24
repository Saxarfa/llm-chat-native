import XCTest
@testable import LLMChat

/// «Агент» ПК: сборка сессии из потока, блоки ленты и подписи.
final class AgentTests: XCTestCase {
    private func item(_ json: [String: Any]) -> AgentItem { AgentItem(json)! }

    private func command(_ id: String, state: String = "ok", output: String = "Код выхода: 0 · 2,1 с\nготово") -> [String: Any] {
        ["id": id, "kind": "call", "name": "run_command", "command": "npm test", "target": "npm test", "state": state, "output": output]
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
        XCTAssertEqual(status.groups().map(\.title), ["Локальные", "Claude API"])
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
}
