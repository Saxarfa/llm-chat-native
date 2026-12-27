import SwiftUI

/// Снег живёт только на экране приветствия. Слой сугроба двигается вместе с полем ввода.
struct ComposerSnow: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            var cap = Path()
            context.translateBy(x: 0, y: 8)
            cap.move(to: CGPoint(x: 2, y: 13))
            cap.addQuadCurve(to: CGPoint(x: 27, y: -5), control: CGPoint(x: 8, y: -5))
            cap.addCurve(to: CGPoint(x: w - 27, y: -6),
                         control1: CGPoint(x: w * 0.36, y: -4),
                         control2: CGPoint(x: w * 0.64, y: -8))
            cap.addQuadCurve(to: CGPoint(x: w - 2, y: 13), control: CGPoint(x: w - 8, y: -7))
            cap.addQuadCurve(to: CGPoint(x: w - 28, y: 1), control: CGPoint(x: w - 12, y: 1))
            cap.addLine(to: CGPoint(x: 28, y: 1))
            cap.addQuadCurve(to: CGPoint(x: 2, y: 13), control: CGPoint(x: 12, y: 1))
            context.fill(cap, with: .color(.white.opacity(0.86)))
        }
        .frame(height: 24)
        .offset(y: -8)
        .accessibilityHidden(true)
    }
}

/// Падающий снег. Хлопья ведёт Core Animation, а не перерисовка вида: шторка, клавиатура и загрузка сессии его не
/// останавливают. Прежний `Canvas` на это время вставал на паузу, а потом хлопья перескакивали на другие места.
struct FallingSnow: UIViewRepresentable {
    @Environment(\.colorScheme) private var colors

    func makeUIView(context: Context) -> SnowView {
        let view = SnowView(frame: .zero)
        view.accessibilityElementsHidden = true
        view.color = colors == .dark ? .white : .gray
        return view
    }

    func updateUIView(_ view: SnowView, context: Context) {
        view.color = colors == .dark ? .white : .gray
    }
}

final class SnowView: UIView {
    /// Хлопья — слой размером с экран: клавиатура сжимает сам вид, но не их путь.
    private let sky = CALayer()
    private var built = CGSize.zero

    var color: UIColor = .white {
        didSet {
            guard color != oldValue else { return }
            still { for flake in sky.sublayers ?? [] { flake.backgroundColor = color.cgColor } }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        sky.masksToBounds = true
        layer.addSublayer(sky)
        // Анимации слоёв iOS может снять, пока приложение свёрнуто.
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func wake() { fall() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        built = .zero
        fit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
    }

    private func fit() {
        guard let size = window?.bounds.size, size.width > 0, size != built else { return }
        built = size
        fall()
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Место каждого хлопка считается от часов: вид создали заново (сменили раздел и вернулись) — снег идёт дальше,
    /// а не начинается сверху.
    private func fall() {
        guard built.width > 0, window != nil else { return }
        let clock = Date().timeIntervalSinceReferenceDate, now = CACurrentMediaTime()
        // Качание: полный круг синуса за 2π/0,82 с.
        let swing = 2 * Double.pi / 0.82
        let waves: [Double] = (0...24).map { step in
            let angle = Double(step) * Double.pi / 12
            return 11 * sin(angle)
        }
        still {
            sky.frame = CGRect(origin: .zero, size: built)
            sky.sublayers?.forEach { $0.removeFromSuperlayer() }
            for index in 0..<42 {
                let seed = Double(index), period = 13 + Double(index % 11)
                let radius = 0.6 + Double(index % 5) * 0.17
                let place = CGFloat(Self.part(seed * 0.383)) * built.width
                let flake = CALayer()
                flake.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 1.6)
                flake.cornerRadius = radius * 0.8
                flake.backgroundColor = color.cgColor
                flake.opacity = 0
                flake.position = CGPoint(x: place, y: -5)
                sky.addSublayer(flake)

                let passed = Self.part(clock / period + seed * 0.617)
                let start = now - passed * period
                let drop = CABasicAnimation(keyPath: "position.y")
                drop.fromValue = -5
                drop.toValue = built.height + 5
                let glow = CAKeyframeAnimation(keyPath: "opacity")
                let bright = 0.32 + 0.08 * Double(index % 5)
                glow.values = [0, bright, bright, 0]
                glow.keyTimes = [0, 0.083, 0.917, 1]
                run(drop, "drop", on: flake, period: period, start: start)
                run(glow, "glow", on: flake, period: period, start: start)

                let turned = Self.part(clock / swing + seed / (2 * Double.pi))
                let sway = CAKeyframeAnimation(keyPath: "transform.translation.x")
                sway.values = waves
                run(sway, "sway", on: flake, period: swing, start: now - turned * swing)
            }
        }
    }

    private func run(_ animation: CAAnimation, _ key: String, on layer: CALayer, period: Double, start: CFTimeInterval) {
        animation.duration = period
        animation.beginTime = start
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        layer.add(animation, forKey: key)
    }

    /// Дробная часть.
    private static func part(_ value: Double) -> Double { value - value.rounded(.down) }
}
