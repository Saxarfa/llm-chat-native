import SwiftUI
import XCTest
@testable import LLMChat

final class DiagramTests: XCTestCase {
    func testDrawsMermaidAndWholeSVGOnly() {
        XCTAssertEqual(DiagramKind(language: "Mermaid", code: ""), .mermaid)
        XCTAssertEqual(DiagramKind(language: "svg", code: "<svg"), .svg)
        XCTAssertEqual(DiagramKind(language: "chart", code: "{"), .chart)
        XCTAssertEqual(DiagramKind(language: "xml", code: "<?xml version=\"1.0\"?>\n<svg viewBox=\"0 0 1 1\"><g/></svg>\n"), .svg)
        XCTAssertNil(DiagramKind(language: "html", code: "<div><svg></svg></div>"))
        XCTAssertNil(DiagramKind(language: "", code: "<svg></svg>"))
        XCTAssertNil(DiagramKind(language: "swift", code: "let a = 1"))
    }

    func testWaitsForTheEndOfTheDrawing() {
        XCTAssertFalse(DiagramKind.svg.isComplete("<svg><g/>", writing: true))
        XCTAssertTrue(DiagramKind.svg.isComplete("<svg><g/></svg>\n", writing: true))
        XCTAssertFalse(DiagramKind.mermaid.isComplete("flowchart TD\n A --> B", writing: true))
        XCTAssertTrue(DiagramKind.mermaid.isComplete("flowchart TD\n A --> B", writing: false))
    }

    /// Место под пальцем — как у сайта (`spotAt` в `LiveChart.tsx`).
    func testChartValuesUnderTheFinger() throws {
        func chart(_ find: String, _ spots: String) throws -> ChartValues {
            let text = #"{"find":"\#(find)","plot":{"x":40,"y":30,"width":200,"height":100},"spots":[\#(spots)],"head":["Год","км"],"rows":[["Нил","6 650"]]}"#
            return try JSONDecoder().decode(ChartValues.self, from: Data(text.utf8))
        }
        let row = ##"{"name":"","color":"#338ced","value":"5 км"}"##
        let line = try chart("x", #"{"x":60,"y":50,"title":"1","rows":[\#(row)]},{"x":160,"y":50,"title":"2","rows":[\#(row)]}"#)
        XCTAssertEqual(line.spot(at: CGPoint(x: 100, y: 60)), 0)
        XCTAssertEqual(line.spot(at: CGPoint(x: 130, y: 60)), 1)
        XCTAssertNil(line.spot(at: CGPoint(x: 100, y: 5)))
        XCTAssertEqual(line.text, "Год\tкм\nНил\t6 650")
        let points = try chart("point", #"{"x":60,"y":50,"title":"","rows":[\#(row)]}"#)
        XCTAssertEqual(points.spot(at: CGPoint(x: 80, y: 60)), 0)
        XCTAssertNil(points.spot(at: CGPoint(x: 150, y: 60)))
        // Круг: сектора идут от верха по часовой стрелке.
        let pie = try chart("sector", #"{"x":0,"y":0,"title":"","from":0,"rows":[]},{"x":0,"y":0,"title":"","from":3.14,"rows":[]}"#)
        XCTAssertEqual(pie.spot(at: CGPoint(x: 170, y: 80)), 0)
        XCTAssertEqual(pie.spot(at: CGPoint(x: 110, y: 80)), 1)
        XCTAssertNil(pie.spot(at: CGPoint(x: 300, y: 80)))
    }

    /// Цвета стоят на своих местах, хотя код порезан на куски.
    func testCodeRunsAreCutByPieces() {
        let parts = CodeRuns.cut(["да 🙂", "", "x"], runs: [2, 1, 3, -1, 2, 4, 1, 6])
        XCTAssertEqual(parts, [[.init(text: "да", color: 1), .init(text: " 🙂", color: -1)], [], [.init(text: "x", color: 6)]])
        XCTAssertEqual(CodeRuns.cut(["ab"], runs: []), [[.init(text: "ab", color: -1)]])
        XCTAssertEqual(CodeLanguage.fileName("Python title=a.py"), "code.py")
        XCTAssertEqual(CodeLanguage.fileName(""), "text.txt")
        XCTAssertEqual(CodeLanguage.of(path: "src/App.test.tsx"), "typescript")
    }

    func testCodeIsPainted() async throws {
        let code = ["def go():", "    return 'да'"]
        let made = await CodeColors.shared.paint(code, "python", keep: true)
        let painted = try XCTUnwrap(made)
        XCTAssertEqual(painted.map { String($0.characters) }, code)
        let color: Color? = painted[0].runs.first?.attributes.swiftUI.foregroundColor
        XCTAssertEqual(color, Theme.code[1])
        XCTAssertNotNil(CodeColors.ready(code, "python"))
        let unknown = await CodeColors.shared.paint(code, "нет такого", keep: true)
        XCTAssertNil(unknown)
    }

    func testTellsTheServerThatDrawingsAreShown() {
        let body = ChatConfig.payload(chatID: "c", model: "chatgpt/gpt-6.3-astra", settings: ServerSettings(), overrides: nil,
                                      branch: "main", serverURL: nil, message: "Привет", messageID: "m")
        XCTAssertEqual(body["diagrams"] as? Bool, true)
    }
}
