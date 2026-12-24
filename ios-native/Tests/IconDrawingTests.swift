import XCTest
@testable import LLMChat

/// Значки: рисунки набора сайта под именами системных символов.
final class IconDrawingTests: XCTestCase {
    func testEveryNameHasDrawingInsideGrid() {
        for symbol in IconDrawing.names.keys {
            guard let drawing = IconDrawing(symbol: symbol) else {
                XCTFail("\(symbol): нет рисунка")
                continue
            }
            for step in drawing.parts.flatMap(\.steps) {
                let points: [CGPoint]
                switch step {
                case .move(let point), .line(let point): points = [point]
                case .curve(let first, let second, let end): points = [first, second, end]
                case .close: points = []
                }
                XCTAssertTrue(points.allSatisfy { (-0.5...24.5).contains($0.x) && (-0.5...24.5).contains($0.y) }, symbol)
            }
        }
        XCTAssertTrue(IconCatalog.drawings.values.allSatisfy { IconDrawing.parts($0) != nil })
    }

    func testBrokenSourceIsRejected() {
        XCTAssertNil(IconDrawing(symbol: "нет такого"))
        XCTAssertNil(IconDrawing.parts("lM1 2L"))
        XCTAssertNil(IconDrawing.parts("xM1 2"))
        XCTAssertNil(IconDrawing.parts(""))
    }

    /// В меню поле одно, в строке у знака — по рисунку, у картинки — квадрат; без рисунка — системный символ.
    @MainActor
    func testImageSizes() {
        for symbol in ["trash", "xmark", "chevron.right"] {
            XCTAssertEqual(LineIcon.menuImage(symbol).size, CGSize(width: 22, height: 22), symbol)
        }
        XCTAssertEqual(LineIcon.image("trash", size: IconSize.row).size, CGSize(width: 20, height: 20))
        let chevron = LineIcon.image("chevron.right", size: IconSize.inline, weight: .semibold).size
        XCTAssertLessThan(chevron.width, 11)
        XCTAssertEqual(chevron.height, 15, accuracy: 1.5)
        XCTAssertGreaterThan(LineIcon.image("figure.walk", size: IconSize.row).size.width, 5)
    }

    /// Значок не пустой: в картинке есть непрозрачные точки.
    @MainActor
    func testIconsAreDrawn() throws {
        for symbol in ["magnifyingglass", "checkmark.circle.fill", "stop.fill", "ellipsis", "lock.fill"] {
            let image = try XCTUnwrap(LineIcon.image(symbol, size: IconSize.row).cgImage, symbol)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                                      bitsPerComponent: 8, bytesPerRow: image.width,
                                                      space: CGColorSpaceCreateDeviceGray(),
                                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            XCTAssertGreaterThan(pixels.filter { $0 > 128 }.count, 40, symbol)
        }
    }
}
