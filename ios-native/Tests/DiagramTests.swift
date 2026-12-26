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

    func testTellsTheServerThatDrawingsAreShown() {
        let body = ChatConfig.payload(chatID: "c", model: "chatgpt/gpt-6.3-astra", settings: ServerSettings(), overrides: nil,
                                      branch: "main", serverURL: nil, message: "Привет", messageID: "m")
        XCTAssertEqual(body["diagrams"] as? Bool, true)
    }
}
