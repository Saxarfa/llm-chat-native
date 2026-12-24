import SwiftUI
import UIKit

/// Значок интерфейса: рисунок общего с сайтом набора под именем системного символа (`IconDrawing`). Толщина линии
/// от размера почти не зависит. Цвет — `foregroundStyle`, как у символа.
struct LineIcon: View {
    private let name: String
    private let size: CGFloat
    private let weight: Font.Weight
    private let box: CGFloat?

    init(_ name: String, size: CGFloat = IconSize.row, weight: Font.Weight = .regular) {
        self.name = name
        self.size = size
        self.weight = weight
        box = nil
    }

    /// Сетка ровно в `box` pt у любого рисунка — для ряда, где значки стоят вплотную.
    init(_ name: String, box: CGFloat) {
        self.name = name
        self.box = box
        size = box
        weight = .regular
    }

    var body: some View {
        Image(uiImage: Self.image(name, size: size, weight: weight, box: box))
            .renderingMode(.template)
            // Как у системных символов: середина значка — на середине прописных букв строки рядом.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + size * 0.35 }
            .alignmentGuide(.lastTextBaseline) { $0[VerticalAlignment.center] + size * 0.35 }
            .accessibilityHidden(true)
    }

    /// Картинка для системного меню и кнопок UIKit. Поле у всех одно, поэтому столбик значков в меню ровный.
    static func menuImage(_ name: String) -> UIImage {
        image(name, size: IconSize.row, weight: .regular, canvas: 22)
    }

    static func image(_ name: String, size: CGFloat, weight: Font.Weight = .regular, box: CGFloat? = nil,
                      canvas: CGFloat? = nil) -> UIImage {
        let bold = weight == .semibold || weight == .bold
        let key = "\(name) \(size) \(bold) \(box ?? 0) \(canvas ?? 0)" as NSString
        if let ready = cache.object(forKey: key) { return ready }
        let image = draw(name, size: size, bold: bold, box: box, canvas: canvas).withRenderingMode(.alwaysTemplate)
        cache.setObject(image, forKey: key)
        return image
    }

    private static let cache = NSCache<NSString, UIImage>()

    private static func draw(_ name: String, size: CGFloat, bold: Bool, box: CGFloat?, canvas: CGFloat?) -> UIImage {
        guard let drawing = IconDrawing(symbol: name) else {
            let look = UIImage.SymbolConfiguration(pointSize: size, weight: bold ? .semibold : .regular)
            return UIImage(systemName: name, withConfiguration: look) ?? UIImage()
        }
        let side = box ?? (size * drawing.scale).rounded()
        // Самым мелким — тоньше: при 1,5 pt рисунок 11 pt слипается.
        let line: CGFloat = (bold ? 1.7 : 1.5) * (size > IconSize.badge ? 1 : 0.85)
        let paths = drawing.parts.map { (kind: $0.kind, path: path($0.steps, unit: side / 24)) }
        var frame = CGRect(x: 0, y: 0, width: side, height: side)
        if let canvas {
            frame = CGRect(x: (side - canvas) / 2, y: (side - canvas) / 2, width: canvas, height: canvas)
        } else if drawing.isSign, box == nil {
            // Поле 1 pt вокруг линии: в строке стрелка и крестик стоят там же, где системные.
            let ink = paths.reduce(CGRect.null) { $0.union($1.path.boundingBoxOfPath) }.insetBy(dx: -line / 2 - 1, dy: -line / 2 - 1)
            let width = ink.width.rounded(.up), height = ink.height.rounded(.up)
            frame = CGRect(x: ink.midX - width / 2, y: ink.midY - height / 2, width: width, height: height)
        }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        return UIGraphicsImageRenderer(size: frame.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: -frame.minX, y: -frame.minY)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for part in paths {
                context.addPath(part.path)
                context.setBlendMode(part.kind == .cut || part.kind == .wideCut ? .clear : .normal)
                switch part.kind {
                case .fill:
                    context.fillPath()
                    continue
                case .line: context.setLineWidth(line)
                case .cut: context.setLineWidth(line * 1.2)
                case .wideCut: context.setLineWidth(line * 3)
                }
                context.strokePath()
            }
        }
    }

    private static func path(_ steps: [IconDrawing.Step], unit: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let grid = CGAffineTransform(scaleX: unit, y: unit)
        for step in steps {
            switch step {
            case .move(let point): path.move(to: point, transform: grid)
            case .line(let point): path.addLine(to: point, transform: grid)
            case .curve(let first, let second, let end): path.addCurve(to: end, control1: first, control2: second, transform: grid)
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

/// Значок, который меняется на месте (замок, глаз, «скопировано»): новый проявляется поверх старого.
struct IconSwap: View {
    private let name: String
    private let size: CGFloat
    private let weight: Font.Weight

    init(_ name: String, size: CGFloat = IconSize.row, weight: Font.Weight = .regular) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    var body: some View {
        ZStack {
            LineIcon(name, size: size, weight: weight)
                .id(name)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
        .animation(Theme.appear, value: name)
    }
}

extension Label where Title == Text, Icon == Image {
    /// Строка системного меню: в нём SwiftUI берёт только готовую картинку.
    init(_ title: String, icon name: String) {
        self.init { Text(title) } icon: { Image(uiImage: LineIcon.menuImage(name)) }
    }
}

extension Label where Title == Text, Icon == LineIcon {
    /// Подпись со значком на экране.
    init(_ title: String, line name: String, size: CGFloat, weight: Font.Weight = .regular) {
        self.init { Text(title) } icon: { LineIcon(name, size: size, weight: weight) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    /// Кнопка системного меню со значком набора.
    init(_ title: String, icon name: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, icon: name) }
    }
}
