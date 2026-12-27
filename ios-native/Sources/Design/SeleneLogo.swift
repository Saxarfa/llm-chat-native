import SwiftUI

/// Логотип: знак и имя засечками.
struct Wordmark: View {
    var size: CGFloat = 24
    /// Появление «Восход» (приветствие нового чата): при смене false → true проводится волна,
    /// из-за неё встаёт луна, следом проступает имя. По умолчанию логотип стоит сразу.
    var shown = true

    var body: some View {
        HStack(spacing: size * 0.34) {
            SeleneMark(size: size * 1.16, shown: shown)
            Text("Selene")
                .font(Theme.display(size))
                .tracking(size * -0.01)
                .foregroundStyle(Theme.ink)
                .opacity(shown ? 1 : 0)
                .offset(x: shown ? 0 : size * -0.3)
                .animation(.spring(response: 0.5, dampingFraction: 0.9).delay(0.3), value: shown)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Selene")
    }
}

/// Цикл фаз Selene. После ответа светлая часть дорастает до полной луны.
struct MoonIndicator: View {
    var size: CGFloat = 24
    var active = true
    static let collapse: Double = 0.32
    @Environment(\.motionLayer) private var layer

    var body: some View {
        MoonDisc(active: active, paused: layer.paused, moon: Theme.moon, sea: Theme.canvas)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Фазы ведёт Core Animation, а не перерисовка вида: та 60 раз в секунду занимала главный поток вместе со всем, что стоит
/// под луной, и открытая шторка «Агента» теряла кадры, пока сессия работает (0.27.4, 0.27.5).
private struct MoonDisc: UIViewRepresentable {
    let active: Bool
    let paused: Bool
    let moon: Color
    let sea: Color
    @Environment(\.colorScheme) private var colors

    func makeUIView(context: Context) -> MoonView {
        let view = MoonView(frame: .zero)
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: MoonView, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: colors == .dark ? .dark : .light)
        view.paint(moon: UIColor(moon).resolvedColor(with: traits), sea: UIColor(sea).resolvedColor(with: traits))
        view.show(active: active, paused: paused)
    }
}

final class MoonView: UIView {
    private static let period = 3.6
    /// Та же сетка морей, что у TodayMoon на сайте: центр и радиус в поле 100×100.
    private static let map: [(x: CGFloat, y: CGFloat, r: CGFloat)] = [(36, 33, 14), (62, 60, 10), (34, 68, 7), (68, 28, 6)]

    private let disc = CALayer()
    private let lit = CAShapeLayer()
    private let seas = MoonView.map.map { _ in CALayer() }
    private var active = true
    private var paused = true
    private var side: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        disc.masksToBounds = true
        disc.addSublayer(lit)
        for sea in seas { disc.addSublayer(sea) }
        layer.addSublayer(disc)
        // Анимации слоёв iOS может снять, пока приложение свёрнуто.
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func paint(moon: UIColor, sea: UIColor) {
        still {
            disc.backgroundColor = moon.withAlphaComponent(0.24).cgColor
            lit.fillColor = moon.cgColor
            for spot in seas { spot.backgroundColor = sea.withAlphaComponent(0.18).cgColor }
        }
    }

    func show(active: Bool, paused: Bool) {
        guard active != self.active || paused != self.paused else { return }
        let finished = self.active && !active && !paused
        self.active = active
        self.paused = paused
        turn(finishing: finished)
    }

    @objc private func wake() { turn() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { turn() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let next = min(bounds.width, bounds.height)
        guard next > 0, next != side else { return }
        side = next
        still {
            disc.frame = CGRect(x: 0, y: 0, width: next, height: next)
            disc.cornerRadius = next / 2
            lit.frame = disc.bounds
            for (spot, at) in zip(seas, Self.map) {
                let radius = at.r * next / 100
                spot.frame = CGRect(x: at.x * next / 100 - radius, y: at.y * next / 100 - radius, width: radius * 2, height: radius * 2)
                spot.cornerRadius = radius
            }
        }
        turn()
    }

    /// Фаза считается от часов: все луны на экране идут вместе, а созданная заново продолжает с того же места.
    private func turn(finishing: Bool = false) {
        guard side > 0, window != nil else { return }
        let clock = Date().timeIntervalSinceReferenceDate / Self.period
        let passed = clock - clock.rounded(.down)
        still {
            lit.removeAnimation(forKey: "phase")
            guard active else {
                lit.path = shape(at: 0.5, waxing: passed < 0.5)
                guard finishing else { return }
                let grow = CABasicAnimation(keyPath: "path")
                grow.fromValue = shape(at: passed, waxing: passed < 0.5)
                grow.toValue = lit.path
                grow.duration = MoonIndicator.collapse
                grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0.67, 0.67, 1)
                lit.add(grow, forKey: "phase")
                return
            }
            lit.path = shape(at: passed, waxing: passed < 0.5)
            guard !paused else { return }
            // Полнолуние стоит в списке дважды: там светлая часть меняет сторону.
            let steps = 24
            let waxing = (0...steps).map { Double($0) / Double(steps * 2) }
            let waning = waxing.map { $0 + 0.5 }
            let cycle = CAKeyframeAnimation(keyPath: "path")
            cycle.values = waxing.map { shape(at: $0, waxing: true) } + waning.map { shape(at: $0, waxing: false) }
            cycle.keyTimes = (waxing + waning).map { NSNumber(value: $0) }
            cycle.duration = Self.period
            cycle.beginTime = CACurrentMediaTime() - passed * Self.period
            cycle.repeatCount = .infinity
            cycle.isRemovedOnCompletion = false
            cycle.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            lit.add(cycle, forKey: "phase")
        }
    }

    /// Светлая часть в доле круга `part` (0 — новолуние, 0,5 — полная). Край тени — полуэллипс.
    private func shape(at part: Double, waxing: Bool) -> CGPath {
        let middle = side / 2, way: CGFloat = waxing ? 1 : -1
        let shade = CGFloat(cos(part * 2 * Double.pi))
        let path = CGMutablePath()
        path.move(to: CGPoint(x: middle, y: 0))
        let edge = middle + way * middle * 4 / 3, inner = middle + way * shade * middle * 4 / 3
        path.addCurve(to: CGPoint(x: middle, y: side), control1: CGPoint(x: edge, y: 0), control2: CGPoint(x: edge, y: side))
        path.addCurve(to: CGPoint(x: middle, y: 0), control1: CGPoint(x: inner, y: side), control2: CGPoint(x: inner, y: 0))
        path.closeSubpath()
        return path
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Знак Selene: луна над волной — тот же рисунок, что `SeleneMark` сайта и `tests/build_app_icons.py`.
struct SeleneMark: View {
    var size: CGFloat = 22
    var shown = true

    var body: some View {
        let unit = size / SeleneSea.side
        ZStack {
            Circle()
                .fill(Theme.moon)
                .frame(width: 41 * unit, height: 41 * unit)
                .position(x: 38 * unit, y: 24.5 * unit)
                // На 64 единицы ниже луна целиком под волной.
                .offset(y: shown ? 0 : 64 * unit)
                .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.75).delay(0.15), value: shown)
                .clipShape(SeleneSea(sky: true))
            SeleneSea()
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(Theme.wave, style: StrokeStyle(lineWidth: 8 * unit, lineCap: .round))
                .animation(.easeOut(duration: 0.45), value: shown)
        }
        .frame(width: size, height: size)
    }
}

/// Волна знака: один гребень и одна впадина. `sky` — всё, что выше неё: там видна луна.
/// Координаты — из рисунка сайта: поле 100×100, видимая часть с 12 до 88.
private struct SeleneSea: Shape {
    static let side: CGFloat = 76
    var sky = false

    func path(in rect: CGRect) -> Path {
        let unit = rect.width / Self.side
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 12) * unit, y: rect.minY + (y - 12) * unit)
        }
        var path = Path()
        path.move(to: point(21, 72.5))
        path.addQuadCurve(to: point(50, 72.5), control: point(35.5, 56))
        path.addQuadCurve(to: point(79, 72.5), control: point(64.5, 89))
        if sky {
            path.addLine(to: point(88, 12))
            path.addLine(to: point(12, 12))
            path.closeSubpath()
        }
        return path
    }
}
