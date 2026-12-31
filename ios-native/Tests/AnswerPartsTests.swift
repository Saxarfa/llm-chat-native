import XCTest
@testable import LLMChat

/// Статистика ответа, картинки из поиска, фрагменты базы знаний, выделенный текст и длинные вставки.
final class AnswerPartsTests: XCTestCase {
    private func value(_ rows: [AnswerStat], _ title: String) -> String? { rows.first { $0.title == title }?.value }

    func testStatsOfServerAnswer() {
        let metrics: [String: Any] = ["statsVersion": 2, "responseTokens": 1200, "reasoningTokens": 300, "reasoningEstimated": true,
                                      "tokens": 1500, "estimated": false, "speed": 41.23, "duration": 36.0, "ttft": 0.456,
                                      "promptTokens": 2100, "contextSize": 1_048_576, "finishReason": "length",
                                      "billing": ["input": 2100, "output": 1500, "cacheRead": 0] as [String: Any]]
        let rows = AnswerStats.rows(message: ["content": "x", "metrics": metrics])
        XCTAssertEqual(value(rows, "Токены ответа"), "1\u{00A0}200")
        XCTAssertEqual(value(rows, "Рассуждения"), "≈ 300")
        XCTAssertEqual(value(rows, "Скорость"), "41,2 ток/с")
        XCTAssertEqual(value(rows, "Время"), "36 с")
        XCTAssertEqual(value(rows, "Первый токен"), "0,46 с")
        XCTAssertEqual(value(rows, "Контекст запроса"), "2\u{00A0}100 / 1\u{00A0}048\u{00A0}576 ток.")
        XCTAssertEqual(value(rows, "Завершение"), "Лимит токенов")
        XCTAssertNil(value(rows, "Из кеша"))
        XCTAssertNil(value(rows, "Стоимость"))
        XCTAssertTrue(AnswerStats.rows(message: ["content": "x"]).isEmpty)
    }

    func testStatsOfOldAndPhoneAnswers() {
        let text = String(repeating: "слово ", count: 200)
        let old = AnswerStats.rows(message: ["content": text, "metrics": ["tokens": 3, "speed": 50.0] as [String: Any]])
        XCTAssertNil(value(old, "Скорость"), "явно неверное число токенов — скорости нет")
        XCTAssertEqual(value(old, "Всего сгенерировано"), "≈ " + AnswerStats.count(AnswerStats.estimate(text)))
        let phone = AnswerStats.rows(message: ["metrics": ["device": "iphone", "tokens": 90, "tokens_per_second": 12.7,
                                                           "stopped": true] as [String: Any]])
        XCTAssertEqual(value(phone, "Скорость"), "12,7 ток/с")
        XCTAssertEqual(value(phone, "Завершение"), "Остановлено")
    }

    func testWebPictureKeepsValidEntriesInDamagedHistory() {
        let raw: [String: Any] = ["id": "img", "chat_id": "chat_1", "image_url": "https://example.org/a.png"]
        let pictures = WebPicture.list([NSNull(), raw, "bad"] as [Any])
        XCTAssertEqual(pictures.count, 1)
        XCTAssertEqual(WebPicture.copyText("![x](/api/chats/chat_1/web-images/img)", pictures), "![x](<https://example.org/a.png>)")
        XCTAssertTrue(WebPicture.list(3).isEmpty)
    }

    func testWebPicture() {
        let raw: [String: Any] = ["id": "img", "chat_id": "chat_1", "width": 800, "height": 600,
                                  "source_url": "https://example.org/a", "image_url": "https://example.org/a.png"]
        let text = "До\n![Кот](/api/chats/chat_1/web-images/img)\nПосле"
        let blocks = MarkdownParser.parse(text)
        XCTAssertEqual(blocks.map(\.kind), [.paragraph("До"), .image(caption: "Кот", path: "/api/chats/chat_1/web-images/img"), .paragraph("После")])
        XCTAssertTrue(WebPicture.isStored("/api/chats/chat_1/web-images/img"))
        for path in ["https://evil.example/a.png", "/api/chats/a/web-images/../../x", "/api/images/a/image/0"] {
            XCTAssertFalse(WebPicture.isStored(path))
        }
        let message = FeedMessage.build(from: [ChatMessage(json: ["id": "a", "role": "assistant", "content": text, "web_images": [raw]])]).first
        XCTAssertTrue(message?.copyText.contains("![Кот](<https://example.org/a.png>)\n\n[Источник](<https://example.org/a>)") == true)
        XCTAssertEqual(MarkdownParser.parse("текст ![в строке](x) дальше").count, 1)
        XCTAssertEqual(MarkdownParser.parse("текст ![в строке](x) дальше").first?.kind, .paragraph("текст ![в строке](x) дальше"))
    }

    func testKnowledgeCitationOpensChunk() {
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e"
        let sources = FeedSource.list([["kind": "knowledge", "title": "Договор", "chunk_id": id], ["kind": "knowledge", "title": "Без фрагмента", "chunk_id": "../x"]])
        XCTAssertEqual(sources.first?.link?.scheme, FeedSource.chunkScheme)
        XCTAssertEqual(sources.first?.link?.host, id)
        XCTAssertNil(sources.last?.link)
        XCTAssertEqual(Citations.find(in: "Срок — год [1], штраф [2].", sources: sources).count, 1)
    }

    func testSelectedText() {
        XCTAssertEqual(SelectedText.prompt("раз\nдва", question: " Почему? "), "Фрагмент из ответа:\n\n> раз\n> два\n\nПочему?")
        XCTAssertTrue(SelectedText.prompt("раз").hasSuffix("Учитывай контекст нашего разговора."))
        XCTAssertTrue(SelectedText.isRussian("Привет, API"))
        XCTAssertFalse(SelectedText.isRussian("Hello, мир"))
    }

    func testLongTextFolds() {
        let code = (1...30).map(String.init).joined(separator: "\n")
        XCTAssertEqual(LongText.lines(code), 30)
        XCTAssertEqual(LongText.head(code).split(separator: "\n").count, 10)
        XCTAssertEqual([1, 3, 11, 21, 30].map(LongText.lineCount), ["1 строка", "3 строки", "11 строк", "21 строка", "30 строк"])
        XCTAssertTrue(LongText.isLongQuestion(String(repeating: "а", count: 701)))
        XCTAssertFalse(LongText.isLongQuestion("коротко"))
        XCTAssertTrue(LongText.isLargePaste(String(repeating: "строка подлиннее\n", count: 20)))
        XCTAssertFalse(LongText.isLargePaste("1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13"))
        XCTAssertEqual(LongText.compose("  вопрос \n", pastes: ["    код\n", "  "]), "вопрос\n\n    код\n")
    }

    /// Вопрос о фрагменте (`selectedText.test.ts`).
    func testFragmentQuestionIsReadBack() {
        let quote = "Первая строка\n\n> вторая", asked = "Почему?\n\nИ ещё"
        XCTAssertEqual(SelectedText.question(SelectedText.prompt(quote, question: asked)), .init(fragment: quote, question: asked, explains: false))
        XCTAssertEqual(SelectedText.question(SelectedText.prompt("гарду меча"))?.explains, true)
        for text in ["че это", "> цитата\n\nвопрос", "Фрагмент из ответа:\n\nбез цитаты", "Фрагмент из ответа:\n\n> цитата\n\n "] {
            XCTAssertNil(SelectedText.question(text), text)
            XCTAssertEqual(SelectedText.title(text), text)
        }
        XCTAssertEqual(SelectedText.title(SelectedText.prompt("гарду меча", question: "че это")), "че это")
        XCTAssertEqual(SelectedText.title(SelectedText.prompt("гарду меча")), "Объяснить: гарду меча")
        XCTAssertEqual(SelectedText.edited(SelectedText.prompt("а", question: "б"), "в"), SelectedText.prompt("а", question: "в"))
        XCTAssertEqual(SelectedText.edited("б", "в"), "в")
    }

    /// У каждой ветки своё поле; набранное до загрузки сессии достаётся ветке, которая открылась.
    @MainActor
    func testEveryBranchHasItsDraft() {
        let drafts = ComposerDrafts(), other = ComposerDrafts.key("a", branch: "b2")
        XCTAssertEqual(ComposerDrafts.key("a", branch: "main"), "a")
        drafts.setText("рано", for: "a")
        drafts.unsettle("a")
        drafts.settle(other)
        XCTAssertEqual(drafts.text(other), "рано")
        XCTAssertEqual(drafts.text("a"), "")
        drafts.setText("основная", for: "a")
        drafts.settle(other)
        XCTAssertEqual(drafts.text("a"), "основная")
        drafts.rename("a", to: "новая")
        XCTAssertEqual(drafts.text(ComposerDrafts.key("новая", branch: "b2")), "рано")
        XCTAssertEqual(drafts.text("новая"), "основная")
        drafts.remove("новая")
        XCTAssertTrue(drafts.items.isEmpty)
    }

    @MainActor
    func testPastesLiveInDraft() {
        let drafts = ComposerDrafts()
        drafts.setPastes(["большой текст"], for: "a")
        XCTAssertEqual(drafts.pastes("a"), ["большой текст"])
        XCTAssertTrue(drafts.pastes("b").isEmpty)
        drafts.setPastes([], for: "a")
        XCTAssertTrue(drafts.items.isEmpty)
    }
}
