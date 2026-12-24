import XCTest
@testable import LLMChat

/// Разбор живого ответа по хвосту (`MarkdownStream`, аудит 20.11.2026) даёт то же, что полный разбор,
/// на каждом шаге дописывания — иначе после конца ответа сохранённое сообщение отличалось бы от живого.
final class MarkdownStreamTests: XCTestCase {
    private let samples = [
        "## Журнал\n\nВ режиме **WAL** изменения идут в `app.db-wal`.\n\n- читатели не ждут\n- запись быстрее\n\n- пункт после пустой строки\n\nКонец.",
        "Включается одной командой:\n\n```python\nimport sqlite3\n\nconn = sqlite3.connect(\"app.db\")\n```\n\nПосле этого рядом с базой появятся файлы.",
        "| Свойство | DELETE (обычный) | WAL |\n|---|---|---|\n| Чтение | нет | да |\n| Скорость | ниже | выше |\n\nДля одного писателя WAL — верный выбор.",
        "> цитата\n> вторая строка\n\n1. первый\n2. второй\n   продолжение пункта\n\n---\n\n* звёздочка\n* ещё одна",
        "Абзац\nв две строки\n| не таблица\n\n- [ ] задача\n- [x] сделано\n\n~~~\nкод тильдами\n~~~\n\n### Итог ###",
        "Текст | с чертой\n|--\nи дальше\n\n-\n- пункт\n\n```\nнезакрытый код",
        "Ставим:\n\n```npm install```\n\nи дальше\n```x``` в абзаце\n\n````markdown\n# Файл\n\n```bash\nnpm ci\n```\n\nКонец\n````\n\nГотово.",
        "1. раз\n2. ```bash\n   npm i\n   ```\n3. ```три``` кавычки\n- а\n  - ```js\n    x()\n    ```\n- б\n\n## Введение в C#\n\nхвост",
        "- один\n- ```js\n  a\n\nабзац\n```\n\n- два\n- ```код```\n- три",
    ]

    /// Каждый символ — новый шаг вывода.
    func testStreamMatchesFullParseOnEveryPrefix() {
        for sample in samples {
            var stream = MarkdownStream()
            var shown = ""
            for character in sample {
                shown.append(character)
                XCTAssertEqual(stream.update(shown), MarkdownParser.parse(shown), "префикс: \(shown.debugDescription)")
            }
        }
    }

    private func kinds(_ text: String) -> [MarkdownBlock.Kind] { MarkdownParser.parse(text).map(\.kind) }

    /// Ограждение закрывает строка из тех же знаков, не короче и без подписи — как у разбора на сайте.
    func testCodeFences() {
        XCTAssertEqual(kinds("Ставим:\n\n```npm install```\n\nДальше."),
                       [.paragraph("Ставим:"), .paragraph("```npm install```"), .paragraph("Дальше.")])
        XCTAssertEqual(kinds("Ставим\n```npm install```\nи ждём"), [.paragraph("Ставим\n```npm install```\nи ждём")])
        XCTAssertEqual(kinds("````markdown\n# P\n\n```bash\nnpm i\n```\n\nКонец\n````\n\nДальше."),
                       [.code(language: "markdown", text: "# P\n\n```bash\nnpm i\n```\n\nКонец"), .paragraph("Дальше.")])
        XCTAssertEqual(kinds("```markdown\n# P\n```bash\nnpm i\n```\nДальше."),
                       [.code(language: "markdown", text: "# P\n```bash\nnpm i"), .paragraph("Дальше.")])
        XCTAssertEqual(kinds("```js\na\n`````  \nДальше."), [.code(language: "js", text: "a"), .paragraph("Дальше.")])
        XCTAssertEqual(kinds("~~~ aa ``` ~~~\na\n```\n~~~\nДальше."),
                       [.code(language: "aa ``` ~~~", text: "a\n```"), .paragraph("Дальше.")])
        // Глубже на четыре пробела — уже не закрывающая строка, а код с отступом.
        XCTAssertEqual(kinds("```markdown\n1. Ставим:\n\n    ```bash\n    npm i\n    ```\n```\nДальше."),
                       [.code(language: "markdown", text: "1. Ставим:\n\n    ```bash\n    npm i\n    ```"), .paragraph("Дальше.")])
    }

    /// Отступ пункта списка — не часть кода: скопированный Python иначе не запускается.
    func testCodeInsideList() {
        func row(_ marker: String, _ text: String, _ id: Int = 0) -> MarkdownBlock.ListItem {
            MarkdownBlock.ListItem(id: id, indent: 0, marker: marker, text: text)
        }
        XCTAssertEqual(kinds("1. Пишем:\n   ```python\n   import os\n   if x:\n       y()\n\n   ```\n2. Запускаем"),
                       [.list([row("1.", "Пишем:")]), .code(language: "python", text: "import os\nif x:\n    y()\n"),
                        .list([row("2.", "Запускаем")])])
        XCTAssertEqual(kinds("1. Пишем:\n   ```python\nimport os\n  x\n   ```\nДальше."),
                       [.list([row("1.", "Пишем:")]), .code(language: "python", text: "import os\nx"), .paragraph("Дальше.")])
        XCTAssertEqual(kinds("1. Раз\n2. ```bash\n   npm i\n   ```\n3. Три"),
                       [.list([row("1.", "Раз")]), .list([row("2.", "")]), .code(language: "bash", text: "npm i"), .list([row("3.", "Три")])])
        XCTAssertEqual(kinds("-\tРаз\n\t```js\n\tx()\n\t\ty()\n\t```"), [.paragraph("-\tРаз"), .code(language: "js", text: "x()\n\ty()")])
    }

    func testHeadingKeepsHashInWord() {
        XCTAssertEqual(kinds("## Введение в C#"), [.heading(level: 2, text: "Введение в C#")])
        XCTAssertEqual(kinds("### F# и C# #"), [.heading(level: 3, text: "F# и C#")])
        XCTAssertEqual(kinds("# Итог ###"), [.heading(level: 1, text: "Итог")])
        XCTAssertEqual(kinds("## ##"), [.heading(level: 2, text: "")])
    }

    /// Текст приходит кусками разной длины (AI Studio — крупными).
    func testStreamMatchesFullParseOnChunks() {
        for sample in samples {
            let characters = Array(sample)
            for step in [3, 7, 19] {
                var stream = MarkdownStream()
                var end = 0
                while end < characters.count {
                    end = min(characters.count, end + step)
                    let shown = String(characters[..<end])
                    XCTAssertEqual(stream.update(shown), MarkdownParser.parse(shown), "шаг \(step): \(shown.debugDescription)")
                }
            }
        }
    }

    /// Сервер переписал ответ заново (вызов инструмента, проверка языка) — разбор с нуля.
    func testRewrittenTextIsParsedFromScratch() {
        var stream = MarkdownStream()
        _ = stream.update("# Один\n\nдва\n\nтри\n\nчетыре")
        let rewritten = "Совсем другой\n\n- текст\n- ответа"
        XCTAssertEqual(stream.update(rewritten), MarkdownParser.parse(rewritten))
        XCTAssertEqual(stream.update(""), [])
    }

    /// Переводы строк Windows разбираются целиком, как и раньше.
    func testCarriageReturnsFallBackToFullParse() {
        var stream = MarkdownStream()
        let text = "Абзац\r\n\r\n- пункт\r\n- ещё"
        XCTAssertEqual(stream.update(text), MarkdownParser.parse(text))
        XCTAssertEqual(stream.update(text + "\r\n\r\nКонец"), MarkdownParser.parse(text + "\r\n\r\nКонец"))
    }
}
