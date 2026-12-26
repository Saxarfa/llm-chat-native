import Foundation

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
