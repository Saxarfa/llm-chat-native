import SwiftUI

/// Живой фон генерации: тёплые мягкие пятна медленно плывут, как картинка в проявителе.
/// Стоит, пока плитка за краем прокрутки (iOS 18+) или в закрытой шторке.
/// Каждое пятно — радиальный градиент с тем же мягким краем, что давал прежний круг под фильтром размытия:
/// фильтр радиусом ~54 pt пересчитывался на каждом кадре и был самым тяжёлым эффектом приложения (аудит 20.11.2026).
struct GenerationAura: View {
    @Environment(\.motionLayer) private var layer
    @State private var offscreen = false

    var body: some View {
        AuraSpots(paused: layer.paused || offscreen)
            .modifier(OffscreenPause(offscreen: $offscreen))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct AuraSpots: UIViewRepresentable {
    let paused: Bool

    func makeUIView(context: Context) -> AuraView { AuraView(frame: .zero) }
    func updateUIView(_ view: AuraView, context: Context) { view.show(paused: paused) }
}

/// Пятна ведёт Core Animation: рисование тридцать раз в секунду занимало главный поток ровно тогда, когда в ленте растёт ответ.
final class AuraView: UIView {
    private static let colors: [(hex: UInt32, alpha: CGFloat)] = [
        (0xC6613F, 0.5),   // коралл кнопки «Отправить»
        (0xD9A35C, 0.38),  // янтарь
        (0x8C7BD9, 0.26),  // лаванда
    ]
    /// На столько секунд вперёд расписан путь, дальше он идёт обратно: повтор без скачка.
    private static let span = 60.0

    private let spots = AuraView.colors.map { _ in CAGradientLayer() }
    private var paused = true
    private var built = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        for (spot, tone) in zip(spots, Self.colors) {
            let color = UIColor(red: CGFloat(tone.hex >> 16 & 0xFF) / 255, green: CGFloat(tone.hex >> 8 & 0xFF) / 255,
                                blue: CGFloat(tone.hex & 0xFF) / 255, alpha: 1)
            spot.type = .radial
            spot.startPoint = CGPoint(x: 0.5, y: 0.5)
            spot.endPoint = CGPoint(x: 1, y: 1)
            // Край размытого круга: полная сила до `радиус − размытие`, половина на самом радиусе, ноль на краю слоя.
            spot.colors = [1, 1, 0.85, 0.5, 0.15, 0].map { color.withAlphaComponent(tone.alpha * $0).cgColor }
            spot.locations = [0, 0.385, 0.538, 0.692, 0.846, 1]
            layer.addSublayer(spot)
        }
        // Анимации слоёв iOS может снять, пока приложение свёрнуто.
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func show(paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        flow()
    }

    @objc private func wake() { flow() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { flow() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != built else { return }
        built = bounds.size
        flow()
    }

    /// Место пятна — от часов: фон, построенный заново, продолжает оттуда же, где был. Путь у всех один, минута вперёд и
    /// минута обратно: начатый с показа, он через минуту расходился с часами, и под открытой шторкой пятна прыгали.
    private func flow() {
        guard built.width > 0, window != nil else { return }
        let turn = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2 * Self.span)
        let now = turn > Self.span ? 2 * Self.span - turn : turn, side = min(built.width, built.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, spot) in spots.enumerated() {
            let outer = side * 0.52
            spot.bounds = CGRect(x: 0, y: 0, width: outer * 2, height: outer * 2)
            spot.position = place(index, at: now)
            spot.setAffineTransform(CGAffineTransform(scaleX: grow(index, at: now), y: grow(index, at: now)))
            spot.removeAllAnimations()
            guard !paused else { continue }
            let steps = 240
            let times = (0...steps).map { Self.span * Double($0) / Double(steps) }
            run("position", times.map { NSValue(cgPoint: place(index, at: $0)) }, from: turn, on: spot)
            run("transform.scale", times.map { NSNumber(value: Double(grow(index, at: $0))) }, from: turn, on: spot)
        }
        CATransaction.commit()
    }

    private func run(_ path: String, _ values: [Any], from turn: Double, on spot: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.duration = Self.span
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.beginTime = CACurrentMediaTime() - turn
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        spot.add(animation, forKey: path)
    }

    private func phase(_ index: Int, _ time: Double) -> Double { time * (0.32 + Double(index) * 0.11) + Double(index) * 2.1 }

    private func place(_ index: Int, at time: Double) -> CGPoint {
        let phase = phase(index, time)
        return CGPoint(x: built.width * (0.5 + 0.3 * cos(phase)), y: built.height * (0.5 + 0.26 * sin(phase * 1.27)))
    }

    /// Радиус пятна вместе с мягким краем дышит: 0,45…0,59 стороны.
    private func grow(_ index: Int, at time: Double) -> CGFloat { (0.52 + 0.07 * sin(phase(index, time) * 0.8)) / 0.52 }
}

/// Плитка ушла за край прокрутки — живой фон стоит (iOS 18+; на iOS 17 видимость не отслеживается).
private struct OffscreenPause: ViewModifier {
    @Binding var offscreen: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible in offscreen = !visible }
        } else {
            content
        }
    }
}

/// Плитка арта, который ещё создаётся в чате: живой фон и — только у
/// генерации в ComfyUI, где ход известен, — процент готовности. Подписи хода работы нет
/// (убрана по просьбе пользователя 18.11.2026).
/// Готовая доля «проявляется» снизу вверх тёплой полосой со светящимся краем; число процентов
/// меняется плавно. Пока процент неизвестен, на живом фоне виден Луна.
struct GenerationTile: View {
    let ratio: CGFloat
    /// 0…1 — доля готовности; `nil` — неизвестна.
    let progress: Double?
    let status: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
        ZStack {
            Theme.surface
            GenerationAura()
                .opacity(0.9)
            if let progress {
                developed(progress)
            }
            // Подписи хода работы на плитке нет (просьба пользователя 18.11.2026): только живой фон
            // и процент, где он известен. `status` остаётся для диктора и тестов.
            if let progress {
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: TextSize.title, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .contentTransition(.numericText(value: progress))
            } else {
                // Процента нет: Луна показывает, что работа идёт, а не зависла.
                MoonIndicator(size: 30)
            }
            if let progress {
                bar(progress)
            }
        }
        .animation(.easeOut(duration: 0.6), value: progress)
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.map { "\(status) \(Int(($0 * 100).rounded()))%" } ?? status)
        .accessibilityIdentifier("generation.tile")
    }

    /// Готовая доля — тёплая полоса снизу; по её краю — тонкое свечение.
    private func developed(_ progress: Double) -> some View {
        GeometryReader { geo in
            let share = min(max(progress, 0), 1)
            // Растёт масштабом и сдвигом: новая высота на каждом кадре раскладывала бы плитку заново.
            ZStack(alignment: .top) {
                LinearGradient(colors: [Theme.send.opacity(0.16), Theme.send.opacity(0.05)],
                               startPoint: .bottom, endPoint: .top)
                    .scaleEffect(x: 1, y: share, anchor: .bottom)
                LinearGradient(colors: [Theme.send.opacity(0.55), Theme.send.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
                    .offset(y: geo.size.height * (1 - share))
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func bar(_ progress: Double) -> some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink.opacity(0.12))
                    Capsule().fill(Theme.ink.opacity(0.8))
                        .offset(x: min(0, max(4, geo.size.width * min(max(progress, 0), 1)) - geo.size.width))
                }
                .clipShape(Capsule())
            }
            .frame(height: 3)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
    }
}
