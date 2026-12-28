import SwiftUI

/// Разметка рамок FLUX 3 Klein (`StudioBoundingBoxes.tsx`): рамка рисуется пальцем по пустому месту, двигается
/// за середину и меняет размер за углы. Подложка — первый референс.
struct StudioBoxesWindow: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Int?
    @State private var drag: StudioBoxDrag?
    @State private var dragStart: CGPoint?
    @State private var backdrop: UIImage?

    private var studio: StudioModel { model.studio }
    private var boxes: [StudioBox] { studio.draft.boxes }
    /// Рамка под полем: выбранная, иначе последняя.
    private var current: Int? {
        if let selected, boxes.indices.contains(selected) { return selected }
        return boxes.isEmpty ? nil : boxes.count - 1
    }

    var body: some View {
        VStack(spacing: 12) {
            SheetHeader(title: "Рамки", subtitle: "\(boxes.count) из \(StudioKlein.boxLimit)")
            GeometryReader { area in
                field(fitted(area.size))
                    .frame(width: area.size.width, height: area.size.height)
            }
            .padding(.horizontal, 16)
            .allowsHitTesting(studio.canReuse)
            editor
                .disabled(!studio.canReuse)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .animation(Theme.appear, value: current)
                .animation(Theme.appear, value: current.map { boxes[$0].type })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .task(id: studio.draft.references.first?.id) {
            backdrop = nil
            guard let reference = studio.draft.references.first else { return }
            let loaded = await studio.referenceImage(reference, large: true)
            if !Task.isCancelled { withAnimation(Theme.appear) { backdrop = loaded } }
        }
    }

    // MARK: - Поле

    private var ratio: CGFloat {
        if let first = studio.draft.references.first, first.width > 0, first.height > 0 {
            return CGFloat(first.width) / CGFloat(first.height)
        }
        let (w, h) = studio.draft.dimensions
        return w > 0 && h > 0 ? CGFloat(w) / CGFloat(h) : 1
    }

    private func fitted(_ area: CGSize) -> CGSize {
        let width = max(1, min(area.width, area.height * ratio))
        return CGSize(width: width, height: max(1, width / ratio))
    }

    private func field(_ size: CGSize) -> some View {
        let shown = drag?.moved ?? boxes
        let active = drag == nil ? selected : drag?.selected
        return ZStack(alignment: .topLeading) {
            Theme.surface
            if let backdrop {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .transition(.opacity)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { index, box in
                StudioBoxFrame(box: box, index: index, active: index == active, field: size)
            }
            if let sketch = drag?.sketch {
                StudioBoxFrame(box: sketch, index: nil, active: true, field: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in move(value, size) }
                .onEnded { value in finish(value, size) }
        )
        .accessibilityIdentifier("studio.boxes.field")
    }

    private func share(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x / size.width, y: point.y / size.height)
    }

    private func move(_ value: DragGesture.Value, _ size: CGSize) {
        // Прерванный системой жест не сообщает о конце, поэтому новое касание узнаётся по его началу.
        if drag == nil || dragStart != value.startLocation {
            Keyboard.hide()
            dragStart = value.startLocation
            let reach = CGSize(width: 22 / size.width, height: 22 / size.height)
            drag = StudioBoxDrag(at: share(value.startLocation, size), boxes: boxes, selected: selected, reach: reach)
        }
        drag?.move(to: share(value.location, size))
    }

    private func finish(_ value: DragGesture.Value, _ size: CGSize) {
        guard var done = drag else { return }
        done.move(to: share(value.location, size))
        let result = done.finished
        if result.selected != selected { Haptics.selection() }
        studio.setBoxes(result.boxes)
        selected = result.selected
        drag = nil
        dragStart = nil
    }

    // MARK: - Рамка под полем

    @ViewBuilder
    private var editor: some View {
        if let index = current {
            VStack(spacing: 10) {
                tabs(index)
                SettingsCard {
                    SegmentRow(title: "Тип рамки", choices: [Choice("obj", "Объект"), Choice("text", "Текст")],
                               selected: boxes[index].type) { type in
                        change(index) { box in
                            box.type = type
                            if type == "obj" { box.text = "" }
                        }
                    }
                    if boxes[index].type == "text" {
                        CardDivider()
                        line("Точная надпись", index, \.text, limit: StudioKlein.textLimit)
                    }
                    CardDivider()
                    line(boxes[index].type == "text" ? "Шрифт и стиль" : "Описание объекта", index, \.desc, limit: StudioKlein.descLimit)
                }
            }
        } else {
            Text("Рамок нет")
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func tabs(_ current: Int) -> some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(boxes.indices, id: \.self) { index in tab(index, active: index == current) }
                    }
                }
                // Чип новой рамки последний и появлялся за краем.
                .onChange(of: current, initial: true) { _, index in
                    DispatchQueue.main.async { withAnimation(Theme.appear) { proxy.scrollTo(index, anchor: .center) } }
                }
            }
            SmallIconButton(symbol: "text.badge.plus", label: "Вставить \(StudioKlein.boxTag(current))") {
                studio.insertTag(StudioKlein.boxTag(current))
            }
            SmallIconButton(symbol: "trash", label: "Удалить рамку") { remove(current) }
        }
    }

    private func tab(_ index: Int, active: Bool) -> some View {
        Button {
            Haptics.tap()
            selected = index
        } label: {
            Text(StudioKlein.boxTag(index))
                .font(.system(size: TextSize.caption, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(active ? Theme.fillActive : Theme.fill, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func line(_ title: String, _ index: Int, _ key: WritableKeyPath<StudioBox, String>, limit: Int) -> some View {
        TextField(title, text: Binding(
            get: { boxes.indices.contains(index) ? boxes[index][keyPath: key] : "" },
            set: { value in change(index) { $0[keyPath: key] = StudioText.clip(value, limit) } }
        ))
        .font(.system(size: RowMetrics.text))
        .foregroundStyle(Theme.ink)
        .submitLabel(.done)
        .padding(.horizontal, RowMetrics.plainLeading)
        .frame(minHeight: RowMetrics.height)
        // У каждой рамки своё поле: иначе набор с автозаменой продолжился бы в соседней.
        .id("\(title)-\(index)")
    }

    private func change(_ index: Int, _ edit: (inout StudioBox) -> Void) {
        guard boxes.indices.contains(index) else { return }
        var next = boxes
        edit(&next[index])
        studio.setBoxes(next)
    }

    private func remove(_ index: Int) {
        guard boxes.indices.contains(index) else { return }
        Haptics.tap()
        var next = boxes
        next.remove(at: index)
        studio.setBoxes(next)
        selected = next.isEmpty ? nil : min(index, next.count - 1)
    }
}

/// Рамка на поле: тег, подпись и углы у выбранной.
private struct StudioBoxFrame: View {
    let box: StudioBox
    /// `nil` — рамка ещё рисуется.
    let index: Int?
    let active: Bool
    let field: CGSize

    private var label: String {
        guard let index else { return "" }
        let text = box.type == "text" && !box.text.isEmpty ? "«\(box.text)»" : box.desc
        return text.isEmpty ? StudioKlein.boxTag(index) : StudioKlein.boxTag(index) + " " + text
    }

    var body: some View {
        let width = CGFloat(box.w) * field.width
        let height = CGFloat(box.h) * field.height
        Rectangle()
            .fill(Theme.accent.opacity(active ? 0.22 : 0.1))
            .overlay(Rectangle().strokeBorder(active ? Theme.accent : Color.white.opacity(0.8), lineWidth: active ? 2 : 1))
            .overlay(alignment: .topLeading) {
                if !label.isEmpty {
                    Text(label)
                        .font(.system(size: TextSize.micro, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.6))
                        .frame(maxWidth: max(width, 44), alignment: .leading)
                }
            }
            .overlay { if active, index != nil { corners(width, height) } }
            .frame(width: width, height: height)
            .offset(x: CGFloat(box.x) * field.width, y: CGFloat(box.y) * field.height)
            .allowsHitTesting(false)
    }

    private func corners(_ width: CGFloat, _ height: CGFloat) -> some View {
        ForEach(Array(StudioBoxDrag.Corner.allCases.enumerated()), id: \.offset) { _, corner in
            Circle()
                .fill(.white)
                .overlay(Circle().strokeBorder(Theme.accent, lineWidth: 2))
                .frame(width: 14, height: 14)
                .position(x: corner.isLeft ? 0 : width, y: corner.isTop ? 0 : height)
        }
    }
}
