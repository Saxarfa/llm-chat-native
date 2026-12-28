import Foundation

/// Референсы и рамки FLUX 3 Klein — перенос `StudioKleinReferences.tsx` и `StudioBoundingBoxes.tsx`.
/// Менять вместе с сайтом.
enum StudioKlein {
    static let referenceLimit = 10
    static let boxLimit = 20
    static let textLimit = 200
    static let descLimit = 500
    /// Меньшая рамка — случайное касание.
    static let minSpan = 0.03

    static func referenceTag(_ index: Int) -> String { "<ref_image_\(index)>" }
    /// Рамки в промпте считаются с единицы, референсы — с нуля.
    static func boxTag(_ index: Int) -> String { "<obj_\(index + 1)>" }

    /// Свои теги в промпте: расширение промпта сервер тогда пропускает.
    static func hasTags(_ prompt: String) -> Bool {
        prompt.range(of: "<(?:ref_image_[0-9]+|obj_[0-9]+)>", options: .regularExpression) != nil
    }

    struct Row: Identifiable {
        let id: String
        let index: Int
        let reference: StudioReference
    }

    /// Строки списка референсов: ключ свой даже у двух одинаковых файлов. С номером вместо ключа при удалении гасла не та.
    static func rows(_ list: [StudioReference]) -> [Row] {
        var seen: [String: Int] = [:]
        return list.enumerated().map { index, item in
            let count = seen[item.id, default: 0]
            seen[item.id] = count + 1
            return Row(id: "\(item.id)#\(count)", index: index, reference: item)
        }
    }

    /// Доля кадра с точностью сайта.
    static func round(_ value: Double) -> Double {
        (min(1, max(0, value)) * 10000).rounded() / 10000
    }
}

extension StudioDraft {
    /// Тег встаёт в конец промпта через пробел.
    mutating func insert(tag: String) {
        var text = prompt
        while let last = text.last, last.isWhitespace { text.removeLast() }
        let next = text.isEmpty ? tag : text + " " + tag
        guard next.utf16.count <= 16000 else { return }
        prompt = next
    }

    /// Последний референс убран — размера «По референсу» больше нет.
    mutating func setReferences(_ list: [StudioReference]) {
        references = Array(list.prefix(StudioKlein.referenceLimit))
        if references.isEmpty, size == "ref" { size = "1024x1024" }
    }
}

/// Одно движение пальца по полю рамок. Точки — в долях кадра. Рамки во время движения считаются от
/// исходных, поэтому ошибка округления не копится, а в черновик уходит только итог.
struct StudioBoxDrag: Equatable {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    enum Mode: Equatable {
        case draw
        case move(Int)
        case resize(Int, Corner)
        /// Рамок уже двадцать: касание поля только снимает выбор.
        case idle
    }

    let mode: Mode
    let start: CGPoint
    let boxes: [StudioBox]
    private(set) var current: CGPoint

    /// `reach` — половина зоны нажатия угла в долях кадра (кадр не квадратный, поэтому по осям она разная).
    init(at point: CGPoint, boxes: [StudioBox], selected: Int?, reach: CGSize) {
        let point = Self.inside(point)
        start = point
        current = point
        self.boxes = boxes
        if let selected, boxes.indices.contains(selected), let corner = Self.corner(at: point, of: boxes[selected], reach: reach) {
            mode = .resize(selected, corner)
        } else if let selected, boxes.indices.contains(selected), Self.contains(boxes[selected], point) {
            mode = .move(selected)
        } else if let index = boxes.lastIndex(where: { Self.contains($0, point) }) {
            // Наложенные рамки: верхняя — та, что нарисована последней.
            mode = .move(index)
        } else {
            mode = boxes.count < StudioKlein.boxLimit ? .draw : .idle
        }
    }

    mutating func move(to point: CGPoint) { current = Self.inside(point) }

    /// Что выбрано, пока палец на экране.
    var selected: Int? {
        switch mode {
        case .move(let index), .resize(let index, _): return index
        case .draw, .idle: return nil
        }
    }

    /// Рисуемая рамка, даже если она ещё меньше допустимой.
    var sketch: StudioBox? {
        guard mode == .draw else { return nil }
        let x = StudioKlein.round(min(start.x, current.x))
        let y = StudioKlein.round(min(start.y, current.y))
        return StudioBox(x: x, y: y, w: StudioKlein.round(min(1 - x, abs(current.x - start.x))),
                         h: StudioKlein.round(min(1 - y, abs(current.y - start.y))))
    }

    /// Рамки с учётом движения; новая рамка сюда входит только в `finished`.
    var moved: [StudioBox] {
        var result = boxes
        switch mode {
        case .draw, .idle:
            break
        case .move(let index):
            guard start != current else { break }
            let box = boxes[index]
            result[index].x = StudioKlein.round(min(max(box.x + current.x - start.x, 0), 1 - box.w))
            result[index].y = StudioKlein.round(min(max(box.y + current.y - start.y, 0), 1 - box.h))
        case .resize(let index, let corner):
            guard start != current else { break }
            let box = boxes[index]
            let span = StudioKlein.minSpan
            var left = box.x, top = box.y, right = box.x + box.w, bottom = box.y + box.h
            if corner.isLeft { left = min(max(current.x, 0), right - span) } else { right = max(min(current.x, 1), left + span) }
            if corner.isTop { top = min(max(current.y, 0), bottom - span) } else { bottom = max(min(current.y, 1), top + span) }
            let x = StudioKlein.round(left), y = StudioKlein.round(top)
            result[index].x = x
            result[index].y = y
            result[index].w = max(span, StudioKlein.round(min(right - left, 1 - x)))
            result[index].h = max(span, StudioKlein.round(min(bottom - top, 1 - y)))
        }
        return result
    }

    /// Палец поднят: итоговые рамки и выбранная.
    var finished: (boxes: [StudioBox], selected: Int?) {
        guard let sketch else { return (moved, selected) }
        guard sketch.w >= StudioKlein.minSpan, sketch.h >= StudioKlein.minSpan else { return (boxes, nil) }
        return (boxes + [sketch], boxes.count)
    }

    private static func inside(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }

    private static func contains(_ box: StudioBox, _ point: CGPoint) -> Bool {
        point.x >= box.x && point.x <= box.x + box.w && point.y >= box.y && point.y <= box.y + box.h
    }

    /// Ближайший угол в пределах касания: у мелкой рамки зоны углов перекрываются.
    private static func corner(at point: CGPoint, of box: StudioBox, reach: CGSize) -> Corner? {
        guard reach.width > 0, reach.height > 0 else { return nil }
        var best: (corner: Corner, distance: Double)?
        for corner in Corner.allCases {
            let dx = (point.x - (corner.isLeft ? box.x : box.x + box.w)) / reach.width
            let dy = (point.y - (corner.isTop ? box.y : box.y + box.h)) / reach.height
            guard abs(dx) <= 1, abs(dy) <= 1 else { continue }
            let distance = Double(dx * dx + dy * dy)
            if best == nil || distance < best!.distance { best = (corner, distance) }
        }
        return best?.corner
    }
}
