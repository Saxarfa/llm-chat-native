import SwiftUI

/// Отдельная формула ответа: дроби в два этажа, корни, матрицы, пределы у сумм. Шире ответа — листается вбок.
/// Формула внутри строки — обычный текст (`InlineMarkdown`, `MathText.runs`).
struct MathBlockView: View {
    let tex: String
    let style: AnswerStyle

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            MathRow(nodes: MathCache.nodes(tex), size: style.textSize * 1.08, design: style.design)
                .foregroundStyle(Theme.ink)
                .padding(.vertical, 2)
                .noScrollToTop()
        }
        // Короткая формула не «гуляет» вбок.
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

/// Ось формулы: на ней стоят дробные черты и середины скобок — чуть выше линии строки.
private enum MathAxis: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height / 2 }
}

private extension VerticalAlignment {
    static let mathAxis = VerticalAlignment(MathAxis.self)
}

/// Часть ряда: подряд идущие простые знаки — один `Text`, остальное — своим видом.
private enum MathPiece {
    case text([MathNode])
    case node(MathNode)

    static func split(_ nodes: [MathNode]) -> [MathPiece] {
        var pieces: [MathPiece] = []
        var plain: [MathNode] = []
        for node in flat(nodes) {
            if tall(node) {
                if !plain.isEmpty { pieces.append(.text(plain)) }
                plain = []
                pieces.append(.node(node))
            } else {
                plain.append(node)
            }
        }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return pieces
    }

    private static func flat(_ nodes: [MathNode]) -> [MathNode] {
        nodes.flatMap { node -> [MathNode] in
            if case .row(let inner) = node, inner.contains(where: tall) { return flat(inner) }
            return [node]
        }
    }

    /// Не помещается в строку текста: дробь, корень, матрица, сумма с пределами.
    static func tall(_ node: MathNode) -> Bool {
        switch node {
        case .fraction, .root, .grid, .large: return true
        case .row(let inner), .fence(_, let inner, _): return inner.contains(where: tall)
        case .script(let base, let sub, let sup):
            return base.contains(where: tall) || sub.contains(where: tall) || sup.contains(where: tall)
        case .symbol, .text, .function, .space: return false
        }
    }
}

private struct MathRow: View {
    let nodes: [MathNode]
    let size: CGFloat
    let design: Font.Design

    var body: some View {
        let pieces = MathPiece.split(nodes)
        HStack(alignment: .mathAxis, spacing: size * 0.14) {
            ForEach(pieces.indices, id: \.self) { index in
                switch pieces[index] {
                case .text(let plain): MathLine(nodes: plain, size: size, design: design, continued: index > 0)
                case .node(let node): MathNodeView(node: node, size: size, design: design)
                }
            }
        }
    }
}

/// Простые знаки одной строкой.
private struct MathLine: View {
    let nodes: [MathNode]
    let size: CGFloat
    let design: Font.Design
    /// Слева в том же ряду уже есть часть формулы.
    var continued = false

    var body: some View {
        // Неразрывные пробелы: обычный в конце строки `Text` мог бы отбросить.
        let runs = MathText.runs(nodes, continued: continued).map { source -> MathRun in
            var run = source
            run.text = run.text.replacingOccurrences(of: " ", with: "\u{A0}")
            return run
        }
        Text(InlineMarkdown.attributed(runs, size: size, design: design))
            .font(.system(size: size, design: design))
            .lineLimit(1)
            .fixedSize()
            .alignmentGuide(.mathAxis) { $0[.firstTextBaseline] - size * 0.27 }
    }
}

private struct MathNodeView: View {
    let node: MathNode
    let size: CGFloat
    let design: Font.Design

    var body: some View {
        switch node {
        case .fraction(let top, let bottom, let bar):
            let part = max(size * 0.88, 11)
            FractionLayout(gap: size * 0.16, barHeight: bar ? 1 : 0) {
                row(top, part)
                row(bottom, part)
                Rectangle().opacity(bar ? 1 : 0)
            }
            .padding(.horizontal, size * 0.06)
        case .root(let index, let body):
            HStack(alignment: .mathAxis, spacing: 0) {
                if !index.isEmpty {
                    // Показатель корня — над его левым плечом.
                    row(index, max(size * 0.6, 9))
                        .alignmentGuide(.mathAxis) { $0.height + size * 0.05 }
                        .padding(.trailing, -size * 0.2)
                }
                row(body, size)
                    .padding(.leading, size * 0.78)
                    .padding(.trailing, size * 0.1)
                    .padding(.top, size * 0.16)
                    .background {
                        RootShape(shoulder: size * 0.66)
                            .stroke(style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                    }
            }
        case .fence(let left, let body, let right):
            row(body, size)
                .padding(.leading, left.isEmpty ? 0 : size * 0.5)
                .padding(.trailing, right.isEmpty ? 0 : size * 0.5)
                .background(alignment: .leading) { bracket(left) }
                .background(alignment: .trailing) { bracket(right) }
        case .grid(let rows, let leading):
            MathGrid(rows: rows, leading: leading, size: size, design: design)
        case .large(let sign):
            largeSign(sign)
        case .script(let base, let sub, let sup):
            script(base, sub, sup)
        case .row(let nodes):
            row(nodes, size)
        case .symbol, .text, .function, .space:
            MathLine(nodes: [node], size: size, design: design)
        }
    }

    private func row(_ nodes: [MathNode], _ size: CGFloat) -> MathRow {
        MathRow(nodes: nodes, size: size, design: design)
    }

    @ViewBuilder
    private func bracket(_ mark: String) -> some View {
        if !mark.isEmpty {
            BracketShape(mark: mark)
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.3)
        }
    }

    @ViewBuilder
    private func largeSign(_ sign: String) -> some View {
        if sign.first?.isLetter == true {
            MathLine(nodes: [.function(sign)], size: size, design: design)
        } else {
            let points = size * 1.5
            Text(sign)
                .font(.system(size: points))
                .fixedSize()
                .alignmentGuide(.mathAxis) { $0[.firstTextBaseline] - points * 0.32 }
        }
    }

    @ViewBuilder
    private func script(_ base: [MathNode], _ sub: [MathNode], _ sup: [MathNode]) -> some View {
        let small = max(size * 0.7, 9)
        if base.count == 1, case .large(let sign) = base[0], !MathSymbols.integrals.contains(sign) {
            // Пределы суммы — над знаком и под ним.
            LimitsLayout(gap: 1) {
                largeSign(sign)
                row(sup, small)
                row(sub, small)
            }
        } else {
            ScriptLayout(gap: size * 0.06, overlap: size * 0.42) {
                row(base, size)
                row(sup, small)
                row(sub, small)
            }
        }
    }
}

/// Матрица, система, выравненные строки.
private struct MathGrid: View {
    let rows: [[[MathNode]]]
    let leading: Bool
    let size: CGFloat
    let design: Font.Design

    var body: some View {
        Grid(alignment: Alignment(horizontal: leading ? .leading : .center, vertical: .mathAxis),
             horizontalSpacing: size * (leading ? 0.4 : 0.8), verticalSpacing: size * 0.4) {
            ForEach(rows.indices, id: \.self) { number in
                GridRow {
                    ForEach(rows[number].indices, id: \.self) { column in
                        MathRow(nodes: rows[number][column], size: size, design: design)
                    }
                }
            }
        }
        .alignmentGuide(.mathAxis) { $0.height / 2 }
    }
}

/// Дробь: числитель, знаменатель и черта между ними (третий вид). Ось — по черте.
private struct FractionLayout: Layout {
    let gap: CGFloat
    let barHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let top = subviews[0].sizeThatFits(.unspecified), bottom = subviews[1].sizeThatFits(.unspecified)
        return CGSize(width: max(top.width, bottom.width) + gap * 2, height: top.height + bottom.height + gap * 2 + barHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let top = subviews[0].sizeThatFits(.unspecified)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + top.height + gap), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: barHeight))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .mathAxis, subviews.count == 3 else { return nil }
        return bounds.minY + subviews[0].sizeThatFits(.unspecified).height + gap + barHeight / 2
    }
}

/// Знак с пределами: сам знак, верхний и нижний. Ось — по знаку.
private struct LimitsLayout: Layout {
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +) + gap * 2)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sup = subviews[1].sizeThatFits(.unspecified)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .unspecified)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY + sup.height + gap), anchor: .top, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom, proposal: .unspecified)
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .mathAxis, subviews.count == 3 else { return nil }
        let sup = subviews[1].sizeThatFits(.unspecified)
        return bounds.minY + sup.height + gap + subviews[0].dimensions(in: .unspecified)[VerticalAlignment.mathAxis]
    }
}

/// Индексы у высокой части (скобок с дробью, корня): основа, верхний, нижний. Ось — по основе.
private struct ScriptLayout: Layout {
    let gap: CGFloat
    /// На сколько индекс заходит на высоту основы.
    let overlap: CGFloat

    private func frames(_ subviews: Subviews) -> (base: CGRect, sup: CGRect, sub: CGRect, size: CGSize) {
        let base = subviews[0].sizeThatFits(.unspecified)
        let sup = subviews[1].sizeThatFits(.unspecified), sub = subviews[2].sizeThatFits(.unspecified)
        let above = max(0, sup.height - overlap), below = max(0, sub.height - overlap)
        let x = base.width + gap
        return (CGRect(origin: CGPoint(x: 0, y: above), size: base),
                CGRect(origin: .init(x: x, y: above + min(0, overlap - sup.height)), size: sup),
                CGRect(origin: .init(x: x, y: above + base.height + below - sub.height), size: sub),
                CGSize(width: x + max(sup.width, sub.width), height: above + base.height + below))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.count == 3 ? frames(subviews).size : .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let all = frames(subviews)
        for (index, frame) in [all.base, all.sup, all.sub].enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  anchor: .topLeading, proposal: .unspecified)
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .mathAxis, subviews.count == 3 else { return nil }
        return bounds.minY + frames(subviews).base.minY + subviews[0].dimensions(in: .unspecified)[VerticalAlignment.mathAxis]
    }
}

/// Знак корня с чертой над выражением. `shoulder` — ширина «галочки» слева.
private struct RootShape: Shape {
    let shoulder: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY + rect.height * 0.08))
        path.addLine(to: CGPoint(x: rect.minX + shoulder * 0.25, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX + shoulder * 0.55, y: rect.maxY - 1))
        path.addLine(to: CGPoint(x: rect.minX + shoulder, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 1))
        return path
    }
}

/// Скобка во всю высоту выражения.
private struct BracketShape: Shape {
    let mark: String

    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: rect.width * 0.15, dy: 1)
        var path = Path()
        func line(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        // Правые скобки — отражение левых.
        let right = [")", "]", "}", "⟩", "⌋", "⌉"].contains(mark)
        let near = right ? area.minX : area.maxX, far = right ? area.maxX : area.minX
        let top = area.minY, bottom = area.maxY, middle = area.midY, center = area.midX
        switch mark {
        case "(", ")":
            path.move(to: CGPoint(x: near, y: top))
            path.addQuadCurve(to: CGPoint(x: near, y: bottom), control: CGPoint(x: far * 2 - near, y: middle))
        case "[", "]":
            line([CGPoint(x: near, y: top), CGPoint(x: far, y: top), CGPoint(x: far, y: bottom), CGPoint(x: near, y: bottom)])
        case "⌊", "⌋":
            line([CGPoint(x: far, y: top), CGPoint(x: far, y: bottom), CGPoint(x: near, y: bottom)])
        case "⌈", "⌉":
            line([CGPoint(x: near, y: top), CGPoint(x: far, y: top), CGPoint(x: far, y: bottom)])
        case "⟨", "⟩":
            line([CGPoint(x: near, y: top), CGPoint(x: far, y: middle), CGPoint(x: near, y: bottom)])
        case "{", "}":
            let turn = min(area.width, area.height / 4)
            path.move(to: CGPoint(x: near, y: top))
            path.addQuadCurve(to: CGPoint(x: center, y: top + turn), control: CGPoint(x: center, y: top))
            path.addLine(to: CGPoint(x: center, y: middle - turn))
            path.addQuadCurve(to: CGPoint(x: far, y: middle), control: CGPoint(x: center, y: middle))
            path.addQuadCurve(to: CGPoint(x: center, y: middle + turn), control: CGPoint(x: center, y: middle))
            path.addLine(to: CGPoint(x: center, y: bottom - turn))
            path.addQuadCurve(to: CGPoint(x: near, y: bottom), control: CGPoint(x: center, y: bottom))
        case "‖":
            line([CGPoint(x: center - 2, y: top), CGPoint(x: center - 2, y: bottom)])
            line([CGPoint(x: center + 2, y: top), CGPoint(x: center + 2, y: bottom)])
        default:
            line([CGPoint(x: center, y: top), CGPoint(x: center, y: bottom)])
        }
        return path
    }
}
