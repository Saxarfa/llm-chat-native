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
        "- Сравнение:\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n  | 3 | $x|y$ |\n- дальше\n\n|a|b|\n|-|-|\n|1|\nабзац\n|a|b|\n|-|-|\n| \\| |2|\n```\nкод\n```\nхвост",
        "```\n\n\nкод\n``\n`````\n```py\n  a\n\n~~~\n```\n| a |\n|---|\n- пункт\n~~~\nещё\n~~~\nконец",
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

    /// Текст приходит кусками разной длины (иногда крупными).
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

    /// Таблица с отступом под пунктом списка — таблица, а не продолжение пункта.
    func testTableInsideList() {
        XCTAssertEqual(kinds("- Раз:\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n- Два"),
                       [.list([.init(id: 0, indent: 0, marker: "•", text: "Раз:")]), .table(header: ["a", "b"], rows: [["1", "2"]]),
                        .list([.init(id: 0, indent: 0, marker: "•", text: "Два")])])
    }

    /// Конец растущего ответа без недописанной разметки — случаи `tidyTail` сайта (`agentPace.test.ts`) и свои.
    func testTailHidesUnfinishedMarkup() {
        let cases: [(String, String)] = [
            ("жирный **на", "жирный **на**"), ("жирный **на ", "жирный **на** "), ("жирный **", "жирный "), ("жирный **на*", "жирный **на**"),
            ("жирный **на** и", "жирный **на** и"), ("курсив *на", "курсив *на*"), ("***оба", "***оба***"), ("~~нет", "~~нет~~"), ("**а *б", "**а *б***"),
            ("2 * 2", "2 * 2"), ("5*", "5*"), ("snake_case", "snake_case"), ("\\*не курсив", "\\*не курсив"), ("цена $a*b$ и", "цена $a*b$ и"),
            ("код `a.b", "код `a.b`"), ("код `", "код "), ("код `a*b` и", "код `a*b` и"),
            ("см. [журнал](https:", "см. журнал"), ("см. [жур", "см. жур"), ("см. [журнал](https://a.b) и", "см. [журнал](https://a.b) и"),
            ("list[1]", "list[1]"), ("факт [1", "факт "), ("факт [1]", "факт [1]"), ("вот ![схема](a.p", "вот "),
        ]
        for (raw, shown) in cases { XCTAssertEqual(MarkdownTail.inline(raw), shown, raw) }

        func tidy(_ text: String) -> [MarkdownBlock.Kind] { MarkdownTail.tidy(MarkdownParser.parse(text)).map(\.kind) }
        XCTAssertEqual(tidy("- раз\n-"), kinds("- раз"))
        XCTAssertEqual(tidy("- раз\n- "), kinds("- раз"))
        XCTAssertEqual(tidy("- раз\n- [ ]"), kinds("- раз"))
        XCTAssertEqual(tidy("текст\n\n##"), kinds("текст"))
        XCTAssertEqual(tidy("текст\n\n2."), kinds("текст"))
        XCTAssertEqual(tidy("| a | b |"), [])
        XCTAssertEqual(tidy("текст\n| a | b |\n|"), kinds("текст"))
        XCTAssertEqual(tidy("текст\n| a | b |\n| -"), [.paragraph("текст"), .table(header: ["a", "b"], rows: [])])
        XCTAssertEqual(tidy("| a | b |\n| - | - |\n| **x"), [.table(header: ["a", "b"], rows: [["**x**", ""]])])
        XCTAssertEqual(tidy("```ts\nconst a=`x"), kinds("```ts\nconst a=`x"))
        XCTAssertEqual(tidy("```ts\nconst a\n\n``"), [.code(language: "ts", text: "const a\n")])
        XCTAssertEqual(tidy("```ts\nconst a\n"), [.code(language: "ts", text: "const a")])
        XCTAssertEqual(tidy("**раз\n\nдва"), kinds("**раз\n\nдва"))
        // Дописанный ответ не меняется.
        for sample in samples where !sample.hasSuffix("|") { XCTAssertEqual(tidy(sample + "\n\nКонец."), kinds(sample + "\n\nКонец."), sample) }
    }

    /// Куски длинного текста не меняются, когда он растёт, и складываются обратно.
    func testTextPieces() {
        let text = (0..<80).map { $0 % 7 == 0 ? "" : "строка \($0) 🙂" }.joined(separator: "\n")
        var last: [String] = []
        var shown = ""
        for character in text {
            shown.append(character)
            let pieces = TextPieces.split(shown, size: 100)
            XCTAssertEqual(pieces.joined(separator: "\n"), shown)
            XCTAssertEqual(Array(pieces.prefix(max(0, last.count - 1))), Array(last.dropLast()))
            last = pieces
        }
        XCTAssertGreaterThan(last.count, 5)
    }

    /// Сервер переписал ответ заново (вызов инструмента, проверка языка) — разбор с нуля.
    func testRewrittenTextIsParsedFromScratch() {
        var stream = MarkdownStream()
        _ = stream.update("# Один\n\nдва\n\nтри\n\nчетыре")
        let rewritten = "Совсем другой\n\n- текст\n- ответа"
        XCTAssertEqual(stream.update(rewritten), MarkdownParser.parse(rewritten))
        XCTAssertEqual(stream.update(""), [])
    }

    /// Переводы строк Windows — как обычные, в том числе посреди растущего кода и таблицы.
    func testCarriageReturns() {
        var stream = MarkdownStream()
        let text = "Абзац\r\n\r\n- пункт\r\n- ещё"
        XCTAssertEqual(stream.update(text), MarkdownParser.parse(text))
        XCTAssertEqual(stream.update(text + "\r\n\r\nКонец"), MarkdownParser.parse(text + "\r\n\r\nКонец"))
        for sample in samples {
            var shown = ""
            stream.reset()
            for scalar in sample.replacingOccurrences(of: "\n", with: "\r\n").unicodeScalars {
                shown.unicodeScalars.append(scalar)
                XCTAssertEqual(stream.update(shown), MarkdownParser.parse(shown), shown.debugDescription)
            }
        }
    }
}
