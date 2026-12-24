import XCTest
@testable import LLMChat

/// Формулы в ответах: где они в тексте и как показываются строкой.
final class MathTextTests: XCTestCase {
    func testPlain() {
        let cases: [(String, String)] = [
            (#"\Lambda"#, "Λ"),
            ("E = mc^2", "E = mc²"),
            (#"\frac{a}{b}"#, "a/b"),
            (#"\frac{a+b}{2c}"#, "(a + b)/(2c)"),
            (#"\frac{1}{2}mv^2"#, "1/2\u{2009}mv²"),
            (#"x_{1,2} \in \mathbb{R}"#, "x_(1,2) ∈ ℝ"),
            (#"\sqrt{x}"#, "√x"),
            (#"\sqrt{x+1}"#, "√(x + 1)"),
            ("-x", "−x"),
            ("a - b", "a − b"),
            (#"20^\circ"#, "20°"),
            (#"2\sin x"#, "2\u{2009}sin\u{2009}x"),
            (#"a \not= b"#, "a ≠ b"),
            (#"\text{масса}"#, "масса"),
            (#"\unknown"#, #"\unknown"#),
            (#"50\%"#, "50%"),
            ("2{,}7", "2,7"),
            (#"\left( \frac{a}{b} \right)"#, "(a/b)"),
        ]
        for (tex, expected) in cases { XCTAssertEqual(MathText.plain(tex), expected, tex) }
    }

    func testSpans() {
        XCTAssertEqual(MathText.spans(in: #"модель ($\Lambda$CDM) и ($\Lambda$)"#).map(\.tex), [#"\Lambda"#, #"\Lambda"#])
        XCTAssertEqual(MathText.spans(in: #"\(x\) и \[y=1\] и $$z$$"#).map(\.tex), ["x", "y=1", "z"])
        XCTAssertEqual(MathText.spans(in: "$2x$ и $2 + 2$").map(\.tex), ["2x", "2 + 2"])
        XCTAssertEqual(MathText.spans(in: #"где$x$ и $ x^2 $ и $\$5 + y$"#).map(\.tex), ["x", "x^2", #"\$5 + y"#])
        XCTAssertEqual(MathText.spans(in: "$HOME, $PATH, $5 и $x^2$").map(\.tex), ["x^2"])
    }

    /// Деньги, код и ссылки — не формулы.
    func testNotMath() {
        for text in ["стоит $5 или $10", "100$ и 200$", "от $10–20 до $30", "`$x$`", #"\$x\$"#, "$ x $", "$HOME и $PATH",
                     "[цена](https://a.b/$x$)", "незакрытая $x", "US$ 5 и HK$ 7", #"сноски \[1\] и \[2, 3\]"#, #"- \[x\] дело"#,
                     #"слова \(в скобках\) и \[ссылка\]"#] {
            XCTAssertEqual(MathText.spans(in: text).map(\.tex), [], text)
        }
    }

    /// Испорченная формула не роняет разбор и не зацикливает его.
    func testBrokenFormulas() {
        for tex in ["", "}", "{", "&", #"\"#, #"\\"#, "^", "_", "x^", #"\frac"#, #"\frac{a"#, #"\left("#, #"\right)"#, #"\begin{cases} x"#,
                    #"\end{cases}"#, #"\begin"#, #"\sqrt["#, #"\left( \begin{matrix} a } & b"#, "}}}&&&",
                    String(repeating: "{", count: 500), String(repeating: #"\frac{"#, count: 500),
                    String(repeating: "x^", count: 500), String(repeating: #"\hat"#, count: 500)] {
            _ = MathText.plain(tex)
        }
    }

    func testBlocks() {
        func kinds(_ text: String) -> [MarkdownBlock.Kind] { MarkdownParser.parse(text).map(\.kind) }
        XCTAssertEqual(kinds("$$x = 1$$"), [.math("x = 1")])
        XCTAssertEqual(kinds("Формула:\n$$\nx\n+ y\n$$\nдальше"), [.paragraph("Формула:"), .math("x\n+ y"), .paragraph("дальше")])
        XCTAssertEqual(kinds("\\[ x \\]."), [.math("x")])
        XCTAssertEqual(kinds("$$x$$ — текст"), [.paragraph("$$x$$ — текст")])
        XCTAssertEqual(kinds("$$x\n\nтекст"), [.paragraph("$$x"), .paragraph("текст")])
        XCTAssertEqual(kinds("| a | b |\n|---|---|\n| $|x|$ | 1 |"), [.table(header: ["a", "b"], rows: [["$|x|$", "1"]])])
    }

    /// Живой ответ с формулами разбирается по хвосту так же, как целиком.
    func testStreamMatchesFullParse() {
        for sample in ["Текст:\n$$\nx = 1\n- y\n$$\n\nдальше\n\n$$z$$\nконец", "$$\nx\n\n- пункт\n- ещё\n\nтекст $$ и\n\nконец",
                       "a\n\n\\[\nx\n\\]\n\n$$y$$ и текст\n\n- п\n  $$\n  z\n  $$\n- к\n\nитог"] {
            var stream = MarkdownStream()
            var shown = ""
            for character in sample {
                shown.append(character)
                XCTAssertEqual(stream.update(shown), MarkdownParser.parse(shown), shown.debugDescription)
            }
        }
    }
}
