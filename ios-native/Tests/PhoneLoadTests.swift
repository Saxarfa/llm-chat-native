import XCTest
@testable import LLMChat

/// Управляем завершением чтения заголовка. Вместо загрузки весов отмечаем вызов движка.
final class PhoneLoadTests: XCTestCase {
    func testSessionKeysDoNotOverlapEachOtherOrThePictureBuffer() {
        let ids = ["a/b", "a_b", "a:b", "A", "a", "pictures", String(repeating: "ч", count: 500)]
        let keys = ids.map(PhoneStateFiles.name)
        XCTAssertEqual(Set(keys.map { $0.lowercased() }).count, ids.count)
        XCTAssertTrue(keys.allSatisfy { $0.utf8.count <= 250 && !$0.contains("/") && $0 != "pictures" })
        XCTAssertEqual(PhoneStateFiles.name("chat_1"), "chat_1")
    }

    @MainActor
    func testCancelWhileReadingTheHeader() async throws {
        let phone = PhoneModels()
        let reading = expectation(description: "Чтение заголовка")
        var resume: CheckedContinuation<Void, Never>?
        let first = Task {
            try await phone.scheduleLoad("one", inspect: {
                await withCheckedContinuation { resume = $0; reading.fulfill() }
            }) { XCTFail("Отменённая загрузка дошла до движка") }
        }
        await fulfillment(of: [reading], timeout: 3)
        XCTAssertEqual(phone.loadingFile, "one")
        phone.cancelLoad()
        try XCTUnwrap(resume).resume()
        do {
            try await first.value
            XCTFail("Отмена не дошла до ожидающего вопроса")
        } catch is PhoneLoadCancelled {}
        XCTAssertNil(phone.loadingFile)
    }

    @MainActor
    func testReplacementWinsAndRepeatedSelectionSharesOneLoad() async throws {
        for next in ["two", "one"] {
            let phone = PhoneModels()
            let reading = expectation(description: "Чтение первого заголовка")
            var resume: CheckedContinuation<Void, Never>?
            var started: [String] = []
            let first = Task {
                try await phone.scheduleLoad("one", inspect: {
                    await withCheckedContinuation { resume = $0; reading.fulfill() }
                }) { started.append("one") }
            }
            await fulfillment(of: [reading], timeout: 3)
            let release = try XCTUnwrap(resume)
            // Обе задачи на MainActor. Чтение закончится после постановки второго запроса.
            Task { release.resume() }
            try await phone.scheduleLoad(next, inspect: {}) { started.append(next) }
            do {
                try await first.value
                XCTAssertEqual(next, "one")
            } catch is PhoneLoadCancelled {
                XCTAssertEqual(next, "two")
            }
            XCTAssertEqual(started, [next])
            XCTAssertNil(phone.loadingFile)
        }
    }
}
