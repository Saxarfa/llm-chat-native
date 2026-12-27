import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Один редактор в капсуле и над клавиатурой. До раскрытия строки короче,
/// поэтому превращаем касание в позицию в тексте, пока ещё известна старая ширина.
struct StudioPromptEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: TextSize.reading)
        view.textColor = UIColor(Theme.ink)
        view.tintColor = UIColor(Theme.ink)
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 5
        view.contentInsetAdjustmentBehavior = .never
        view.keyboardDismissMode = .none
        view.returnKeyType = .done
        view.scrollsToTop = false
        view.autocorrectionType = .no
        view.accessibilityIdentifier = "studio.prompt"
        view.accessibilityLabel = "Промпт"
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let tap = PromptTouch(target: nil, action: nil)
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text, view.markedTextRange == nil {
            view.text = text
            if !typing { view.setContentOffset(.zero, animated: false) }
        }
        if typing && !view.isFirstResponder {
            view.becomeFirstResponder()
        } else if !typing && view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: StudioPromptEditor
        init(_ parent: StudioPromptEditor) { self.parent = parent }

        func textViewDidBeginEditing(_ view: UITextView) {
            if !parent.typing { parent.typing = true }
        }

        func textViewDidEndEditing(_ view: UITextView) {
            if parent.typing { parent.typing = false }
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n", view.markedTextRange == nil {
                Haptics.tap()
                view.resignFirstResponder()
                return false
            }
            return true
        }

        #if DEBUG
        // Автотест читает позицию до ввода, только на вымышленном примере.
        func textViewDidChangeSelection(_ view: UITextView) {
            guard ProcessInfo.processInfo.arguments.contains("--probe-caret") else { return }
            view.accessibilityLabel = "Промпт · \(view.selectedRange.location)"
        }
        #endif

        func textViewDidChange(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            let value = StudioText.clip(view.text, 16000)
            if view.text != value { view.text = value }
            if parent.text != value { parent.text = value }
        }
    }
}

/// Наблюдает только короткое касание. Прокрутку, двойной тап и выделение обрабатывает сам UITextView.
private final class PromptTouch: UIGestureRecognizer {
    private var start = CGPoint.zero
    private var started: TimeInterval = 0
    private var offset = 0
    private var serial = 0

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        serial += 1
        guard let input = view as? UITextView, let touch = touches.first, touch.tapCount <= 1,
              touches.count == 1, input.markedTextRange == nil else { state = .failed; return }
        started = touch.timestamp
        start = touch.location(in: nil)
        let location = touch.location(in: input)
        let point = CGPoint(x: location.x - input.textContainerInset.left, y: location.y - input.textContainerInset.top)
        let layout = input.layoutManager
        let container = input.textContainer
        layout.ensureLayout(for: container)
        let length = input.textStorage.length
        if point.y >= layout.usedRect(for: container).maxY || length == 0 {
            offset = length
        } else {
            var fraction: CGFloat = 0
            let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            if index < length {
                let range = ((input.text ?? "") as NSString).rangeOfComposedCharacterSequence(at: index)
                offset = fraction < 0.5 ? range.location : NSMaxRange(range)
            } else {
                offset = length
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: nil)
        if hypot(point.x - start.x, point.y - start.y) > 9 { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        defer { state = .failed }
        guard let input = view as? UITextView, let touch = touches.first, touch.timestamp - started < 0.34,
              input.markedTextRange == nil, input.selectedRange.length == 0 else { return }
        let id = serial
        let target = offset
        let text = input.text
        if !input.isFirstResponder { input.becomeFirstResponder() }
        // Даём закончиться штатной обработке тапа в iOS. Позиция уже рассчитана по старой ширине.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self, weak input] in
            guard let self, self.serial == id, let input, input.isFirstResponder,
                  input.text == text, input.markedTextRange == nil, input.selectedRange.length == 0,
                  target <= input.textStorage.length else { return }
            input.selectedRange = NSRange(location: target, length: 0)
            input.scrollRangeToVisible(input.selectedRange)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
}
