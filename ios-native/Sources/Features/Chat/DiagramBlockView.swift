import SwiftUI

/// Схема или рисунок ответа картинкой, как `Diagram.tsx` сайта. Код — по кнопке; если рисунка не вышло, остаётся код.
struct DiagramBlockView<Source: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let kind: DiagramKind
    let code: String
    /// Блок ещё дописывается: рисовать рано.
    let writing: Bool
    /// Обычный блок кода; действие — кнопка «Показать рисунок» в его шапке.
    @ViewBuilder let source: ((() -> Void)?) -> Source
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsCode = false
    @State private var probe = FrameProbe()
    /// Числа графика вместо рисунка.
    @State private var showsTable = false
    @State private var spot: Int?

    private var values: ChartValues? { kind == .chart && shown != nil ? DiagramRenderer.values(key) : nil }
    private var key: String { DiagramRenderer.key(kind, code, dark: scheme != .light) }
    private var complete: Bool { kind.isComplete(code, writing: writing) }
    /// Нарисованное раньше видно с первого кадра.
    private var shown: UIImage? { image ?? (complete ? DiagramRenderer.ready(key) : nil) }

    var body: some View {
        Group {
            if failed {
                source(nil)
            } else if showsCode {
                source { showsCode = false }
            } else {
                panel
            }
        }
        .task(id: complete ? key : "") { await draw() }
        .onChange(of: code) { _, _ in spot = nil }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(kind.title)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.subtle)
                Spacer(minLength: 8)
                if let values {
                    CodeHeaderButton(symbol: showsTable ? "chart.bar" : "tablecells", label: showsTable ? "Показать график" : "Показать числа") {
                        showsTable.toggle()
                        spot = nil
                    }
                    if let picture = shown, !showsTable {
                        CodeHeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Открыть на весь экран") { open(picture) }
                    }
                    CopyButton(text: values.text, label: "Скопировать числа")
                } else {
                    CodeHeaderButton(symbol: "chevron.left.forwardslash.chevron.right", label: "Показать код") { showsCode = true }
                    CopyButton(text: code, label: "Скопировать код")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)
            if let values, showsTable {
                TableBlockView(header: values.head, rows: values.rows, nested: true)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            } else if let values, let picture = shown {
                ChartPicture(values: values, picture: picture, spot: $spot, probe: probe)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            } else if let picture = shown {
                Button { open(picture) } label: { drawing(picture) }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel("Открыть на весь экран")
                    .accessibilityIdentifier("diagram.picture")
                    .transition(.opacity)
            } else {
                WaveText(text: "Рисую…", size: TextSize.note)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .animation(Theme.appear, value: shown == nil)
    }

    /// Рисунок и график растут до ширины блока. Схема — в свой размер: ужатая по высоте, она мельчит буквы.
    private func drawing(_ picture: UIImage) -> some View {
        Image(uiImage: picture)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: kind == .mermaid ? picture.size.width : .infinity, maxHeight: kind == .svg ? 520 : .infinity)
            .frameProbe(probe)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
            .contentShape(Rectangle())
    }

    private func open(_ picture: UIImage) {
        guard !DrawerSwipe.blocksTaps else { return }
        Keyboard.hide()
        model.viewer = ViewerItem(source: .attachment(key), origin: ViewerOrigin(frame: probe.frame, cornerRadius: 0, image: picture,
                                                                                        place: { [probe] in probe.frame }))
    }

    private func draw() async {
        guard complete else {
            // Код снова пишется: прежняя неудача была от недописанного.
            failed = false
            return
        }
        let made = try? await DiagramRenderer.shared.draw(kind, code, dark: scheme != .light)
        guard !Task.isCancelled else { return }
        image = made
        failed = made == nil
    }
}

/// График, у которого касание показывает значения, как `LiveChart.tsx` сайта.
private struct ChartPicture: View {
    let values: ChartValues
    let picture: UIImage
    @Binding var spot: Int?
    let probe: FrameProbe
    @State private var width: CGFloat = 0

    /// Во сколько раз картинка на экране крупнее своих точек.
    private var scale: CGFloat { width > 0 && picture.size.width > 0 ? width / picture.size.width : 1 }

    var body: some View {
        Image(uiImage: picture)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .frameProbe(probe)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay {
                if let spot, values.spots.indices.contains(spot) {
                    let chosen = values.spots[spot]
                    ZStack {
                        mark(chosen, at: spot)
                        ChartTipPlace(point: CGPoint(x: chosen.x * scale, y: chosen.y * scale),
                                      top: values.find == .x ? (values.plot.y + 4) * scale : nil) { ChartTip(spot: chosen) }
                    }
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard !DrawerSwipe.blocksTaps else { return }
                let found = values.spot(at: CGPoint(x: point.x / scale, y: point.y / scale))
                let next = found == spot ? nil : found
                if next != nil { Haptics.selection() }
                spot = next
            }
            .accessibilityIdentifier("diagram.chart")
    }

    private func mark(_ chosen: ChartValues.Spot, at index: Int) -> some View {
        let plot = values.plot.rect, find = values.find, size = scale
        return Canvas { context, _ in
            context.scaleBy(x: size, y: size)
            if let area = chosen.area {
                context.fill(Path(roundedRect: area.rect, cornerRadius: 4), with: .color(Theme.ink.opacity(0.07)))
            } else if find == .sector, let from = chosen.from {
                let to = values.spots.indices.contains(index + 1) ? values.spots[index + 1].from ?? .pi * 2 : .pi * 2
                var path = Path()
                let center = CGPoint(x: plot.midX, y: plot.midY)
                path.move(to: center)
                path.addArc(center: center, radius: plot.width / 2, startAngle: .radians(from - .pi / 2), endAngle: .radians(to - .pi / 2), clockwise: false)
                path.closeSubpath()
                context.fill(path, with: .color(Theme.ink.opacity(0.18)))
            } else if find == .x {
                context.fill(Path(CGRect(x: chosen.x - 0.5, y: plot.minY, width: 1, height: plot.height)), with: .color(Theme.muted))
            }
            let radius: CGFloat = find == .point ? 7 : 5
            for row in chosen.rows {
                guard let x = row.x, let y = row.y else { continue }
                let dot = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                context.fill(dot, with: .color(ChartTip.color(row.color)))
                context.stroke(dot, with: .color(Theme.rail), lineWidth: 2)
            }
        }
    }
}

private struct ChartTip: View {
    let spot: ChartValues.Spot

    nonisolated static func color(_ hex: String) -> Color {
        UInt32(hex.dropFirst(), radix: 16).map { Color(hex: $0) } ?? .clear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !spot.title.isEmpty { Text(spot.title).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted) }
            ForEach(Array(spot.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 7) {
                    Capsule().fill(Self.color(row.color)).frame(width: 12, height: 3)
                    Text(row.value).fontWeight(.semibold).monospacedDigit().fixedSize()
                    if !row.name.isEmpty { Text(row.name).foregroundStyle(Theme.muted).lineLimit(2) }
                }
                .font(.system(size: TextSize.caption))
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}

/// Подпись рядом с местом: справа, а у правого края — слева; за край рисунка не выходит.
private struct ChartTipPlace: Layout {
    let point: CGPoint
    let top: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let tip = subviews.first else { return }
        let room = ProposedViewSize(width: min(260, bounds.width * 0.75), height: nil), size = tip.sizeThatFits(room)
        let left = point.x + 14 + size.width <= bounds.width ? point.x + 14 : max(0, point.x - 14 - size.width)
        let level = min(max(0, top ?? point.y - size.height / 2), max(0, bounds.height - size.height))
        tip.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + level), anchor: .topLeading, proposal: room)
    }
}

/// Кнопка-значок в шапке блока кода и рисунка.
struct CodeHeaderButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            action()
        } label: {
            LineIcon(symbol, size: IconSize.inline)
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(label)
    }
}
