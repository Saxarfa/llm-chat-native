import XCTest
@testable import LLMChat

/// Инструменты модели телефона: описание, вызов, ответ и калькулятор.
final class PhoneToolsTests: XCTestCase {
    private let fetch = PhoneTool(name: "fetch_url", about: "Прочитать страницу.",
                                  parameters: [.init(name: "focus", about: "Что искать", required: false), .init(name: "url", about: "Адрес")])
    private let time = PhoneTool(name: "current_time", about: "Время.", parameters: [])
    private let quote = "<|\"|>"

    func testFormatComesFromTheTemplate() {
        XCTAssertEqual(PhoneToolFormat.detect("… <|tool_call>call: … <|turn>"), .gemma)
        XCTAssertEqual(PhoneToolFormat.detect("<tool_call>\n{\"name\": …}"), .json)
        XCTAssertEqual(PhoneToolFormat.detect("<tool_call>\n<function=x>"), .xml)
        XCTAssertNil(PhoneToolFormat.detect("<|im_start|>"), "незнакомый вид — без инструментов")
        XCTAssertNil(PhoneToolFormat.detect(nil))
    }

    /// Сверено с шаблоном из файла Gemma 4: описание, вызов и ответ — в её виде.
    func testGemmaMatchesItsTemplate() {
        let expected = "Инструкция.<|tool>declaration:fetch_url{description:\(quote)Прочитать страницу.\(quote),parameters:{properties:{focus:{description:\(quote)Что искать\(quote),type:\(quote)STRING\(quote)},url:{description:\(quote)Адрес\(quote),type:\(quote)STRING\(quote)}},required:[\(quote)url\(quote)],type:\(quote)OBJECT\(quote)}}<tool|><|tool>declaration:current_time{description:\(quote)Время.\(quote),parameters:{type:\(quote)OBJECT\(quote)}}<tool|>"
        XCTAssertEqual(PhoneToolFormat.gemma.instruction(" Инструкция. ", tools: [fetch, time]), expected)
        XCTAssertEqual(PhoneToolFormat.gemma.instruction("Инструкция.", tools: []), "Инструкция.")

        let inner = "call:fetch_url{focus:\(quote)вес, кг\(quote),url:\(quote)https://a.ru\(quote)}"
        let call = PhoneToolFormat.parse(inner)
        XCTAssertEqual(call, PhoneToolCall(name: "fetch_url", arguments: ["focus": "вес, кг", "url": "https://a.ru"]))
        let follow = PhoneToolFormat.gemma.follow(output: "", inner: inner, call: call ?? PhoneToolCall(name: "", arguments: [:]),
                                                  result: "Текст страницы", direct: false)
        XCTAssertTrue(follow.messages.isEmpty)
        XCTAssertEqual(follow.prefix, "<|tool_call>\(inner)<tool_call|><|tool_response>response:fetch_url{value:\(quote)Текст страницы\(quote)}<tool_response|>")
        // Размышления до вызова возвращаются в служебные метки модели.
        let thought = PhoneToolFormat.gemma.follow(output: "<think>thought\nплан</think>", inner: inner, call: PhoneToolCall(name: "x", arguments: [:]), result: "", direct: false)
        XCTAssertTrue(thought.prefix.hasPrefix("<|channel>thought\nплан<channel|><|tool_call>"))
        // Служебная метка в тексте страницы не должна закрыть ответ инструмента.
        let hostile = PhoneToolFormat.gemma.follow(output: "", inner: inner, call: PhoneToolCall(name: "x", arguments: [:]), result: "a\(quote)b", direct: false)
        XCTAssertTrue(hostile.prefix.contains("value:\(quote)a\"b\(quote)}"))
    }

    func testChatMLInstructions() {
        let json = PhoneToolFormat.json.instruction("Система", tools: [fetch])
        XCTAssertTrue(json.hasPrefix("Система\n\n# Tools\n\nYou may call one or more functions"))
        XCTAssertTrue(json.contains("<tools>\n{\"type\": \"function\", \"function\": {\"name\": \"fetch_url\", \"description\": \"Прочитать страницу.\""))
        XCTAssertTrue(json.contains("\"required\": [\"url\"]"))
        let xml = PhoneToolFormat.xml.instruction("Система", tools: [fetch])
        XCTAssertTrue(xml.hasPrefix("# Tools\n\nYou have access to the following functions:"))
        XCTAssertTrue(xml.hasSuffix("</IMPORTANT>\n\nСистема"), "у Qwen 3.5 инструкция — после инструментов")
        // Описание — настоящий JSON.
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(fetch.json.utf8)))
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(PhoneTool(name: "a", about: "кавычка \" и \\", parameters: []).json.utf8)))
    }

    func testCallsAreParsed() {
        XCTAssertEqual(PhoneToolFormat.parse("\n{\"name\": \"web_search\", \"arguments\": {\"query\": \"курс\", \"n\": 3}}\n"),
                       PhoneToolCall(name: "web_search", arguments: ["query": "курс", "n": "3"]))
        XCTAssertEqual(PhoneToolFormat.parse("{\"name\": \"a\", \"arguments\": \"{\\\"x\\\": \\\"1\\\"}\"}"), PhoneToolCall(name: "a", arguments: ["x": "1"]))
        XCTAssertEqual(PhoneToolFormat.parse("\n<function=web_search>\n<parameter=query>\nкурс рубля\nсегодня\n</parameter>\n</function>\n"),
                       PhoneToolCall(name: "web_search", arguments: ["query": "курс рубля\nсегодня"]))
        XCTAssertEqual(PhoneToolFormat.parse("call:calculate{expression:2+2}"), PhoneToolCall(name: "calculate", arguments: ["expression": "2+2"]))
        XCTAssertEqual(PhoneToolFormat.parse("call:current_time{}"), PhoneToolCall(name: "current_time", arguments: [:]))
        XCTAssertNil(PhoneToolFormat.parse("просто текст"))
        XCTAssertNil(PhoneToolFormat.parse(""))
    }

    func testCallIsHiddenWhileItIsWritten() {
        XCTAssertEqual(PhoneToolFormat.visible("Сейчас поищу.<tool_call>{\"na"), "Сейчас поищу.")
        XCTAssertEqual(PhoneToolFormat.visible("Сейчас поищу.<tool_c"), "Сейчас поищу.")
        XCTAssertEqual(PhoneToolFormat.visible("a < b"), "a < b")
        XCTAssertEqual(PhoneToolFormat.visible("обычный ответ"), "обычный ответ")
        let split = PhoneToolFormat.split("до<tool_call>внутри</tool_call>после")
        XCTAssertEqual(split?.before, "до")
        XCTAssertEqual(split?.inner, "внутри")
        XCTAssertEqual(PhoneToolFormat.split("до<tool_call>без конца")?.inner, "без конца")
        XCTAssertNil(PhoneToolFormat.split("нет вызова"))
    }

    func testChatMLFollow() {
        let call = PhoneToolCall(name: "calculate", arguments: [:])
        let follow = PhoneToolFormat.json.follow(output: "", inner: "{}", call: call, result: "4", direct: true)
        XCTAssertEqual(follow.messages.map { $0.role }, ["assistant", "user"])
        XCTAssertEqual(follow.messages.first?.content, PhoneChatFormat.thinkingOff + "<tool_call>{}</tool_call>")
        XCTAssertEqual(follow.messages.last?.content, "<tool_response>\n4\n</tool_response>")
        XCTAssertEqual(follow.prefix, "")
        XCTAssertEqual(PhoneToolFormat.xml.follow(output: "<think>а</think>", inner: "x", call: call, result: "", direct: false).messages.first?.content,
                       "<think>а</think><tool_call>x</tool_call>")
    }

    func testStatsOfSeveralSteps() {
        var first = PhoneRunStats()
        first.promptTokens = 500
        first.tokens = 20
        first.seconds = 1
        var second = PhoneRunStats()
        second.promptTokens = 900
        second.tokens = 80
        second.seconds = 4
        second.used = 980
        second.stoppedByLimit = true
        let sum = first.adding(second)
        XCTAssertEqual(sum.tokens, 100)
        XCTAssertEqual(sum.seconds, 5)
        XCTAssertEqual(sum.promptTokens, 500)
        XCTAssertEqual(sum.used, 980)
        XCTAssertTrue(sum.stoppedByLimit)
    }

    // MARK: - Калькулятор

    func testCalculator() {
        let cases: [(String, Double)] = [("2+2*2", 6), ("(2+2)*2", 8), ("-3^2", -9), ("2^3^2", 512), ("10/4", 2.5), ("200*15%", 30), ("5!", 120),
                                         ("sqrt(16)+abs(-2)", 6), ("2(3+1)", 8), ("1,5*2", 3), ("1e3+1", 1001), ("2.5e-1", 0.25),
                                         ("max(1;5;3)", 5), ("log10(1000)", 3), ("12 000 * 3", 36_000), ("2 ** 10", 1024), ("7×8−6÷2", 53)]
        for (text, value) in cases {
            XCTAssertEqual(PhoneCalculator.evaluate(text) ?? .nan, value, accuracy: 1e-9, text)
        }
        // Запятая: дробь, разделитель тысяч или граница между числами функции.
        let commas: [(String, Double)] = [("round(1000*1.05^3, 2)", 1157.63), ("round(10/3, 2)", 3.33), ("max(3, 5)", 5),
                                          ("max(3,5)", 5), ("min(10, 20)", 10), ("log(8, 2)", 3), ("max(1,5; 2)", 2), ("max(1,5, 2,5)", 2.5), ("sqrt(2,25)", 1.5),
                                          ("1,234,567*2", 2_469_134), ("1,234.5*2", 2469), ("1.234,5*2", 2469), ("max(2, sqrt(16), 3)", 4)]
        for (text, value) in commas {
            XCTAssertEqual(PhoneCalculator.evaluate(text) ?? .nan, value, accuracy: 1e-9, text)
        }
        // «12,500» — и двенадцать с половиной, и двенадцать с половиной тысяч: лучше не ответить, чем ошибиться в тысячу раз.
        for bad in ["12,500*4", "sqrt(4, 9)", "12, 5*2", String(repeating: "-", count: 5000) + "5", String(repeating: "2^", count: 5000) + "2"] {
            XCTAssertNil(PhoneCalculator.evaluate(bad), String(bad.prefix(20)))
        }
        XCTAssertEqual(PhoneCalculator.evaluate("2pi") ?? 0, 2 * Double.pi, accuracy: 1e-12)
        for bad in ["", "2+", "1/0", "два плюс два", "2+2)", "(1", "sqrt(-1)", "system(1)", String(repeating: "(", count: 500), "1..2"] {
            XCTAssertNil(PhoneCalculator.evaluate(bad), bad)
        }
        XCTAssertEqual(PhoneCalculator.text(36_000), "36000")
        XCTAssertEqual(PhoneCalculator.text(0.5), "0.5")
        XCTAssertEqual(PhoneCalculator.text(1.0 / 3), "0.3333333333")
    }
}
