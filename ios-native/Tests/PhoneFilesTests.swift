import Compression
import UIKit
import XCTest
@testable import LLMChat

/// Файлы для модели телефона: архивы, Word, Excel, обычный текст и место в запросе.
final class PhoneFilesTests: XCTestCase {
    /// ZIP из этих файлов: `packed` — сжатые Deflate, остальные как есть.
    private func zip(_ files: [(name: String, text: String)], packed: Bool = false) -> Data {
        func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
        func u32(_ value: Int) -> [UInt8] { u16(value & 0xFFFF) + u16(value >> 16) }
        func add(_ target: inout [UInt8], _ parts: [[UInt8]]) {
            for part in parts { target += part }
        }
        var body: [UInt8] = [], list: [UInt8] = [], end: [UInt8] = []
        for file in files {
            let raw = Array(file.text.utf8)
            var data = raw
            if packed {
                var buffer = [UInt8](repeating: 0, count: raw.count + 1024)
                let size = compression_encode_buffer(&buffer, buffer.count, raw, raw.count, nil, COMPRESSION_ZLIB)
                data = Array(buffer.prefix(size))
            }
            let method = packed ? 8 : 0
            let name = Array(file.name.utf8)
            let place = body.count
            add(&body, [u32(0x0403_4B50), u16(20), u16(0), u16(method), u32(0), u32(0), u32(data.count), u32(raw.count),
                        u16(name.count), u16(0), name, data])
            add(&list, [u32(0x0201_4B50), u16(20), u16(20), u16(0), u16(method), u32(0), u32(0), u32(data.count), u32(raw.count),
                        u16(name.count), u16(0), u16(0), u16(0), u16(0), u32(0), u32(place), name])
        }
        add(&end, [u32(0x0605_4B50), u16(0), u16(0), u16(files.count), u16(files.count), u32(list.count), u32(body.count), u16(0)])
        return Data(body + list + end)
    }

    func testZip() {
        for packed in [false, true] {
            let archive = ZipArchive(zip([("a.txt", "Привет"), ("b/c.txt", String(repeating: "слово ", count: 500))], packed: packed))
            XCTAssertEqual(archive?.names, ["a.txt", "b/c.txt"])
            XCTAssertEqual(archive?.read("a.txt").map { String(decoding: $0, as: UTF8.self) }, "Привет")
            XCTAssertEqual(archive?.read("b/c.txt").map { String(decoding: $0, as: UTF8.self).count }, 3000)
            XCTAssertNil(archive?.read("нет"))
        }
        XCTAssertNil(ZipArchive(Data("не архив".utf8)))
        XCTAssertNil(ZipArchive(Data()))
        XCTAssertNil(ZipArchive(Data(repeating: 0x50, count: 100)))
    }

    /// Обрезанный или испорченный архив — отказ, но не падение.
    func testBrokenArchives() {
        let xml = "<w:document xmlns:w=\"w\"><w:body><w:p><w:r><w:t>Текст</w:t></w:r></w:p></w:body></w:document>"
        for packed in [false, true] {
            let whole = zip([("word/document.xml", xml), ("xl/workbook.xml", "<workbook/>")], packed: packed)
            for length in stride(from: 0, to: whole.count, by: 3) {
                XCTAssertNil(ZipArchive(whole.prefix(length)), "обрезан до \(length)")
                XCTAssertNil(OfficeText.docx(whole.prefix(length)))
            }
            for place in whole.indices {
                var broken = whole
                broken[place] = 0xFF
                guard let archive = ZipArchive(broken) else { continue }
                for name in archive.names { _ = archive.read(name) }
                _ = OfficeText.docx(broken)
                _ = OfficeText.xlsx(broken)
            }
        }
    }

    func testWord() {
        let xml = """
        <?xml version="1.0"?><w:document xmlns:w="w"><w:body>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Отчёт</w:t></w:r></w:p>
        <w:p><w:r><w:t xml:space="preserve">Первый </w:t></w:r><w:r><w:t>абзац &amp; конец</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr/></w:pPr><w:r><w:t>пункт</w:t></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Вес</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2 кг</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        </w:body></w:document>
        """
        let text = OfficeText.docx(zip([("word/document.xml", xml)], packed: true))
        XCTAssertEqual(text?.hasPrefix("# Отчёт"), true)
        XCTAssertEqual(text?.contains("Первый абзац & конец"), true)
        XCTAssertEqual(text?.contains("- пункт"), true)
        XCTAssertEqual(text?.contains("Вес | 2 кг"), true)
        XCTAssertNil(OfficeText.docx(zip([("other.xml", xml)])))
        XCTAssertNil(OfficeText.docx(Data("текст".utf8)))
    }

    func testExcel() {
        let book = #"<workbook xmlns:r="r"><sheets><sheet name="Расходы" sheetId="1" r:id="rId1"/></sheets></workbook>"#
        let rels = #"<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>"#
        let shared = "<sst><si><t>Товар</t></si><si><r><t>Рюк</t></r><r><t>зак</t></r></si></sst>"
        let sheet = """
        <worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><t>Цена</t></is></c></row>
        <row r="2"><c r="A2" t="s"><v>1</v></c><c r="C2"><v>12000.5</v></c></row><row r="3"/></sheetData></worksheet>
        """
        let data = zip([("xl/workbook.xml", book), ("xl/_rels/workbook.xml.rels", rels), ("xl/sharedStrings.xml", shared),
                        ("xl/worksheets/sheet1.xml", sheet)], packed: true)
        XCTAssertEqual(OfficeText.xlsx(data), "## Расходы\nТовар |  | Цена\nРюкзак |  | 12000.5")
        XCTAssertNil(OfficeText.xlsx(Data("a,b".utf8)))
        XCTAssertEqual(OfficeText.column("A1"), 0)
        XCTAssertEqual(OfficeText.column("AB12"), 27)
        XCTAssertNil(OfficeText.column("12"))
        XCTAssertNil(OfficeText.column(String(repeating: "Z", count: 40)), "испорченный файл не роняет приложение")
    }

    func testPlainText() throws {
        XCTAssertEqual(PhoneFiles.plain(Data("Привет".utf8)), "Привет")
        XCTAssertEqual(PhoneFiles.plain(Data([0xEF, 0xBB, 0xBF]) + Data("BOM".utf8)), "BOM")
        XCTAssertEqual("Привет".data(using: .windowsCP1251).flatMap(PhoneFiles.plain), "Привет")
        XCTAssertEqual("Привет".data(using: .utf16).flatMap(PhoneFiles.plain), "Привет")
        XCTAssertNil(PhoneFiles.plain(Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3])), "двоичный файл")
        XCTAssertEqual(try PhoneFiles.text(Data("let a = 1".utf8), name: "main.swift"), "let a = 1")
        XCTAssertTrue(try PhoneFiles.text(Data("<p>Привет</p>".utf8), name: "a.html").contains("Привет"))
        XCTAssertThrowsError(try PhoneFiles.text(Data("x".utf8), name: "song.mp3"))
        XCTAssertThrowsError(try PhoneFiles.text(Data("  ".utf8), name: "a.txt"), "пустой файл")
        XCTAssertThrowsError(try PhoneFiles.text(Data("не pdf".utf8), name: "a.pdf"))
        XCTAssertThrowsError(try PhoneFiles.text(Data(count: PhoneFiles.maxBytes + 1), name: "a.txt"), "больше 20 МБ")
    }

    func testPDF() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for number in 1...2 {
                context.beginPage()
                ("Page number \(number) with enough text to be read without recognition at all" as NSString)
                    .draw(in: bounds.insetBy(dx: 20, dy: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        let text = try PhoneFiles.text(data, name: "a.pdf")
        XCTAssertTrue(text.contains("[Страница 1]"))
        XCTAssertTrue(text.contains("Page number 2"))
    }

    /// Слова с фото — строками сверху вниз и слева направо.
    func testRecognizedLines() {
        let found: [(box: CGRect, text: String)] = [
            (CGRect(x: 0.5, y: 0.8, width: 0.2, height: 0.05), "мир"), (CGRect(x: 0.1, y: 0.81, width: 0.3, height: 0.05), "Привет"),
            (CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05), "Вторая строка"),
        ]
        XCTAssertEqual(PhoneFiles.lines(found), "Привет мир\nВторая строка")
        XCTAssertEqual(PhoneFiles.lines([]), "")
    }

    // MARK: - В запросе

    private func attachment(_ name: String, _ text: String) -> [String: Any] {
        ["name": name, "dataUrl": "data:text/markdown;base64," + Data(text.utf8).base64EncodedString()]
    }

    func testFilesGoBeforeTheQuestion() {
        let message: [String: Any] = ["id": "files1", "role": "user", "content": "о чём?", "attachments": [
            attachment("a.txt", "короткий текст"), ["name": "Фото.jpg", "dataUrl": "data:image/jpeg;base64,AA", "text": "вывеска"] as [String: Any],
            ["name": "b.jpg", "dataUrl": "data:image/jpeg;base64,AA"] as [String: Any],
        ]]
        XCTAssertEqual(PhoneFiles.contents(message).map { $0.name }, ["a.txt", "Фото.jpg (текст с фото)"])
        let block = PhoneFiles.block(message, capacity: 8192)
        XCTAssertTrue(block.contains("[Файл: a.txt]\nкороткий текст\n[Конец файла]"))
        XCTAssertTrue(block.contains("вывеска"))
        XCTAssertEqual(block, PhoneFiles.block(message, capacity: 8192), "текст один и тот же")
        XCTAssertEqual(PhoneFiles.block(["id": "x", "content": "без файлов"], capacity: 8192), "")
    }

    /// Файлы вопросов моделям ПК: код и текст лежат как `text/plain`, Word — целиком, текст из него достаёт телефон.
    func testFilesOfComputerQuestionsAreRead() async {
        func file(_ name: String, _ type: String, _ data: Data) -> [String: Any] {
            ["name": name, "dataUrl": "data:\(type);base64," + data.base64EncodedString()]
        }
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        let good = zip([("word/document.xml", "<w:document><w:body><w:p><w:r><w:t>Смета на ремонт</w:t></w:r></w:p></w:body></w:document>")])
        let id = "pc-" + UUID().uuidString
        let message: [String: Any] = ["id": id, "role": "user", "content": "что тут?", "attachments": [
            file("main.py", "text/plain", Data("print(42)".utf8)), file("data.json", "application/json", Data("{\"a\": 1}".utf8)),
            file("Смета", word, good), file("битый.docx", word, Data("не архив".utf8)),
            file("звук.mp3", "audio/mpeg", Data([1, 2])),
        ]]
        XCTAssertEqual(PhoneFiles.contents(message).map { $0.name }, ["main.py", "data.json"])
        let early = PhoneFiles.block(message, capacity: 8192)
        XCTAssertTrue(early.contains("print(42)"))
        XCTAssertEqual(PhoneFiles.unread([message]).map { $0.name }, ["Смета", "битый.docx"])
        await PhoneFiles.read(PhoneFiles.unread([message]))
        XCTAssertTrue(PhoneFiles.unread([message]).isEmpty, "второй раз не читаются")
        let block = PhoneFiles.block(message, capacity: 8192)
        XCTAssertTrue(block.contains("[Файл: Смета]\nСмета на ремонт\n[Конец файла]"), "тип главнее имени")
        XCTAssertTrue(block.contains("[Файл: битый.docx]\nПрочитать этот файл не удалось."))
        XCTAssertEqual(block, PhoneFiles.block(message, capacity: 8192))
    }

    /// Большой файл — только подходящие места, маленький — целиком.
    func testLongFileIsCutByTheQuestion() {
        var lines = (0..<600).map { "Строка номер \($0) про погоду и природу без нужных слов." }
        lines.insert("Рюкзак Deuter весит 2100 граммов.", at: 400)
        let files = [(name: "big.txt", text: lines.joined(separator: "\n\n")), (name: "small.txt", text: "коротко")]
        let block = PhoneFiles.block(files, question: "сколько весит рюкзак Deuter?", budget: 1500)
        XCTAssertTrue(block.contains("2100 граммов"))
        XCTAssertTrue(block.contains("файл длинный"))
        XCTAssertTrue(block.contains("[Файл: small.txt]\nкоротко"))
        XCTAssertLessThan(PhoneContext.tokens(block), 1700)
        XCTAssertEqual(PhoneFiles.block([], question: "", budget: 100), "")
    }

    func testFileBecomesMarkdownAttachment() throws {
        let item = try AttachmentPrep.phoneFile(Data("привет мир".utf8), name: "Отчёт.txt")
        XCTAssertEqual(item.kind, .markdown)
        XCTAssertEqual(item.name, "Отчёт.txt")
        XCTAssertTrue(item.dataURL.hasPrefix("data:text/markdown;base64,"))
        XCTAssertEqual(item.tokens, PhoneContext.tokens("привет мир"))
    }
}
