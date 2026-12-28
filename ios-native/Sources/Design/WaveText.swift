import CoreText
import SwiftUI
import UIKit

/// Слово с волной по буквам: каждая буква по очереди светлеет и чуть приподнимается.
/// Интервалы между буквами те же, что у обычного текста, и ширина слова не меняется.
///
/// Это вид всех статусов работы в приложении (решение пользователя 18.11.2026: «все статусы — как
/// строка размышлений»): Луна + слово с волной. Размер и цвет — у каждого места свои.
struct WaveText: View {
    let text: String
    var size: CGFloat = 15
    var color: Color = Theme.muted
    /// Волну не видно (закрытая шторка) — буквы стоят.
    @Environment(\.motionLayer) private var layer

    var body: some View {
        WaveLine(text: text, size: size, color: color, paused: layer.paused)
            .fixedSize()
            .alignmentGuide(.firstTextBaseline) { _ in WaveView.baseline(size) }
            .alignmentGuide(.lastTextBaseline) { _ in WaveView.baseline(size) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// Точка идущего шага размышлений: «дышит», пока шаг пишется.
struct PulseDot: View {
    @Environment(\.motionLayer) private var layer

    var body: some View {
        PulseCircle(color: Theme.muted, paused: layer.paused)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// Волну ведёт Core Animation, как фазы луны (`MoonView`): прежде `TimelineView` 30 раз в секунду занимал главный поток
/// перерисовкой слова у каждого идущего статуса, в том числе посреди шторки, прокрутки и вывода ответа.
private struct WaveLine: UIViewRepresentable {
    let text: String
    let size: CGFloat
    let color: Color
    let paused: Bool
    @Environment(\.colorScheme) private var colors

    func makeUIView(context: Context) -> WaveView { WaveView(frame: .zero) }

    func updateUIView(_ view: WaveView, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: colors == .dark ? .dark : .light)
        view.show(text, size: size, color: UIColor(color).resolvedColor(with: traits), paused: paused)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WaveView, context: Context) -> CGSize? { uiView.line }
}

private struct PulseCircle: UIViewRepresentable {
    let color: Color
    let paused: Bool
    @Environment(\.colorScheme) private var colors

    func makeUIView(context: Context) -> PulseView { PulseView(frame: .zero) }

    func updateUIView(_ view: PulseView, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: colors == .dark ? .dark : .light)
        view.show(UIColor(color).resolvedColor(with: traits), paused: paused)
    }
}

/// Вид с бесконечным движением слоёв. Оно считается от часов: одинаковые идут вместе, созданное заново продолжает с того же
/// места.
private class LoopView: UIView {
    fileprivate var paused = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        // Анимации слоёв iOS может снять, пока приложение свёрнуто.
        NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    @objc fileprivate func restart() {
        guard window != nil else { return }
        still { run(clock: Date().timeIntervalSinceReferenceDate) }
    }

    /// Ставит движение заново; `clock` — время, от которого считается его место.
    fileprivate func run(clock: Double) {}

    fileprivate func loop(_ animation: CAAnimation, passed: Double, on layer: CALayer) {
        animation.beginTime = CACurrentMediaTime() - passed
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        layer.add(animation, forKey: "loop")
    }

    fileprivate static func passed(_ clock: Double, period: Double) -> Double { clock - (clock / period).rounded(.down) * period }

    fileprivate func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Буквы — отдельные слои с готовым рисунком: по ходу волны меняются только их сдвиг и прозрачность.
private final class WaveView: LoopView {
    /// Гребень проходит слово за 1,3 с, между буквами 0,07 с.
    private static let period = 1.3
    private static let step = 0.07
    /// Поле вокруг буквы: хвосты и выступы не обрезаются.
    private static let margin: CGFloat = 2

    private(set) var line = CGSize.zero
    private var letters: [CALayer] = []
    private var text = ""
    private var size: CGFloat = 0
    private var color = UIColor.clear

    /// Высота строки — размер шрифта и 5 pt, буквы стоят в ней посередине.
    private static func height(_ size: CGFloat) -> CGFloat { size + 5 }

    static func baseline(_ size: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size)
        return (height(size) - font.ascender + font.descender) / 2 + font.ascender
    }

    func show(_ text: String, size: CGFloat, color: UIColor, paused: Bool) {
        let same = text == self.text && size == self.size && color == self.color
        guard !same || paused != self.paused else { return }
        self.paused = paused
        if !same {
            self.text = text
            self.size = size
            self.color = color
            compose()
        }
        restart()
    }

    private func compose() {
        // Цвет — ключом Core Text: `foregroundColor` из UIKit он не читает.
        let row = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]))
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        format.preferredRange = .standard
        let scale = format.scale, width = CGFloat(CTLineGetTypographicBounds(row, nil, nil, nil))
        line = CGSize(width: ceil(width * scale) / scale, height: Self.height(size))
        let baseline = (Self.baseline(size) * scale).rounded() / scale
        var fresh: [CALayer] = []
        for run in CTLineGetGlyphRuns(row) as? [CTRun] ?? [] {
            for index in 0..<CTRunGetGlyphCount(run) {
                let range = CFRange(location: index, length: 1)
                var place = CGPoint.zero
                CTRunGetPositions(run, range, &place)
                let advance = CGFloat(CTRunGetTypographicBounds(run, range, nil, nil, nil))
                // Слой стоит ровно по точкам экрана, а доля точки — внутри рисунка: иначе буква размылась бы.
                let box = CGRect(x: (place.x * scale).rounded(.down) / scale - Self.margin, y: -Self.margin,
                                 width: ceil(advance) + 1 + Self.margin * 2, height: line.height + Self.margin * 2)
                let picture = UIGraphicsImageRenderer(size: box.size, format: format).image { context in
                    let canvas = context.cgContext
                    canvas.translateBy(x: -box.minX, y: baseline - box.minY)
                    canvas.scaleBy(x: 1, y: -1)
                    canvas.textMatrix = .identity
                    canvas.textPosition = .zero
                    CTRunDraw(run, canvas, range)
                }
                let letter = CALayer()
                letter.contentsScale = picture.scale
                letter.contents = picture.cgImage
                letter.frame = box
                fresh.append(letter)
            }
        }
        still {
            for letter in letters { letter.removeFromSuperlayer() }
            for letter in fresh { layer.addSublayer(letter) }
        }
        letters = fresh
        invalidateIntrinsicContentSize()
    }

    /// Подъём буквы в доле круга `part`, 0…1.
    private static func rise(_ part: Double) -> Double { part < 0.6 ? sin(.pi * part / 0.6) : 0 }

    /// Доли круга, в которых записан подъём: дуга и стоянка.
    private static let marks: [Double] = (0...12).map { Double($0) / 12 * 0.6 } + [1]

    fileprivate override func run(clock: Double) {
        let lift = size / 10
        let keys = Self.marks.map { NSNumber(value: $0) }
        let light = Self.marks.map { 0.45 + 0.55 * Self.rise($0) }, shift = Self.marks.map { -Double(lift) * Self.rise($0) }
        for (index, letter) in letters.enumerated() {
            let passed = Self.passed(clock - Double(index) * Self.step, period: Self.period)
            letter.removeAnimation(forKey: "loop")
            let rise = paused ? Self.rise(passed / Self.period) : 0
            letter.opacity = Float(0.45 + 0.55 * rise)
            letter.setAffineTransform(CGAffineTransform(translationX: 0, y: -lift * rise))
            guard !paused else { continue }
            let wave = CAAnimationGroup()
            wave.animations = [("opacity", light), ("transform.translation.y", shift)].map { key, values -> CAAnimation in
                let track = CAKeyframeAnimation(keyPath: key)
                track.values = values
                track.keyTimes = keys
                track.duration = Self.period
                return track
            }
            wave.duration = Self.period
            loop(wave, passed: passed, on: letter)
        }
    }
}

private final class PulseView: LoopView {
    /// Вдох и выдох.
    private static let period = 1.26
    private let dot = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(dot)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ color: UIColor, paused: Bool) {
        still { dot.backgroundColor = color.cgColor }
        guard paused != self.paused else { return }
        self.paused = paused
        restart()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard dot.bounds.size != bounds.size else { return }
        still {
            dot.bounds = bounds
            dot.position = CGPoint(x: bounds.midX, y: bounds.midY)
            dot.cornerRadius = min(bounds.width, bounds.height) / 2
        }
    }

    fileprivate override func run(clock: Double) {
        dot.removeAnimation(forKey: "loop")
        guard !paused else { return }
        let breath = CABasicAnimation(keyPath: "transform.scale")
        breath.fromValue = 1
        breath.toValue = 1.4
        breath.duration = Self.period / 2
        breath.autoreverses = true
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        loop(breath, passed: Self.passed(clock, period: Self.period), on: dot)
    }
}
