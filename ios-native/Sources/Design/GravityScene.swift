import SwiftUI

/// Сжатие контекста: точки — переписка — кружат вокруг луны и втягиваются в неё, конец виден по вспышке.
/// Та же сцена, что `gravityScene.ts` на сайте: числа брать оттуда. Движение ведёт Core Animation, а не перерисовка вида:
/// сжатие идёт долго, и всё это время лента под ним должна листаться ровно.
struct GravityScene: UIViewRepresentable {
    enum Phase { case running, finishing, scattered }

    static let height: CGFloat = 156
    /// Секунды от конца сжатия: точки втянулись, вспышка, луна снова спокойна.
    static let pull = 0.95, flash = 0.7, rest = 1.7

    let phase: Phase
    /// Сцена проявляется; продолжение уже показанной — нет.
    var appears = true
    @Environment(\.colorScheme) private var colors

    func makeUIView(context: Context) -> GravityView {
        let view = GravityView(appears: appears)
        view.accessibilityElementsHidden = true
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: GravityView, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: colors == .dark ? .dark : .light)
        view.paint(tones: Theme.gravity.map { UIColor($0).resolvedColor(with: traits) }, moon: UIColor(Theme.moon).resolvedColor(with: traits))
        view.show(phase)
    }
}

final class GravityView: UIView {
    private struct Dot {
        let angle, reach, offset, size: Double
        let tone: Int
    }

    private static let count = 170
    /// Путь точки к луне длится 1 / 0,16 с.
    private static let period = 1 / 0.16
    private static let moonRadius: CGFloat = 13

    /// Точки у всех сцен одни и те же, а место считается от часов: сцена, созданная заново, продолжает прежнюю.
    private static let dots: [Dot] = (0..<count).map { index in
        func chance(_ salt: Double) -> Double {
            let value = sin(Double(index + 1) * 12.9898 + salt * 78.233) * 43_758.5453
            return value - value.rounded(.down)
        }
        return Dot(angle: chance(1) * 2 * Double.pi, reach: 0.3 + chance(2) * 0.7, offset: chance(3), size: 1 + chance(4) * 1.3,
                   tone: Int(chance(5) * 4) % 4)
    }

    private let field = CALayer()
    private let points = GravityView.dots.map { _ in CALayer() }
    private let moon = CALayer()
    private let ring = CAShapeLayer()
    private let appears: Bool
    private var phase = GravityScene.Phase.running
    private var built = CGSize.zero
    private var born = false

    init(appears: Bool) {
        self.appears = appears
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        still {
            for (point, dot) in zip(points, Self.dots) {
                point.bounds = CGRect(x: 0, y: 0, width: dot.size * 2, height: dot.size * 2)
                point.cornerRadius = dot.size
                point.opacity = 0
                field.addSublayer(point)
            }
            let side = Self.moonRadius * 2
            moon.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            moon.cornerRadius = Self.moonRadius
            moon.shadowOffset = .zero
            moon.shadowRadius = 5
            moon.shadowOpacity = 1
            moon.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: side, height: side), transform: nil)
            ring.fillColor = nil
            ring.lineWidth = 1.5
            ring.opacity = 0
            layer.addSublayer(field)
            layer.addSublayer(ring)
            layer.addSublayer(moon)
        }
        // Анимации слоёв iOS может снять, пока приложение свёрнуто.
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func paint(tones: [UIColor], moon color: UIColor) {
        still {
            for (point, dot) in zip(points, Self.dots) where tones.indices.contains(dot.tone) { point.backgroundColor = tones[dot.tone].cgColor }
            moon.backgroundColor = color.cgColor
            moon.shadowColor = color.cgColor
            ring.strokeColor = color.cgColor
        }
    }

    func show(_ next: GravityScene.Phase) {
        guard next != phase else { return }
        phase = next
        play()
    }

    @objc private func wake() { if phase == .running { play() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { play() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != built else { return }
        built = bounds.size
        still {
            field.frame = bounds
            moon.position = CGPoint(x: bounds.midX, y: bounds.midY)
            ring.frame = bounds
        }
        play()
    }

    private func play() {
        guard window != nil, built.width > 0 else { return }
        still {
            switch phase {
            case .running: fall()
            case .finishing: finish()
            case .scattered: scatter()
            }
        }
        born = true
    }

    // MARK: - Движение

    private var wide: CGFloat { min(built.width / 2 - 6, 250) }
    private var tall: CGFloat { built.height / 2 - 8 }

    /// Место точки и её непрозрачность. `falling` 0…1 — путь к луне, `pull` 0…1 — втягивание в конце.
    private func place(_ dot: Dot, falling: Double, pull: Double) -> (point: CGPoint, alpha: Double) {
        let radius = dot.reach * (1 - falling * falling) * (1 - pull)
        let angle = dot.angle + falling * Self.period * 0.35 + falling * falling * 4 + pull * 3
        let point = CGPoint(x: built.width / 2 + CGFloat(cos(angle) * radius) * wide, y: built.height / 2 + CGFloat(sin(angle) * radius) * tall)
        return (point, min(1, falling * 8) * 0.85 * min(1, radius / 0.09) * (1 - pull))
    }

    private func falling(_ dot: Dot, at clock: Double) -> Double { Self.part(clock / Self.period + dot.offset) }

    private func fall() {
        let clock = Date().timeIntervalSinceReferenceDate, now = CACurrentMediaTime()
        let steps = 32
        for (point, dot) in zip(points, Self.dots) {
            let path = (0...steps).map { place(dot, falling: Double($0) / Double(steps), pull: 0) }
            let start = now - falling(dot, at: clock) * Self.period
            loop("position", path.map(\.point), on: point, period: Self.period, start: start)
            loop("opacity", path.map(\.alpha), on: point, period: Self.period, start: start)
        }
        // Луна дышит: 0,8 pt при радиусе 13.
        let breath = 2 * Double.pi / 3
        let sizes: [Double] = (0...16).map { 1 + 0.8 / 13 * sin(Double($0) * Double.pi / 8) }
        loop("transform.scale", sizes, on: moon, period: breath, start: now - Self.part(clock / breath) * breath)
        guard appears, !born else { return }
        for part in [field, moon] { once("appear", "opacity", [0, 1], on: part, duration: 0.6, start: now, eased: true) }
    }

    private func finish() {
        let clock = Date().timeIntervalSinceReferenceDate, now = CACurrentMediaTime()
        let steps = 24
        for (point, dot) in zip(points, Self.dots) {
            let path = (0...steps).map { step -> (point: CGPoint, alpha: Double) in
                let part = Double(step) / Double(steps)
                return place(dot, falling: falling(dot, at: clock + part * GravityScene.pull), pull: part * part * (3 - 2 * part))
            }
            // Те же ключи, что у падения: оно уходит в том же кадре. Дальше точки прозрачны.
            once("position", "position", path.map(\.point), on: point, duration: GravityScene.pull, start: now)
            once("opacity", "opacity", path.map(\.alpha), on: point, duration: GravityScene.pull, start: now)
        }
        moon.removeAnimation(forKey: "transform.scale")
        let start = now + GravityScene.flash, length = GravityScene.rest - GravityScene.flash - 0.2
        let light: [Double] = (0...16).map { sin(Double($0) / 16 * Double.pi) }
        once("flash", "transform.scale", light.map { 1 + 5 / 13 * $0 }, on: moon, duration: length, start: start)
        once("light", "shadowRadius", light.map { 5 + 13 * $0 }, on: moon, duration: length, start: start)
        once("ring", "path", [oval(14, 14), oval(14 + wide * 0.6, tall)], on: ring, duration: length, start: start)
        once("fade", "opacity", [1.0, 0.0], on: ring, duration: length, start: start)
    }

    /// Сжать не вышло: точки расходятся и гаснут.
    private func scatter() {
        let now = CACurrentMediaTime()
        for part in [field, moon] {
            part.opacity = 0
            once("appear", "opacity", [1.0, 0.0], on: part, duration: 0.35, start: now, eased: true)
        }
        once("spread", "transform.scale.x", [1.0, 1.3], on: field, duration: 0.35, start: now, eased: true)
    }

    private func oval(_ x: CGFloat, _ y: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: built.width / 2 - x, y: built.height / 2 - y, width: x * 2, height: y * 2), transform: nil)
    }

    private func loop(_ path: String, _ values: [Any], on layer: CALayer, period: Double, start: CFTimeInterval) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.duration = period
        animation.beginTime = start
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        layer.add(animation, forKey: path)
    }

    private func once(_ key: String, _ path: String, _ values: [Any], on layer: CALayer, duration: Double, start: CFTimeInterval, eased: Bool = false) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.duration = duration
        animation.beginTime = start
        if eased { animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0, 0.67, 1) }
        layer.add(animation, forKey: key)
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Дробная часть.
    private static func part(_ value: Double) -> Double { value - value.rounded(.down) }
}
