import SwiftUI

/// Картинка страницы: касание — щелчок, протяжка — колесо, щипок и два пальца — масштаб и место самой картинки,
/// клавиатура набирает в поле страницы.
struct AgentBrowserStage: UIViewRepresentable {
    let picture: UIImage
    let page: AgentBrowserPage
    /// Клавиатура открыта.
    @Binding var typing: Bool
    let onInput: (AgentBrowserInput) -> Void
    let onTap: (CGPoint) -> Bool

    func makeUIView(context: Context) -> AgentBrowserCanvas { AgentBrowserCanvas() }

    func updateUIView(_ view: AgentBrowserCanvas, context: Context) {
        view.onInput = onInput
        view.onTap = onTap
        view.onTyping = { on in if typing != on { typing = on } }
        view.show(picture, page)
        if typing != view.isFirstResponder {
            // Не внутри обновления экрана: смена первого ответчика сама его меняет.
            DispatchQueue.main.async { [typing] in _ = typing ? view.becomeFirstResponder() : view.resignFirstResponder() }
        }
    }

    static func dismantleUIView(_ view: AgentBrowserCanvas, coordinator: ()) { view.resignFirstResponder() }
}

final class AgentBrowserCanvas: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    var onInput: (AgentBrowserInput) -> Void = { _ in }
    /// Касание забрал выбор элемента — странице оно не достаётся.
    var onTap: (CGPoint) -> Bool = { _ in false }
    var onTyping: (Bool) -> Void = { _ in }

    private let image = UIImageView()
    private let cursor = UIView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
    private var page = CGSize.zero
    private var phone = false
    private var url = ""
    private var pointer: Int?
    private var zoom: CGFloat = 1
    private var shift = CGPoint.zero
    private var last = (time: 0.0, point: CGPoint.zero, count: 0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        accessibilityIdentifier = "agent.browser.page"
        image.layer.cornerRadius = 8
        image.clipsToBounds = true
        addSubview(image)
        cursor.layer.cornerRadius = 13
        cursor.backgroundColor = UIColor(hex: 0x4A8DF0, alpha: 0.28)
        cursor.layer.borderColor = UIColor(hex: 0x4A8DF0).cgColor
        cursor.layer.borderWidth = 2
        cursor.alpha = 0
        addSubview(cursor)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        wheel.maximumNumberOfTouches = 1
        let move = UIPanGestureRecognizer(target: self, action: #selector(moved))
        move.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for gesture in [wheel, move, pinch] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }

    required init?(coder: NSCoder) { return nil }

    func show(_ picture: UIImage, _ next: AgentBrowserPage) {
        if image.image !== picture { image.image = picture }
        let size = CGSize(width: next.width, height: next.height)
        if size != page || phone != next.phone {
            (page, phone, zoom, shift) = (size, next.phone, 1, .zero)
            setNeedsLayout()
        } else if url != next.url {
            shift = .zero
            setNeedsLayout()
        }
        url = next.url
        // Щелчок, сделанный до открытия экрана, не показывается.
        if let spot = next.pointer, let old = pointer, spot.number != old { press(spot) }
        pointer = next.pointer?.number ?? pointer ?? 0
    }

    /// Точек экрана в точке страницы. Телефон не показывается крупнее настоящего.
    private var scale: CGFloat {
        guard page.width > 0, page.height > 0 else { return 1 }
        let fit = phone ? min(1, bounds.width / page.width, bounds.height / page.height) : bounds.width / page.width
        return fit * zoom
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        let size = CGSize(width: page.width * scale, height: page.height * scale)
        // Меньше экрана — посередине, у верха; больше — без пустых краёв.
        shift.x = size.width <= bounds.width ? 0 : min(0, max(bounds.width - size.width, shift.x))
        shift.y = size.height <= bounds.height ? 0 : min(0, max(bounds.height - size.height, shift.y))
        let left = size.width <= bounds.width ? (bounds.width - size.width) / 2 : shift.x
        image.frame = CGRect(origin: CGPoint(x: left, y: shift.y), size: size)
    }

    private func point(_ gesture: UIGestureRecognizer) -> CGPoint {
        let spot = gesture.location(in: image)
        return CGPoint(x: min(max(spot.x / scale, 0), page.width), y: min(max(spot.y / scale, 0), page.height))
    }

    // MARK: - Жесты

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard image.frame.contains(gesture.location(in: self)) else { return }
        let spot = point(gesture), now = CACurrentMediaTime()
        if onTap(spot) { return }
        let again = now - last.time < 0.5 && hypot(spot.x - last.point.x, spot.y - last.point.y) < 14
        last = (now, spot, again ? min(3, last.count + 1) : 1)
        onInput(.click(x: spot.x, y: spot.y, count: last.count))
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed || gesture.state == .ended else { return }
        var move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        if gesture.state == .ended {
            // Бросок докручивает страницу одним поворотом.
            let speed = gesture.velocity(in: self)
            if hypot(speed.x, speed.y) > 300 { move = CGPoint(x: move.x + speed.x * 0.18, y: move.y + speed.y * 0.18) }
        }
        guard move != .zero else { return }
        let spot = point(gesture)
        // Картинка выше экрана сначала сдвигается сама: иначе её низ нечем достать.
        let before = shift
        shift = CGPoint(x: shift.x + move.x, y: shift.y + move.y)
        place()
        let left = CGPoint(x: move.x - (shift.x - before.x), y: move.y - (shift.y - before.y))
        guard abs(left.x) >= 0.5 || abs(left.y) >= 0.5 else { return }
        onInput(.wheel(x: spot.x, y: spot.y, dx: -left.x / scale, dy: -left.y / scale))
    }

    @objc private func moved(_ gesture: UIPanGestureRecognizer) {
        let move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        shift = CGPoint(x: shift.x + move.x, y: shift.y + move.y)
        place()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return }
        let center = gesture.location(in: self), held = gesture.location(in: image), old = scale
        zoom = min(5, max(1, zoom * gesture.scale))
        gesture.scale = 1
        // Точка под пальцами остаётся на месте.
        let grown = scale / old
        shift = CGPoint(x: center.x - held.x * grown, y: center.y - held.y * grown)
        place()
    }

    func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
        first is UIPinchGestureRecognizer || second is UIPinchGestureRecognizer
    }

    /// Щелчок модели.
    private func press(_ spot: AgentBrowserPage.Pointer) {
        let center = CGPoint(x: image.frame.minX + spot.x * scale, y: image.frame.minY + spot.y * scale)
        if cursor.alpha == 0 { cursor.center = center }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.cursor.center = center
            self.cursor.alpha = 1
        }
        UIView.animate(withDuration: 0.4, delay: 2.6, options: .beginFromCurrentState) { self.cursor.alpha = 0 }
    }

    // MARK: - Клавиатура

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    func insertText(_ text: String) { onInput(text == "\n" ? .enter : .text(text)) }

    func deleteBackward() { onInput(.erase) }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        if done { onTyping(true) }
        return done
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { onTyping(false) }
        return done
    }
}
