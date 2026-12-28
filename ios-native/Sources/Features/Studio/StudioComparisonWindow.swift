import SwiftUI

/// Сравнение двух артов (`ArtComparison.tsx`): рядом или под шторкой, с общим масштабом. Список артов — снимок
/// на момент открытия: новый готовый арт не сдвигает выбранную пару.
struct StudioComparisonWindow: View {
    @Environment(AppModel.self) private var model
    @State private var jobs: [StudioJob] = []
    @State private var pair: StudioComparison?
    @State private var wipe = false
    @State private var split: CGFloat = 0.5
    @State private var view = StudioCompareView()
    @State private var pinch: StudioCompareView?
    @State private var pan: StudioCompareView?
    @State private var panStart = CGSize.zero
    /// Пальцы на арте. Прерванный системой жест о конце не сообщает, а это значение iOS сбрасывает сама.
    @GestureState private var pinching = false
    @GestureState private var panning = false
    /// С какого касания и места ведут ручку шторки: она не прыгает под палец.
    @State private var grip: (at: CGPoint, split: CGFloat)?
    @State private var showsRows = false

    private static let space = "studio.comparison"

    var body: some View {
        VStack(spacing: 10) {
            header
            if let pair {
                modes
                slots(pair)
                GeometryReader { area in
                    stage(pair, area.size)
                        .frame(width: area.size.width, height: area.size.height)
                }
                .padding(.horizontal, 12)
                strip(pair)
                differences(pair)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .onAppear {
            guard pair == nil else { return }
            jobs = StudioComparison.choice(scene: model.studio.sceneJobs, recent: model.studio.completed)
            pair = StudioComparison(jobs: jobs, initial: model.studio.selected?.id)
        }
        .onChange(of: pinching) { _, active in if !active { pinch = nil } }
        .onChange(of: panning) { _, active in if !active { pan = nil } }
        .sheet(isPresented: $showsRows) {
            if let pair { StudioComparisonRows(rows: pair.rows) }
        }
    }

    private var header: some View {
        SheetDismissBar(title: "Сравнение артов") {
            CircleIconButton(symbol: "arrow.left.arrow.right", label: "Поменять арты местами") {
                Haptics.tap()
                withAnimation(Theme.appear) {
                    pair?.swapArts()
                    split = 1 - split
                    reset()
                }
            }
        }
    }

    private var modes: some View {
        HStack(spacing: 8) {
            mode("Рядом", symbol: "rectangle.split.2x1", active: !wipe) { wipe = false }
            mode("Шторка", symbol: "circle.lefthalf.filled", active: wipe) { wipe = true }
            Button {
                Haptics.tap()
                withAnimation(Theme.spring) { reset() }
            } label: {
                Text(verbatim: "\(Int((view.zoom * 100).rounded()))%")
            }
            .buttonStyle(PillButtonStyle(fill: Theme.fill))
            .monospacedDigit()
            .accessibilityLabel("Сбросить масштаб сравнения")
        }
        .padding(.horizontal, 16)
    }

    private func mode(_ title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Theme.appear) {
                action()
                reset()
            }
        } label: {
            Label(title, line: symbol, size: IconSize.action)
                .font(.system(size: TextSize.note, weight: .medium))
                .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(active ? Theme.buttonPrimary : Theme.fill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Какой из артов заменит выбор в ленте.
    private func slots(_ pair: StudioComparison) -> some View {
        HStack(spacing: 8) {
            slot("A", pair.a, active: !pair.replacesB) { self.pair?.replacesB = false }
            slot("B", pair.b, active: pair.replacesB) { self.pair?.replacesB = true }
        }
        .padding(.horizontal, 16)
    }

    private func slot(_ letter: String, _ job: StudioJob, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            withAnimation(.easeOut(duration: 0.15), action)
        } label: {
            HStack(spacing: 8) {
                Text(letter).font(.system(size: TextSize.note, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "\(job.width) × \(job.height)")
                    if let seed = job.seed { Text(verbatim: "Seed \(seed)").foregroundStyle(Theme.muted) }
                }
                .font(.system(size: TextSize.caption).monospacedDigit())
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(active ? Theme.fillActive : Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(active ? Theme.ink.opacity(0.5) : Color.clear))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Выбрать арт \(letter) для замены")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - Арты

    @ViewBuilder
    private func stage(_ pair: StudioComparison, _ size: CGSize) -> some View {
        let ratio = CGFloat(max(1, pair.a.width)) / CGFloat(max(1, pair.a.height))
        if wipe {
            let width = max(1, min(size.width, size.height * ratio))
            curtain(pair, CGSize(width: width, height: max(1, width / ratio)))
        } else if StudioComparison.stacked(ratio: Double(ratio), in: size, gap: 8) {
            let half = CGSize(width: max(1, size.width), height: max(1, (size.height - 8) / 2))
            VStack(spacing: 8) {
                pane("A", pair.a, half)
                pane("B", pair.b, half)
            }
        } else {
            let half = CGSize(width: max(1, (size.width - 8) / 2), height: max(1, size.height))
            HStack(spacing: 8) {
                pane("A", pair.a, half)
                pane("B", pair.b, half)
            }
        }
    }

    private func pane(_ letter: String, _ job: StudioJob, _ size: CGSize) -> some View {
        picture(job, size)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(alignment: .topLeading) { mark(letter) }
            .contentShape(Rectangle())
            .gesture(moving(size, wipes: false))
            .simultaneousGesture(pinching(size))
            .onTapGesture(count: 2) { toggleZoom() }
    }

    private func curtain(_ pair: StudioComparison, _ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            picture(pair.b, size)
            picture(pair.a, size)
                .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(alignment: .topLeading) { mark("A") }
        .overlay(alignment: .topTrailing) { mark("B") }
        .contentShape(Rectangle())
        .gesture(moving(size, wipes: true))
        .simultaneousGesture(pinching(size))
        .onTapGesture(count: 2) { toggleZoom() }
        .overlay { divider(size) }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.space)
    }

    private func divider(_ size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2, height: size.height)
            LineIcon("arrow.left.and.right", size: IconSize.inline, weight: .semibold)
                .foregroundStyle(.black)
                .frame(width: 34, height: 34)
                .background(.white, in: Circle())
        }
        .shadow(color: .black.opacity(0.35), radius: 4)
        .frame(width: 44, height: size.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    if grip?.at != value.startLocation { grip = (value.startLocation, split) }
                    split = min(1, max(0, (grip?.split ?? split) + value.translation.width / size.width))
                }
        )
        .position(x: size.width * split, y: size.height / 2)
        .accessibilityLabel("Положение шторки")
    }

    private func picture(_ job: StudioJob, _ size: CGSize) -> some View {
        StudioComparisonImage(id: job.id)
            .frame(width: size.width, height: size.height)
            .scaleEffect(CGFloat(view.zoom))
            .offset(x: CGFloat(view.x) * size.width, y: CGFloat(view.y) * size.height)
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    private func mark(_ letter: String) -> some View {
        Text(letter)
            .font(.system(size: TextSize.micro, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(.black.opacity(0.55), in: Circle())
            .padding(6)
            .allowsHitTesting(false)
    }

    // MARK: - Масштаб

    private func pinching(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinching) { _, active, _ in active = true }
            .onChanged { value in
                let base = pinch ?? view
                pinch = base
                pan = nil
                let point = CGPoint(x: value.startAnchor.x - 0.5, y: value.startAnchor.y - 0.5)
                view = base.zoomed(to: base.zoom * Double(value.magnification), at: point)
            }
            .onEnded { _ in pinch = nil }
    }

    /// Увеличенные арты двигаются вместе; без увеличения палец в режиме шторки ведёт саму шторку.
    private func moving(_ size: CGSize, wipes: Bool) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($panning) { _, active, _ in active = true }
            .onChanged { value in
                guard pinch == nil else { return }
                if wipes, view.zoom <= 1 {
                    split = min(1, max(0, value.location.x / size.width))
                    return
                }
                // После щипка тот же палец продолжает с текущего места, а не с начала касания.
                if pan == nil {
                    pan = view
                    panStart = value.translation
                }
                view = (pan ?? view).panned(dx: Double((value.translation.width - panStart.width) / size.width),
                                            dy: Double((value.translation.height - panStart.height) / size.height))
            }
            .onEnded { _ in pan = nil }
    }

    private func toggleZoom() {
        withAnimation(Theme.spring) { view = view.zoom > 1 ? StudioCompareView() : view.zoomed(to: 2) }
    }

    private func reset() {
        view = StudioCompareView()
        pinch = nil
        pan = nil
    }

    // MARK: - Лента и различия

    private func strip(_ pair: StudioComparison) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(jobs) { job in choice(job, active: job.id == pair.active.id) }
                }
                .padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(pair.active.id, anchor: .center) }
        }
        .frame(height: 52)
    }

    private func choice(_ job: StudioJob, active: Bool) -> some View {
        Button {
            Haptics.tap()
            if pair?.select(job) == true { reset() }
        } label: {
            StudioThumb(id: job.id)
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                        .strokeBorder(active ? Theme.ink : Color.clear, lineWidth: 2)
                )
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Арт \(job.prompt.prefix(40))")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func differences(_ pair: StudioComparison) -> some View {
        let count = pair.rows.filter(\.different).count
        return Button("Различия в параметрах · \(count)") {
            Haptics.tap()
            showsRows = true
        }
        .buttonStyle(PillButtonStyle(fill: Theme.fill))
        .padding(.bottom, 8)
    }
}

/// Сначала уменьшенная картинка, затем оригинал; прежний арт стоит, пока не пришёл новый.
private struct StudioComparisonImage: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var loaded: (id: String, image: UIImage)?
    @State private var failed = false

    /// Готовая копия видна с первого кадра: «Рядом» и «Шторка» строят картинки заново, и арты мигали пустотой.
    private var image: UIImage? {
        if let loaded, loaded.id == id { return loaded.image }
        return ImageStore.image("art:\(id):o") ?? ImageStore.image("art:\(id):p") ?? loaded?.image
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().transition(.opacity)
            } else if failed {
                Text("Не удалось загрузить арт")
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            } else {
                DelayedSpinner()
            }
        }
        .animation(Theme.appear, value: image == nil)
        .task(id: id) {
            failed = false
            let small = await model.artImage(id, preview: true)
            guard !Task.isCancelled else { return }
            if let small { loaded = (id, small) }
            let full = await model.artImage(id, preview: false)
            guard !Task.isCancelled else { return }
            if let full { loaded = (id, full) } else if small == nil {
                loaded = nil
                failed = true
            }
        }
    }
}

private struct StudioComparisonRows: View {
    let rows: [StudioComparison.Row]
    @State private var onlyChanges = true

    var body: some View {
        let shown = onlyChanges ? rows.filter(\.different) : rows
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: "Различия в параметрах")
                Group {
                    SettingsCard {
                        ToggleRow(title: "Только различия", isOn: onlyChanges) { onlyChanges = $0 }
                    }
                    if shown.isEmpty {
                        SettingsNote(text: "Параметры совпадают")
                    } else {
                        SettingsCard {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { CardDivider() }
                                line(row)
                            }
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
            }
            .animation(Theme.appear, value: onlyChanges)
            .padding(.bottom, 32)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.canvas)
    }

    private func line(_ row: StudioComparison.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.label).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
            HStack(alignment: .top, spacing: 12) {
                value("A", row.a)
                value("B", row.b)
            }
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 12)
    }

    private func value(_ letter: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(letter).foregroundStyle(Theme.subtle)
            Text(text).foregroundStyle(Theme.ink).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.system(size: TextSize.note))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
