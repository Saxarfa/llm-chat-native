import XCTest
@testable import LLMChat

/// Ошибки вложений и просмотра картинок, найденные при разборе 28.12.2026.
@MainActor
final class MediaRepairTests: XCTestCase {
    /// Вложения готовятся по нескольку разом, а в поле встают в порядке выбора.
    func testAttachmentsKeepOrder() async {
        var running = 0, most = 0, taken: [Int] = []
        await AttachmentPrep.inOrder([0, 1, 2, 3, 4, 5]) { index -> Int in
            running += 1
            most = max(most, running)
            // Первые дольше последних.
            try? await Task.sleep(nanoseconds: UInt64(60 - index * 10) * 1_000_000)
            running -= 1
            return index
        } take: { taken.append($0) }
        XCTAssertEqual(taken, [0, 1, 2, 3, 4, 5])
        XCTAssertTrue(most > 1 && most <= 3, "разом готовится не больше трёх: \(most)")
    }

    /// Уходят только свои вчерашние файлы.
    func testOldSharedFilesLeave() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("shared-" + UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-2 * 86_400)
        let id = UUID().uuidString, model = UUID().uuidString + ".gguf"
        for (name, date) in [("llm-chat-a.png", old), ("Selene-a.png", Date()), (id + ".svg", old), (model, old), ("com.apple.x", old)] {
            let url = folder.appendingPathComponent(name)
            try Data([1]).write(to: url)
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        SharedFiles.sweep(folder)
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: folder.path)), ["Selene-a.png", "com.apple.x", model])
    }

    /// Взмах обратно отменяет и закрытие, и листание.
    func testViewerSwipe() {
        XCTAssertTrue(ViewerSwipe.closes(velocity: 1200, distance: 40))
        XCTAssertTrue(ViewerSwipe.closes(velocity: 0, distance: -120))
        XCTAssertFalse(ViewerSwipe.closes(velocity: -1200, distance: 200))
        XCTAssertFalse(ViewerSwipe.closes(velocity: 100, distance: 60))
        XCTAssertEqual(ViewerSwipe.page(velocity: 0, distance: -80), 1)
        XCTAssertEqual(ViewerSwipe.page(velocity: 700, distance: -80), -1)
        XCTAssertEqual(ViewerSwipe.page(velocity: 100, distance: 20), 0)
        XCTAssertEqual(ViewerSwipe.lift(way: 0, speed: 500), 0)
        XCTAssertEqual(ViewerSwipe.lift(way: -400, speed: 500), 0, "пальцем вели в другую сторону")
        XCTAssertTrue(ViewerSwipe.lift(way: -400, speed: -9000) <= 0.9)
    }
}
