import SwiftUI

/// Чат, Студия, Агент и библиотека пресетов. Выбранный раздел отмечен плашкой и заливкой значка.
/// Стоит внутри нижней полосы каждого экрана под капсулой, а не общим слоем в `MainView`: отдельный контейнер
/// лишал капсулу безопасной зоны клавиатуры. С клавиатурой экран её убирает.
/// Замер снимков 26.12.2026: плашка 68×44, шаг 84, центр в 52 pt от низа экрана.
/// Палец ведёт `SectionTouch`; пока он на панели, её рисует `SectionStage` на том же месте.
struct SectionBar: View {
    @Environment(AppModel.self) private var model
    @State private var probe = FrameProbe()
    @GestureState private var pressed = false

    private var tabs: [SectionTab] { SectionTab.shown(agent: !model.agent.denied) }
    /// «Недавние» — часть чата.
    private var current: Int { tabs.firstIndex { $0.screen == (model.screen == .recents ? .chat : model.screen) } ?? 0 }

    private func layout() -> SectionLayout {
        SectionLayout(bar: probe.frame, count: tabs.count, screen: UIScreen.main.bounds.width)
    }

    var body: some View {
        let touch = model.sections
        let tabs = self.tabs, current = self.current
        SectionFace(tabs: tabs, selected: current, plate: nil, held: false) { index in
            if model.screen != tabs[index].screen { model.screen = tabs[index].screen }
        }
        .opacity(touch.mode == .idle ? 1 : 0)
        .frame(maxWidth: CGFloat(tabs.count) * 84)
        .frameProbe(probe)
        .modifier(DrawerFreeZone())
        // Один жест на весь ряд. Если его отменит система, iOS сама сбросит `pressed`.
        .overlay {
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($pressed) { _, state, _ in state = true }
                    .onChanged { value in
                        guard touch.mode != .idle || !DrawerSwipe.blocksTaps else { return }
                        touch.move(to: value.location, from: value.startLocation, layout: layout(), tabs: tabs, home: current)
                    }
                    .onEnded { _ in touch.end() })
                .accessibilityHidden(true)
        }
        .onChange(of: pressed) { _, down in if !down { touch.lifted() } }
        .frame(maxWidth: .infinity)
        .padding(.top, 11)
        .padding(.bottom, Screen.bottomInset > 0 ? -4 : 8)
        #if DEBUG
        .task {
            guard let pose = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--section=") }) else { return }
            try? await Task.sleep(for: .seconds(1))
            touch.pose(String(pose.dropFirst(10)), layout: layout(), tabs: tabs, home: current)
        }
        #endif
    }
}

/// Ряд вкладок с плашкой. `plate` — середина плашки от левого края ряда; без неё она стоит под выбранной.
struct SectionFace: View {
    @Environment(AppModel.self) private var model
    let tabs: [SectionTab]
    let selected: Int
    let plate: CGFloat?
    let held: Bool
    /// Ширина ряда, если она известна заранее; иначе ряд измеряет себя сам.
    var span: CGFloat?
    var pick: ((Int) -> Void)?
    @State private var measured: CGFloat = 0
    private var width: CGFloat { span ?? measured }

    private var stride: CGFloat { width / CGFloat(max(1, tabs.count)) }
    private var x: CGFloat { plate ?? stride * (CGFloat(selected) + 0.5) }

    /// Значок заливается по мере того, как плашка подходит к нему.
    private func fill(_ index: Int) -> Double {
        guard stride > 0 else { return index == selected ? 1 : 0 }
        let center: CGFloat = stride * (CGFloat(index) + 0.5)
        let away: CGFloat = abs(x - center) / (stride * 0.8)
        return Double(max(0, 1 - away))
    }

    private func busy(_ screen: MainScreen) -> Bool {
        screen == .studio ? model.studio.working : screen == .agent && model.agent.busy
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let amount = fill(index)
                ZStack {
                    LineIcon(tab.icon, size: IconSize.tab)
                        .foregroundStyle(Theme.subtle)
                        .opacity(1 - amount)
                    LineIcon(tab.icon + ".fill", size: IconSize.tab)
                        .foregroundStyle(Theme.ink)
                        .opacity(amount)
                }
                .overlay(alignment: .topTrailing) {
                    // В разделе идёт работа.
                    if index != selected, busy(tab.screen) {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: 4, y: -2)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { pick?(index) }
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier(tab.identifier)
            }
        }
        .background {
            Capsule()
                .fill(Theme.capsuleControl)
                .frame(width: max(0, min(held ? 80 : 68, stride - 4)), height: held ? 48 : 44)
                .position(x: x, y: 22)
                .opacity(width > 0 ? 1 : 0)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured = $0 }
    }
}

/// Что рисуется поверх экрана, пока палец на нижней панели: затемнение, значок вкладки, подпись или меню и сама панель.
struct SectionStage: View {
    @Environment(AppModel.self) private var model

    static let follow = Animation.interactiveSpring(response: 0.2, dampingFraction: 0.84)
    /// Подпись чуть отстаёт от плашки.
    private static let trail = Animation.interactiveSpring(response: 0.3, dampingFraction: 0.82)

    var body: some View {
        let touch = model.sections
        GeometryReader { geo in
            if touch.mode != .idle {
                content(touch, geo.size).transition(.identity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func content(_ touch: SectionTouch, _ size: CGSize) -> some View {
        let bar = touch.layout.bar
        let held = touch.mode != .leaving
        return ZStack(alignment: .topLeading) {
            Theme.canvas
                .opacity(touch.cover)
                .animation(.easeOut(duration: 0.17), value: touch.cover)
            SectionReel(tabs: touch.tabs, home: touch.home, opened: touch.opened, travel: touch.layout.travel, place: touch.place)
                .animation(Self.follow, value: touch.place)
                .opacity(touch.gone ? 0 : 1)
                .animation(.easeOut(duration: 0.2), value: touch.gone)
            SectionFace(tabs: touch.tabs, selected: touch.target, plate: touch.plate - bar.minX, held: held, span: bar.width)
                .frame(width: bar.width, height: 44)
                .animation(Self.follow, value: touch.plate)
                .animation(Self.follow, value: held)
                .position(x: bar.midX, y: bar.midY)
            label(touch)
                .position(x: min(max(touch.plate, 72), size.width - 72), y: bar.midY - 49)
                .animation(Self.trail, value: touch.plate)
            menu(touch)
        }
    }

    private func label(_ touch: SectionTouch) -> some View {
        ZStack {
            if touch.labelled, let tab = touch.tab {
                ZStack {
                    Text(tab.title)
                        .fixedSize()
                        .id(tab.id)
                        .transition(.opacity)
                }
                .font(.system(size: TextSize.caption, weight: .semibold))
                .foregroundStyle(Theme.buttonPrimaryText)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Theme.buttonPrimary, in: Capsule())
                .transition(.asymmetric(insertion: .scale(scale: 0.6, anchor: .bottom).combined(with: .opacity),
                                        removal: .scale(scale: 0.88, anchor: .bottom).combined(with: .opacity)))
            }
        }
        .animation(.smooth(duration: 0.2), value: touch.target)
        .animation(.smooth(duration: 0.18), value: touch.labelled)
    }

    private func menu(_ touch: SectionTouch) -> some View {
        let rect = touch.menu
        let origin = UnitPoint(x: rect.width > 0 ? (touch.layout.center(touch.target) - rect.minX) / rect.width : 0.5, y: 1)
        let shown = touch.mode == .menu && !touch.actions.isEmpty
        return ZStack {
            if shown {
                SectionMenu(actions: touch.actions, row: touch.row)
                    .id(touch.target)
                    .transition(.opacity)
                    .frame(width: rect.width, height: rect.height)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.poster, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.poster, style: .continuous).strokeBorder(Theme.capsuleLine))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.poster, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 24, y: 8)
                    .transition(.asymmetric(insertion: .scale(scale: 0.4, anchor: origin).combined(with: .opacity),
                                            removal: .scale(scale: 0.9, anchor: origin).combined(with: .opacity)))
            }
        }
        .position(x: rect.midX, y: rect.midY)
        .animation(.smooth(duration: 0.22), value: touch.target)
        .animation(shown ? .spring(response: 0.3, dampingFraction: 0.76) : .easeOut(duration: 0.14), value: shown)
    }
}

/// Страницы под пальцем: открытый раздел — сам экран (его сдвигает `MainView`, здесь он гаснет под цветом фона), остальные —
/// бледные значки. Числа — с записи приложения Claude 27.12.2026: сдвиг и яркость зависят от плашки линейно.
/// `Animatable`: рывок через несколько вкладок прокручивает и промежуточные.
private struct SectionReel: View, Animatable {
    let tabs: [SectionTab]
    let home: Int
    let opened: Bool
    let travel: CGFloat
    var place: CGFloat

    var animatableData: CGFloat {
        get { place }
        set { place = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            Theme.canvas.opacity(opened ? 1 : 1 - SectionLayout.visible(CGFloat(home) - place))
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                if index != home {
                    let away = CGFloat(index) - place
                    LineIcon(tab.icon + ".fill", size: 42)
                        .foregroundStyle(Theme.ink)
                        .opacity(0.14 * SectionLayout.visible(away))
                        .position(x: geo.size.width / 2 + away * travel, y: geo.size.height * 0.46)
                }
            }
        }
    }
}

private struct SectionMenu: View {
    let actions: [SectionAction]
    let row: Int?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                HStack(spacing: 14) {
                    LineIcon(action.icon, size: IconSize.large)
                        .foregroundStyle(action.main ? Theme.ink : Theme.muted)
                        .frame(width: 24)
                    Text(action.title)
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: SectionLayout.rowHeight)
                .background(row == index ? Theme.fillActive : Color.clear,
                            in: RoundedRectangle(cornerRadius: Radius.question, style: .continuous))
                .padding(.horizontal, SectionLayout.menuPadding)
            }
        }
        .padding(.vertical, SectionLayout.menuPadding)
        .animation(.easeOut(duration: 0.1), value: row)
    }
}
