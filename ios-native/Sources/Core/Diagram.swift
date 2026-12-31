import CoreGraphics
import Foundation

/// Места значений графика в точках его картинки и его числа — `values` в `nativeDiagram.ts`.
struct ChartValues: Decodable, Equatable {
    enum Find: String, Decodable { case x, y, point, sector }

    struct Area: Decodable, Equatable {
        let x: Double, y: Double, width: Double, height: Double
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct Row: Decodable, Equatable {
        let name: String
        /// «#338ced»; пусто — строка «Всего».
        let color: String
        let value: String
        var x: Double?
        var y: Double?
    }

    struct Spot: Decodable, Equatable {
        let x: Double, y: Double
        let title: String
        var from: Double?
        var area: Area?
        let rows: [Row]
    }

    let find: Find
    let plot: Area
    let spots: [Spot]
    let head: [String]
    let rows: [[String]]

    /// Числа для вставки в таблицу.
    var text: String { ([head] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") }

    /// Место под пальцем (`spotAt` в `LiveChart.tsx`): ближайшее по оси, ближайшая точка или сектор.
    func spot(at point: CGPoint) -> Int? {
        let x = Double(point.x), y = Double(point.y)
        if find == .sector {
            let dx = x - plot.x - plot.width / 2, dy = y - plot.y - plot.height / 2
            guard !spots.isEmpty, hypot(dx, dy) <= plot.width / 2 + 6 else { return nil }
            let angle = atan2(dy, dx) + .pi / 2, turn = angle < 0 ? angle + .pi * 2 : angle
            return spots.lastIndex { turn >= ($0.from ?? 0) - 1e-6 } ?? 0
        }
        guard x >= plot.x - 24, x <= plot.x + plot.width + 24, y >= plot.y - 16, y <= plot.y + plot.height + 30 else { return nil }
        var best: Int?, least = find == .point ? 48 : Double.infinity
        for (index, spot) in spots.enumerated() {
            let away = find == .x ? abs(spot.x - x) : find == .y ? abs(spot.y - y) : hypot(spot.x - x, spot.y - y)
            if away < least { (least, best) = (away, index) }
        }
        return best
    }
}

/// Блок ответа, который показывается рисунком, — как `diagramKind` сайта (`frontend/src/diagram.ts`).
enum DiagramKind: String {
    case svg, mermaid, chart

    init?(language: String, code: String) {
        switch language.lowercased() {
        case "svg": self = .svg
        case "mermaid": self = .mermaid
        case "chart": self = .chart
        // Рисунок под чужим именем: весь блок — один SVG.
        case "xml", "html":
            guard Self.isWholeSVG(code) else { return nil }
            self = .svg
        default: return nil
        }
    }

    static func isWholeSVG(_ code: String) -> Bool {
        code.range(of: #"^\s*(?:<\?xml[^>]*>\s*)?<svg[\s>]"#, options: [.regularExpression, .caseInsensitive]) != nil && endsSVG(code)
    }

    /// Рисунок дописан: у SVG это видно по самому коду, у схемы и графика — по концу блока.
    func isComplete(_ code: String, writing: Bool) -> Bool {
        !writing || (self == .svg && Self.endsSVG(code))
    }

    private static func endsSVG(_ code: String) -> Bool {
        code.suffix(64).range(of: #"</svg>\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    var title: String {
        switch self {
        case .svg: "Рисунок"
        case .mermaid: "Схема"
        case .chart: "График"
        }
    }
}
