import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import LLMChat

final class StudioIdeaTests: XCTestCase {
    func testCatalogAndArtwork() throws {
        let items = StudioIdea.all
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertEqual(StudioIdea.initial?.id, "StudioBeacon")
        for item in items {
            XCTAssertFalse(item.title.isEmpty || item.caption.isEmpty || item.prompt.isEmpty)
            #if canImport(UIKit)
            let image = try XCTUnwrap(UIImage(named: item.id), item.id)
            XCTAssertEqual(image.size.width, image.size.height)
            XCTAssertGreaterThan(image.size.width, 0)
            #endif
        }
    }

    func testAppendOnlyOnce() throws {
        let idea = try XCTUnwrap(StudioIdea.initial)
        XCTAssertEqual(idea.adding(to: " \n "), idea.prompt)
        let draft = "  Палитра моря 🏝️\n"
        let combined = try XCTUnwrap(idea.adding(to: draft))
        XCTAssertEqual(combined, draft + idea.prompt)
        XCTAssertEqual(idea.adding(to: "Туман"), "Туман\n" + idea.prompt)
        XCTAssertNil(idea.adding(to: combined))
    }

    func testNeverTruncatesDraft() throws {
        let idea = try XCTUnwrap(StudioIdea.initial)
        let room = 16_000 - idea.prompt.utf16.count - 1
        let draft = String(repeating: "а", count: room - 2) + "🌅"
        XCTAssertEqual(idea.adding(to: draft)?.utf16.count, 16_000)
        XCTAssertNil(idea.adding(to: draft + "а"))
    }
}
