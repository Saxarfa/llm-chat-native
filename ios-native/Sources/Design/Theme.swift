import SwiftUI
import UIKit

/// Цвета приложения: тёмные — классическая тёмная тема сайта, светлые — светлая (`frontend/src/theme.css`).
/// Каждый цвет сам меняется вместе с темой (светлая, тёмная или как в системе — см. `Appearance`).
/// OLED и тёмная используют один UIUserInterfaceStyle. Отдельное наблюдаемое значение
/// обновляет и уже открытые листы SwiftUI при переключении между ними.
@Observable
private final class Palette {
    static let shared = Palette()
    var oled = Appearance.saved == .oled
}

enum Theme {
    static var canvas: Color { Palette.shared.oled ? Color(hex: 0x000000) : canvasBase }
    private static let canvasBase = dynamic(dark: 0x181818, light: 0xF7F5F0)
    static var surface: Color { Palette.shared.oled ? Color(hex: 0x171717) : surfaceBase }
    private static let surfaceBase = dynamic(dark: 0x242424, light: 0xFFFDF8)
    static var rail: Color { Palette.shared.oled ? Color(hex: 0x000000) : railBase }
    private static let railBase = dynamic(dark: 0x181818, light: 0xEEEBE3)
    static let ink = dynamic(dark: 0xEDEDED, light: 0x302E28)
    static var muted: Color { Palette.shared.oled ? Color(hex: 0xACACAC) : mutedBase }
    private static let mutedBase = dynamic(dark: 0x999999, light: 0x686256)
    static var subtle: Color { Palette.shared.oled ? Color(hex: 0x999999) : subtleBase }
    private static let subtleBase = dynamic(dark: 0x909090, light: 0x736C5F)
    static let caption = dynamic(dark: 0x999999, light: 0x5E594E)
    static var rowSelected: Color { Palette.shared.oled ? Color(hex: 0x202020) : rowSelectedBase }
    private static let rowSelectedBase = dynamic(UIColor(hex: 0x262626), UIColor(hex: 0x514832, alpha: 0.12))
    static var page: Color { Palette.shared.oled ? Color(hex: 0x000000) : pageBase }
    private static let pageBase = dynamic(dark: 0x181818, light: 0xF2F0EA)
    /// Синяя точка у сессии, ответ в которой пришёл, пока её не открывали.
    static let unread = dynamic(dark: 0x4076CF, light: 0x2F6FDB)
    static let line = dynamic(UIColor.white.withAlphaComponent(0.075), UIColor(hex: 0x514832, alpha: 0.11))
    static let fill = dynamic(UIColor.white.withAlphaComponent(0.06), UIColor(hex: 0x514832, alpha: 0.06))
    static let fillActive = dynamic(UIColor.white.withAlphaComponent(0.11), UIColor(hex: 0x514832, alpha: 0.11))
    static let buttonPrimary = dynamic(dark: 0xEBEBEB, light: 0x34382F)
    static let buttonPrimaryText = dynamic(dark: 0x151513, light: 0xFFFDF7)
    static let danger = dynamic(dark: 0xD5968A, light: 0xB4513F)
    /// Модель телефона в памяти: точка в чипе и кнопка питания.
    static let ready = dynamic(dark: 0x5FBF9A, light: 0x2F8F68)
    /// Луна и волна Selene — `--moon-light` и `--moon-wave` сайта.
    static let moon = dynamic(dark: 0xECE4D2, light: 0xD3A64F)
    static let wave = dynamic(dark: 0xD9B264, light: 0xB98A35)
    /// Точки сцены сжатия — `--gravity-1…4` сайта.
    static let gravity = [dynamic(dark: 0x519CED, light: 0x1F69C2), dynamic(dark: 0x4CB592, light: 0x157E63),
                          dynamic(dark: 0xE0795B, light: 0xB9522F), dynamic(dark: 0x9A93E6, light: 0x5B52C4)]
    /// Цвета кода по номерам `nativeHighlight.ts`: тёмные — github-dark-dimmed, светлые — `theme.css` сайта.
    static let code = [ink, dynamic(dark: 0xF47067, light: 0xCF222E), dynamic(dark: 0xDCBDFB, light: 0x8250DF),
                       dynamic(dark: 0x6CB6FF, light: 0x0550AE), dynamic(dark: 0x96D0FF, light: 0x0A3069),
                       dynamic(dark: 0xF69D50, light: 0x953800), dynamic(dark: 0x7D8A97, light: 0x626A73),
                       dynamic(dark: 0x8DDB8C, light: 0x116329), dynamic(dark: 0xF47067, light: 0x0550AE),
                       dynamic(dark: 0xF47067, light: 0x0A3069), dynamic(dark: 0x6CB6FF, light: 0x116329),
                       dynamic(dark: 0x6CB6FF, light: 0x953800), dynamic(dark: 0xEAC55F, light: 0x953800),
                       dynamic(dark: 0xEDEDED, light: 0x116329), dynamic(dark: 0xB4F1B4, light: 0x116329),
                       dynamic(dark: 0xFFD8D3, light: 0xCF222E)]
    /// Метка «API» у модели по ключу — `--theme-text-amber` сайта.
    static let amber = dynamic(dark: 0xD9A94F, light: 0x8A5A0B)
    /// Синий акцент, как в настройках iOS: переключатели, галочки выбора, выбранная плитка.
    static let accent = dynamic(dark: 0x4A8DF0, light: 0x2F6FDB)
    static var card: Color { Palette.shared.oled ? Color(hex: 0x101010) : cardBase }
    private static let cardBase = dynamic(dark: 0x1D1D1D, light: 0xFFFFFF)
    static var sheet: Color { Palette.shared.oled ? Color(hex: 0x000000) : sheetBase }
    private static let sheetBase = dynamic(dark: 0x181818, light: 0xF2F0EA)
    /// Пузырь вопроса в ленте.
    static var bubble: Color { Palette.shared.oled ? Color(hex: 0x101C26) : bubbleBase }
    private static let bubbleBase = dynamic(dark: 0x162029, light: 0xE8F1FA)
    static let send = Color(hex: 0xC6613F)
    static var capsule: Color { Palette.shared.oled ? Color(hex: 0x0C0C0C) : capsuleBase }
    private static let capsuleBase = dynamic(dark: 0x151515, light: 0xFFFDF8)
    static var capsuleOpen: Color { capsule }
    static var capsuleLine: Color { Palette.shared.oled ? Color(hex: 0x353535) : capsuleLineBase }
    private static let capsuleLineBase = dynamic(UIColor(hex: 0x303030), UIColor(hex: 0x514832, alpha: 0.13))
    static var capsuleControl: Color { Palette.shared.oled ? Color(hex: 0x252525) : capsuleControlBase }
    private static let capsuleControlBase = dynamic(UIColor(hex: 0x242424), UIColor(hex: 0x514832, alpha: 0.08))

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        dynamic(UIColor(hex: dark), UIColor(hex: light))
    }

    private static func dynamic(_ dark: UIColor, _ light: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? light : dark })
    }

    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.86)
    /// Появление и уход строк, карточек и заметок внутри экрана: без пружины и перелёта.
    static let appear = Animation.easeOut(duration: 0.22)
    /// Капсула ввода: из строки в карточку и обратно.
    static let morph = Animation.spring(response: 0.32, dampingFraction: 0.84)
    /// Капсула и приветствие при появлении/скрытии клавиатуры: без отскока и примерно за то же
    /// время, что системная клавиатура, иначе две разные кривые (клавиатура и капсула) дёргают логотип.
    static let keyboardMorph = Animation.spring(duration: 0.45, bounce: 0)

    /// Круглые кнопки шапок и шторок: у Claude стеклянный круг 44 pt, центр на 22 pt ниже
    /// безопасной зоны, поле 20 pt от края экрана (замер снимков 16.11.2026).
    static let headerButton: CGFloat = 44
    static let headerInset: CGFloat = 20
    /// Значки в круглых кнопках шапки: у Claude глиф ~18 pt.
    static let headerGlyph = IconSize.large
    /// Сколько шапка (ряд 44 pt от безопасной зоны) выступает ниже размытой полосы — на столько
    /// лента опускает своё первое содержимое, чтобы оно не начиналось под кнопками.
    /// С 17.11.2026 шапка стоит в safeAreaBar целиком (как капсула внизу), лента сама начинается под ней.
    static var headerOverhang: CGFloat { 0 }

    /// Затухание фона под плавающей шапкой: лента уходит под кнопки и под «остров».
    static func fade(_ color: Color, from edge: UnitPoint) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: color, location: 0),
            .init(color: color.opacity(0.96), location: 0.5),
            .init(color: color.opacity(0.72), location: 0.78),
            .init(color: color.opacity(0), location: 1),
        ], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
    }

    /// Засечки — только для логотипа и приветствия.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Тема приложения: выбирается в «Настройки → Внешний вид», хранится на телефоне.
enum Appearance: String, CaseIterable {
    case light, dark, oled, system

    static let key = "appearance"

    var title: String {
        switch self {
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        case .oled: return "OLED"
        case .system: return "Системная"
        }
    }

    var style: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark, .oled: return .dark
        case .system: return .unspecified
        }
    }

    static var saved: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .dark
    }

    /// Тема всего окна — вместе с ним и все шторки поверх.
    @MainActor
    func apply() {
        Palette.shared.oled = self == .oled
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

enum Haptics {
    static let key = "haptics"
    /// «Настройки → Отклик при ответе».
    static let streamKey = "haptics_stream"

    /// «Настройки → Тактильный отклик».
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// Сохранённый выключатель «Отклик при ответе» (по умолчанию включён, как в ChatGPT).
    static var streamSetting: Bool {
        UserDefaults.standard.object(forKey: streamKey) as? Bool ?? true
    }

    /// Генераторы живут всё время работы приложения и после каждого отклика готовятся к следующему (`prepare`):
    /// новый генератор на каждое касание отзывался с задержкой (аудит 20.11.2026). Зовутся, как и прежде,
    /// с главного потока (кнопки, жесты, `AppModel`).
    private static let impact = UIImpactFeedbackGenerator(style: .light)
    private static let notice = UINotificationFeedbackGenerator()
    private static let picker = UISelectionFeedbackGenerator()
    /// Мягкие толчки вывода ответа.
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static var lastStream = Date.distantPast

    /// Толчок, пока на экране появляется текст ответа (как в ChatGPT): мягкий и слабее нажатия кнопки, не чаще
    /// ~11 раз в секунду, только вместе с новыми словами. По правилам Apple отклик привязан к видимому изменению;
    /// в режиме энергосбережения не играет (ChatGPT так же выключает его при низком заряде).
    static func stream() {
        guard enabled, streamSetting, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let now = Date()
        guard now.timeIntervalSince(lastStream) >= 0.09 else { return }
        lastStream = now
        soft.impactOccurred(intensity: 0.55)
        soft.prepare()
    }

    private static var lastTap = -1.0

    /// `apart` — промолчать, если за это время толчок уже был.
    static func tap(apart: TimeInterval = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        guard enabled, apart == 0 || now - lastTap >= apart else { return }
        lastTap = now
        impact.impactOccurred()
        impact.prepare()
    }

    static func success() {
        guard enabled else { return }
        notice.notificationOccurred(.success)
        notice.prepare()
    }

    static func error() {
        guard enabled else { return }
        notice.notificationOccurred(.error)
        notice.prepare()
    }

    /// Лёгкий щелчок шага ползунка.
    static func selection() {
        guard enabled else { return }
        picker.selectionChanged()
        picker.prepare()
    }
}

/// Свайп от левого края возвращает назад и там, где вместо системной кнопки «Назад» — своя круглая.
/// Расширение действует на все навигационные контроллеры, в том числе системные (выбор фото, файлы),
/// поэтому жест разрешается только самому жесту «назад» и не во время перехода: свайп посреди анимации
/// перехода мог «заморозить» стек экранов (аудит 20.11.2026). Жест «назад» на всю ширину iOS 26 —
/// отдельный распознаватель, его этот делегат не трогает.
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === interactivePopGestureRecognizer else { return true }
        return viewControllers.count > 1 && transitionCoordinator == nil
    }
}

/// Размеры экрана, которые нужны раскладке: есть ли внизу полоса «домой». Приложение только в портретной
/// ориентации, поэтому безопасная зона окна постоянна; берётся у основного окна сцены (`keyWindow`), а не
/// у первого попавшегося (им могло оказаться служебное окно клавиатуры или системного листа).
enum Screen {
    @MainActor
    private static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.lazy.compactMap(\.keyWindow).first ?? scenes.first?.windows.first
    }

    /// Верхняя безопасная зона окна («остров» и строка состояния).
    @MainActor
    static var topInset: CGFloat { window?.safeAreaInsets.top ?? 0 }

    @MainActor
    static var bottomInset: CGFloat { window?.safeAreaInsets.bottom ?? 0 }
}

enum Keyboard {
    static func hide() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Поле, в котором сейчас курсор (первый ответчик UIKit).
    @MainActor
    fileprivate static weak var focused: UIResponder?

    /// В каком-то поле стоит курсор — открыта клавиатура (или ввод идёт с внешней).
    @MainActor
    static var isEditing: Bool {
        focused = nil
        UIApplication.shared.sendAction(#selector(UIResponder.llmchatRememberFocused), to: nil, from: nil, for: nil)
        defer { focused = nil }
        return focused is UITextInput
    }
}

/// В некоторых сочетаниях шторки и safeAreaBar iOS не передаёт клавиатуру нижней панели.
/// Добавляем только фактическое перекрытие. Если система уже подняла поле, отступ равен нулю.
struct KeyboardClearance: ViewModifier {
    let active: Bool
    @State private var bottom: CGFloat = 0
    @State private var keyboardTop: CGFloat?

    func body(content: Content) -> some View {
        let overlap = active ? max(0, bottom - (keyboardTop ?? bottom)) : 0
        content
            .padding(.bottom, overlap)
            .animation(Theme.keyboardMorph, value: overlap)
            // Измерение снаружи отступа. Смена его высоты не меняет нижнюю границу.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { event in
                guard let rect = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                keyboardTop = rect.minY
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardTop = nil
            }
    }
}

private extension UIResponder {
    /// Ответ первого ответчика на запрос клавиатуры.
    @objc func llmchatRememberFocused() {
        Keyboard.focused = self
    }
}

/// Значок меню, как у Claude: длинная линия и короткая (замер 26.12.2026).
struct MenuGlyph: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Capsule().frame(width: 18, height: 1.75)
            Capsule().frame(width: 11, height: 1.75)
        }
    }
}

/// Призрак «Инкогнито», как у Claude: купол с волнистым низом и двумя глазами.
/// В SF Symbols призрака нет — рисуем сами. `filled` — залитый (приветствие), иначе контур (кнопка).
struct GhostGlyph: View {
    var filled = false
    var lineWidth: CGFloat = 1.6

    var body: some View {
        GeometryReader { geo in
            let rect = CGRect(origin: .zero, size: geo.size)
            ZStack {
                if filled {
                    GhostShape().fill(style: FillStyle(eoFill: true))
                } else {
                    GhostShape(eyes: false).stroke(style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
                    GhostEyes().fill()
                }
            }
            .frame(width: rect.width, height: rect.height)
        }
        .accessibilityHidden(true)
    }

    private struct GhostShape: Shape {
        var eyes = true

        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height
            var path = Path()
            let top = rect.minY
            let dome = w / 2
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + h))
            path.addLine(to: CGPoint(x: rect.minX, y: top + dome))
            path.addArc(center: CGPoint(x: rect.midX, y: top + dome), radius: dome,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h))
            // Волнистый низ: три «языка» справа налево.
            let bottom = rect.minY + h, rise = h * 0.13
            for index in 0..<3 {
                let right = rect.maxX - CGFloat(index) * w / 3
                let left = right - w / 3
                path.addQuadCurve(to: CGPoint(x: (left + right) / 2, y: bottom - rise),
                                  control: CGPoint(x: right - w / 12, y: bottom - rise))
                path.addQuadCurve(to: CGPoint(x: left, y: bottom),
                                  control: CGPoint(x: left + w / 12, y: bottom - rise))
            }
            path.closeSubpath()
            if eyes { path.addPath(GhostEyes().path(in: rect)) }
            return path
        }
    }

    private struct GhostEyes: Shape {
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height
            let size = CGSize(width: w * 0.15, height: h * 0.2)
            var path = Path()
            for x in [0.34, 0.66] {
                path.addEllipse(in: CGRect(x: rect.minX + w * x - size.width / 2, y: rect.minY + h * 0.36,
                                           width: size.width, height: size.height))
            }
            return path
        }
    }
}

/// Круглая кнопка-иконка в шапке, как у Claude: стеклянный круг 44 pt со значком ~18 pt.
/// `active` — включённый режим (инкогнито): светлый круг с тёмным значком, как у Claude.
struct CircleIconButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            action()
        } label: {
            Group {
                if symbol == "line.3.horizontal" {
                    MenuGlyph()
                } else {
                    LineIcon(symbol, size: symbol == "xmark" || symbol == "chevron.left" ? Theme.headerGlyph - 1 : Theme.headerGlyph)
                }
            }
                .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.ink.opacity(0.92))
                .frame(width: Theme.headerButton, height: Theme.headerButton)
                .glassChrome(Circle(), tint: active ? Theme.buttonPrimary : nil)
                .contentShape(Circle())
        }
        .glassPressStyle()
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

extension View {
    /// Подложка кнопок шапки, как у Claude на iOS 26: системное «жидкое стекло», которое
    /// откликается на нажатие (растягивается и подсвечивается). На iOS 17–18 — прежний круг с каймой.
    /// `tint` — главная кнопка («Новая сессия»): стекло, окрашенное в цвет кнопки.
    @ViewBuilder
    func glassChrome<S: InsettableShape>(_ shape: S, tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            self.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else if let tint {
            self.background(tint, in: shape)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        } else {
            self.background(Theme.surface, in: shape)
                .overlay(shape.strokeBorder(Theme.line))
        }
    }

    /// Нажатие стеклянной кнопки показывает само стекло; на старых iOS — прежнее сжатие.
    @ViewBuilder
    func glassPressStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.plain)
        } else {
            self.buttonStyle(PressScaleStyle())
        }
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// Зона нажатия шире видимой на `amount` с указанных сторон: вид и место в раскладке прежние, а в кнопку
    /// легче попасть пальцем (не меньше 44 pt). Ставится внутри метки кнопки, после её размера и фона.
    func hitPadding(_ edges: Edge.Set, _ amount: CGFloat) -> some View {
        padding(edges, amount)
            .contentShape(Rectangle())
            .padding(edges, -amount)
    }

    /// То же со всех сторон.
    func hitPadding(_ amount: CGFloat) -> some View {
        hitPadding(.all, amount)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    /// Отдельный вид: `isEnabled` из окружения надёжно читается только внутри View.
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: TextSize.body, weight: .semibold))
                .foregroundStyle(Theme.buttonPrimaryText)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Theme.buttonPrimary, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// Поле формы с подписью сверху.
struct LabeledField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: TextSize.caption, weight: .medium))
                .foregroundStyle(Theme.muted)
            content
                .font(.system(size: TextSize.body))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        }
    }
}


extension View {
    /// Плавающая панель со штатным постепенным размытием прокручиваемого содержимого.
    /// safeAreaBar связывает эффект с самой прокруткой: отдельного Material поверх неё нет.
    /// Как и safeAreaInset, панель учитывает клавиатуру; контейнеры и .keyboard не игнорируем.
    @ViewBuilder
    func softEdgeBar<Bar: View>(edge: VerticalEdge, tint: Color, hasScrollContent: Bool = true,
                               @ViewBuilder content: () -> Bar) -> some View {
        // Верх — так же, как низ под капсулой (замечание пользователя 17.11.2026: «верх чата и шторки —
        // блюр, как сейчас внизу»): шапка целиком в safeAreaBar, системное размытие края прокрутки на всю
        // её высоту. Прежняя схема (полоса 10 pt + шапка отдельным слоем + своё прогрессивное размытие
        // с затемнением, `VariableBlur.swift` — удалён 20.11.2026) давала светлую муть вместо размытия.
        if #available(iOS 26.0, *), hasScrollContent {
            self.safeAreaBar(edge: edge, spacing: 0, content: content)
                .scrollEdgeEffectStyle(.soft, for: edge == .top ? .top : .bottom)
        } else {
            // На iOS 17–18 нет scroll edge effect. Затухание в цвет текущего фона,
            // без Material и доступа к недокументированным слоям UIVisualEffectView.
            self.safeAreaInset(edge: edge, spacing: 0) {
                content()
                    .background(alignment: edge == .top ? .top : .bottom) {
                        if hasScrollContent {
                            Theme.fade(tint, from: edge == .top ? .top : .bottom)
                                .ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
    }
}
