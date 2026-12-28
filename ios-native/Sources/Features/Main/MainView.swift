import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Чат и боковое меню под ним, как у Claude: меню открывается кнопкой или движением пальца вправо,
/// чат при этом уезжает вправо карточкой со скруглёнными углами и тускнеет; меню стоит на месте.
struct MainView: View {
    private enum DragAxis { case horizontal, vertical }

    @Environment(AppModel.self) private var model
    @State private var isOpen: Bool
    @State private var dragX: CGFloat = 0
    @State private var axis: DragAxis?
    /// Сколько палец прошёл, пока движение признавали боковым: карточка трогается с места, а не прыгает на этот путь.
    @State private var grip: CGFloat = 0
    /// Номера последнего свайпа и последнего хода шторки: отложенное от прежних нового не касается.
    @State private var swipe = 0
    @State private var glides = 0
    /// Сбрасывается сам, даже если жест отменила система (например, перехватила прокрутка).
    @GestureState private var dragging = false
    /// Открыть-закрыть шторку и закрыть её — для экранов под ней (`DrawerAction`).
    @State private var toggle = DrawerAction()
    @State private var close = DrawerAction()
    /// «Открыть папку» из шторки «Агента».
    @State private var folders = DrawerAction()

    init(startOpen: Bool = false) {
        _isOpen = State(initialValue: startOpen)
    }

    var body: some View {
        GeometryReader { geo in
            let width = min((geo.size.width * 0.89).rounded(), 392)
            let offset = min(max((isOpen ? width : 0) + dragX, 0), width)
            let progress = width > 0 ? offset / width : 0

            ZStack(alignment: .leading) {
                Theme.rail.ignoresSafeArea()

                // Шторка и экраны получают постоянные `DrawerAction`, а не свежие замыкания: так на каждом кадре
                // свайпа (новый `dragX`) их тела не считаются заново целиком (аудит 20.11.2026).
                DrawerContent(folders: folders, close: close, visible: isOpen)
                    .frame(width: width)
                    // Закрываясь, меню чуть уезжает влево и гаснет (вход в чат «Навстречу», 18.11.2026);
                    // от хода карточки, поэтому так же ведёт себя и под пальцем. Гаснет под слоем цвета
                    // фона, а не через `.opacity`: кнопки меню на Liquid Glass прозрачность родителя
                    // переносят плохо.
                    .overlay {
                        Theme.rail.opacity(0.7 * (1 - Double(progress)))
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                    .offset(x: -28 * (1 - progress))
                    // Только пока палец ведёт: с паузой после свайпа пропадало первое нажатие по сессии.
                    .allowsHitTesting(isOpen && axis != .horizontal)
                    .accessibilityHidden(!isOpen)
                    // Закрытая шторка целиком под чатом — её анимации стоят.
                    .environment(\.motionLayer, .menu)

                // Group, не ZStack: с отдельным контейнером капсула и поиск не поднимались над клавиатурой (0.14).
                Group {
                    // Смена раздела (чат, студия, «Недавние») — мягкое проявление, а не резкая подмена.
                    if model.screen == .studio {
                        StudioScreen(onMenu: toggle)
                            .transition(.opacity)
                    } else if model.screen == .agent {
                        AgentScreen(onMenu: toggle)
                            .transition(.opacity)
                    } else if model.screen == .workspace {
                        ActorsHost(onMenu: toggle)
                            .transition(.opacity)
                    } else if model.screen == .recents {
                        RecentsScreen(onMenu: toggle)
                            .transition(.opacity)
                    } else {
                        ChatScreen(onMenu: toggle)
                            .transition(.opacity)
                    }
                }
                    .animation(model.sections.covered ? nil : .easeOut(duration: 0.24), value: model.screen)
                    .frame(width: geo.size.width)
                    // Протяжка по нижней панели: экран уезжает навстречу пальцу. До подложки, иначе у края открылась бы шторка.
                    .offset(x: model.sections.shift)
                    // Под открытой шторкой анимации стоят (`MotionLayer`).
                    .environment(\.motionLayer, .card)
                    .background(Theme.canvas.ignoresSafeArea())
                    .overlay {
                        Theme.canvas.opacity(0.62 * progress)
                            .ignoresSafeArea()
                            .allowsHitTesting(isOpen)
                            .onTapGesture { setOpen(false) }
                    }
                    .overlay {
                        CardEdge(progress: progress)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                    .offset(x: offset)
                    .accessibilityHidden(isOpen)
            }
            .simultaneousGesture(drag(width: width))
            .overlay { SectionStage() }
            .background { AgentLink() }
            .background { TouchWatch().frame(width: 0, height: 0).accessibilityHidden(true) }
            #if DEBUG
            // Итог замера рывков для UI-теста (`--measure-hitches`).
            .overlay(alignment: .topLeading) {
                if HitchMeter.enabled { HitchReport() }
            }
            #endif
            .onAppear {
                // Экран закрылся посреди свайпа (истёк вход) — его конец уже не придёт.
                DrawerSwipe.cancel()
                DrawerMotion.shared.set(covered: isOpen, shown: isOpen, moving: false)
                toggle.run = {
                    // Свайп, начатый на самой кнопке меню, уже открыл шторку.
                    guard !DrawerSwipe.blocksTaps else { return }
                    setOpen(!isOpen)
                }
                close.run = { setOpen(false) }
                folders.run = {
                    setOpen(false)
                    model.agent.showFolders = true
                }
            }
            .overlay(alignment: .bottom) { SessionOverlays() }
            .onChange(of: dragging) { _, active in
                guard !active else { return }
                // Жест отменён без onEnded — возвращаем меню на место.
                DispatchQueue.main.async {
                    let horizontal = axis == .horizontal
                    axis = nil
                    guard horizontal else { return }
                    DrawerSwipe.end()
                    TouchMark.release()
                    setOpen(isOpen)
                }
            }
        }
    }

    private func settle() {
        DrawerSwipe.end()
        let swipe = swipe
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            // Уже начали новый свайп — его кнопка остаётся выключенной.
            if swipe == self.swipe { TouchMark.release() }
        }
    }

    /// Открыть или закрыть меню. `way` — сколько карточке осталось пройти, `speed` — скорость пальца на отрыве (pt/с).
    private func setOpen(_ open: Bool, way: CGFloat = 0, speed: CGFloat = 0) {
        // И при закрытии: у шторки «Агента» клавиатура поиска осталась бы над его экраном.
        if open || isOpen { Keyboard.hide() }
        // Выбор в шторке уже отозвался на нажатие, второй толчок следом лишний.
        if open != isOpen { Haptics.tap(apart: 0.5) }
        #if DEBUG
        HitchMeter.shared.mark(open ? "drawer:open" : "drawer:close")
        #endif
        DrawerMotion.shared.set(covered: open, shown: true, moving: true)
        glides += 1
        let glide = glides
        withAnimation(Self.glide(way: way, speed: speed)) {
            isOpen = open
            dragX = 0
        } completion: {
            // Ось вертикальная — листают ленту, шторку это не держит.
            if glide == glides, axis != .horizontal { DrawerMotion.shared.set(covered: isOpen, shown: isOpen, moving: false) }
        }
        if open && model.screen != .agent { model.refreshChatsSoon() }
    }

    /// Без перелёта (просьба пользователя 22.11.2026: «убери пружинность»): затухание на грани отскока. Карточка подхватывает
    /// скорость пальца, а с места трогается плавно. Прежняя кривая `easeOut` с места шла на полной скорости: опоздавший первый
    /// кадр был виден прыжком, а после свайпа скорость менялась скачком.
    private static func glide(way: CGFloat, speed: CGFloat) -> Animation {
        let time = 0.3
        // Быстрее этого карточка проскочила бы своё место.
        let limit = 2 * Double.pi / time * 0.9
        let start = abs(way) > 1 ? min(max(Double(speed / way), 0), limit) : 0
        return .interpolatingSpring(duration: time, bounce: 0, initialVelocity: start)
    }

    /// Жест принимается только если начался горизонтально — вертикальный скролл не перехватывается.
    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if axis == nil {
                    // Палец листает код, таблицу или ленту студии — закрытое меню не трогаем.
                    let scrollingBlock = !isOpen && (DrawerSwipe.viewerOpen
                        || HorizontalScrollGuard.covers(value.startLocation)
                        || (!TouchMark.inGap(value.startLocation) && HorizontalScrollGuard.scrollsSideways(at: value.startLocation)))
                    let horizontal = !scrollingBlock
                        && abs(value.translation.width) > abs(value.translation.height) * 1.3
                    // Открытой шторке вправо ехать некуда: чуть съехавший палец — это нажатие на строку, а не свайп.
                    if horizontal, isOpen, (0..<30).contains(value.translation.width) { return }
                    axis = horizontal ? .horizontal : .vertical
                    if horizontal {
                        swipe += 1
                        grip = value.translation.width
                        DrawerMotion.shared.set(covered: false, shown: true, moving: true)
                        DrawerSwipe.begin()
                        // Лента под пальцем больше не листается вверх-вниз, а «⋯» под ним не откроется.
                        HorizontalScrollGuard.stopScrolling(at: value.startLocation)
                        TouchMark.hold(at: value.startLocation)
                        if Keyboard.isEditing { Keyboard.hide() }
                    }
                }
                guard axis == .horizontal else { return }
                dragX = value.translation.width - grip
            }
            .onEnded { value in
                let wasHorizontal = axis == .horizontal
                axis = nil
                guard wasHorizontal else { return }
                settle()
                let projected = (isOpen ? width : 0) + value.predictedEndTranslation.width - grip
                let open = projected > width / 2
                let current = min(max((isOpen ? width : 0) + value.translation.width - grip, 0), width)
                setOpen(open, way: (open ? width : 0) - current, speed: value.velocity.width)
            }
    }
}

/// Свайп шторки. Лента едет вместе с пальцем, поэтому палец, начавший свайп на картинке,
/// отпускается внутри неё же — и кнопка картинки срабатывала. Кнопки, открывающие что-то
/// на весь экран, спрашивают `blocksTaps` и в это время ничего не делают.
enum DrawerSwipe {
    /// Палец сейчас ведёт шторку.
    private static var leading = false
    /// Когда он оторвался. Кнопка под ним может сработать чуть позже отрыва (замечание 16.11.2026: закрываю шторку,
    /// а открывается чат, на котором лежал палец).
    private static var ended = Date.distantPast

    static func begin() { leading = true }

    static func end() {
        leading = false
        ended = Date()
    }

    static func cancel() {
        leading = false
        ended = .distantPast
    }

    /// Новое касание — уже не тот палец. Одной паузы мало: после открытия свайпом она съедала первое нажатие по сессии.
    static func touchBegan() {
        if !leading { ended = .distantPast }
    }

    /// Открыт просмотр картинки поверх экрана: свайп вбок не открывает меню.
    static var viewerOpen = false

    static var blocksTaps: Bool {
        leading || Date().timeIntervalSince(ended) < 0.4
    }
}

/// Сообщает `DrawerSwipe` о каждом новом касании окна. Сам касаний не забирает: сразу сдаётся.
private struct TouchWatch: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private let watcher = Watcher(target: nil, action: nil)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watcher.view?.removeGestureRecognizer(watcher)
            window?.addGestureRecognizer(watcher)
        }
    }

    final class Watcher: UIGestureRecognizer {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            DrawerSwipe.touchBegan()
            state = .failed
        }
    }
}

/// Для `Menu`: система открывает его на отрыве пальца, без действия, где проверить свайп, поэтому меню, с которого
/// повели шторку, на это время выключено.
struct DrawerLock: ViewModifier {
    @State private var held = false

    func body(content: Content) -> some View {
        content
            .disabled(held)
            .background(TouchMarker(lock: { held = $0 }))
    }
}

extension EnvironmentValues {
    /// На каком слое стоит вид; сам слой не меняется, поэтому и окружение экрана — тоже.
    var motionLayer: MotionLayer {
        get { self[MotionLayerKey.self] }
        set { self[MotionLayerKey.self] = newValue }
    }
}

private struct MotionLayerKey: EnvironmentKey {
    static let defaultValue = MotionLayer.none
}

/// Луна, волна и живой фон не перерисовываются, пока их слоя не видно: чат — под открытой шторкой, шторка — под чатом.
/// Спрашивают это только они сами. Флаг в окружении всего экрана заставлял на каждое открытие шторки сверяться всю ленту.
enum MotionLayer {
    case none, card, menu

    @MainActor
    var paused: Bool {
        switch self {
        case .none: return false
        case .card: return DrawerMotion.shared.cardCovered
        case .menu: return !DrawerMotion.shared.menuShown
        }
    }
}

@MainActor
@Observable
final class DrawerMotion {
    static let shared = DrawerMotion()
    fileprivate(set) var cardCovered = false
    fileprivate(set) var menuShown = false
    /// Шторка едет: тяжёлое в это время не строится.
    fileprivate(set) var moving = false

    fileprivate func set(covered: Bool, shown: Bool, moving: Bool) {
        if cardCovered != covered { cardCovered = covered }
        if menuShown != shown { menuShown = shown }
        if self.moving != moving { self.moving = moving }
    }
}

/// Действие шторки (открыть, закрыть) для экранов под ней — один объект на всё время жизни `MainView`.
/// Экран получает его вместо замыкания: SwiftUI сравнивает объект по ссылке и не пересчитывает экран на каждом
/// кадре свайпа (замыкания он сравнить не может, аудит 20.11.2026). `.equatable()` для этого не годится: с ним
/// экран переставал получать безопасную зону клавиатуры, и капсула ввода оставалась под клавиатурой
/// (UI-тесты сборки 0.16.5 (45), при тёмной теме системы).
@MainActor
final class DrawerAction {
    var run: () -> Void = {}

    func callAsFunction() { run() }
}

/// Шторка раздела: у «Агента» своя, у остальных — сессии чата. Построены обе, ненужная стоит за краем экрана. Замена одной
/// другой (`if … else`) оставляла прежнюю поверх новой: у «Агента» открывались сессии чата (0.27.0–0.27.3).
/// Слоем, не ZStack: с отдельным контейнером капсула чата оставалась под клавиатурой (0.27.4).
/// Не `.opacity`: стеклянные кнопки прозрачность родителя переносят плохо.
/// Раздел читает сама, а замыканий не получает: с ними список проектов и сессий пересчитывался на каждом кадре свайпа.
private struct DrawerContent: View {
    @Environment(AppModel.self) private var model
    let folders: DrawerAction
    let close: DrawerAction
    let visible: Bool
    /// Шторка «Агента» строится при первом входе в раздел и остаётся.
    @State private var built = false
    private static let away: CGFloat = -2000

    var body: some View {
        let agent = model.screen == .agent
        SidebarView(onClose: close)
            .offset(x: agent ? Self.away : 0)
            .overlay {
                if agent || built {
                    AgentDrawer(folders: folders, close: close, visible: visible && agent)
                        .offset(x: agent ? 0 : Self.away)
                        .transition(.identity)
                }
            }
            .transaction(value: agent) { $0.animation = nil }
            .onChange(of: agent, initial: true) { _, now in if now { built = true } }
    }
}

/// Замыкание для списка создаётся здесь, а не в `DrawerContent`: иначе скрытый за краем список сессий «Агента»
/// пересчитывался бы в первом кадре каждого хода шторки чата.
private struct AgentDrawer: View {
    let folders: DrawerAction
    let close: DrawerAction
    let visible: Bool

    var body: some View {
        AgentSessionsSheet(onFolders: { folders() }, onClose: close, visible: visible)
    }
}

/// То же для «Актёров»: их список пересчитывался на каждом кадре свайпа.
private struct ActorsHost: View {
    @Environment(AppModel.self) private var model
    let onMenu: DrawerAction

    var body: some View {
        ActorsSheet(onMenu: onMenu, onStart: { model.screen = .chat })
    }
}

/// Держит связь с сессией «Агента», пока приложение впереди и раздел открыт или был открыт недавно (`AgentModel.wanted`).
/// Открытая отсюда папка (`epoch`) начинает поток заново.
private struct AgentLink: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let agent = model.agent
        // Шторка уведомлений и переключатель приложений — это `.inactive`: связь из-за них не рвётся.
        let live = phase != .background && agent.wanted
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: "\(live)-\(agent.epoch)") {
                if live { await agent.follow() }
            }
    }
}

/// Левый край карточки: линия и два скруглённых угла цвета меню. Правый край в это время за экраном.
/// Уголок рисуется один раз в полный размер, а по ходу шторки только растёт из угла экрана: прежняя маска во весь экран
/// перерисовывалась на каждом кадре.
private struct CardEdge: View {
    let progress: CGFloat

    var body: some View {
        // Нулевой масштаб Core Animation не принимает.
        let scale = max(progress, 0.001)
        ZStack(alignment: .leading) {
            // Только между уголками: свою часть линии рисуют они сами.
            Theme.line
                .frame(width: 1)
                .frame(maxHeight: .infinity)
                .padding(.vertical, CardCorner.side * scale)
                .opacity(Double(progress))
            VStack(spacing: 0) {
                CardCorner()
                    .scaleEffect(scale, anchor: .topLeading)
                Spacer(minLength: 0)
                CardCorner()
                    .scaleEffect(x: 1, y: -1)
                    .scaleEffect(scale, anchor: .bottomLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct CardCorner: View {
    private static let radius: CGFloat = 42
    /// Непрерывное скругление длиннее своего радиуса.
    static let side: CGFloat = 68

    var body: some View {
        let card = Path(roundedRect: CGRect(x: 0, y: 0, width: 600, height: 600), cornerRadius: Self.radius, style: .continuous)
        let line = Path(roundedRect: CGRect(x: 0.5, y: 0.5, width: 599, height: 599), cornerRadius: Self.radius - 0.5, style: .continuous)
        ZStack(alignment: .topLeading) {
            Path(CGRect(x: 0, y: 0, width: Self.side, height: Self.side)).subtracting(card).fill(Theme.rail)
            line.stroke(Theme.line, lineWidth: 1)
        }
        .frame(width: Self.side, height: Self.side, alignment: .topLeading)
        .clipped()
    }
}
