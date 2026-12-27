import SwiftUI
import UIKit

/// Один редактор в капсуле и над клавиатурой. До раскрытия строки короче,
/// поэтому превращаем касание в позицию в тексте, пока ещё известна старая ширина.
struct StudioPromptEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool
    let caret: StudioPromptCaret

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        caret.input = view
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: TextSize.reading)
        view.textColor = UIColor(Theme.ink)
        view.tintColor = UIColor(Theme.ink)
        view.textContainerInset = .zero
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
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        if typing, let height = proposal.height, height.isFinite {
            return CGSize(width: width, height: max(26, height))
        }
        let line = uiView.font?.lineHeight ?? 20
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(26, ceil(min(size.height, 3 * line))))
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        caret.input = view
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
            parent.caret.probe()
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

/// Позицию фиксируем по исходной раскладке при нажатии. Выделение и прокрутку оставляем UIKit.
@MainActor
final class StudioPromptCaret {
    weak var input: UITextView?
    private var start: CGPoint?
    private var started = Date.distantPast
    private var offset: Int?
    private var taps = 0

    func begin(_ value: DragGesture.Value) {
        guard let input else { return }
        let origin = value.startLocation
        if start == origin && value.time.timeIntervalSince(started) < 1 {
            if hypot(value.translation.width, value.translation.height) > 9 { offset = nil }
            return
        }
        start = origin
        started = value.time
        offset = nil
        let point = input.convert(origin, from: nil)
        guard input.bounds.insetBy(dx: -4, dy: -7).contains(point),
              input.markedTextRange == nil, input.selectedRange.length == 0 else { return }
        taps += 1
        let layout = input.layoutManager
        let container = input.textContainer
        layout.ensureLayout(for: container)
        let length = input.textStorage.length
        if point.y >= layout.usedRect(for: container).maxY || length == 0 {
            offset = length
        } else {
            var fraction: CGFloat = 0
            let index = layout.characterIndex(for: CGPoint(x: point.x, y: max(0, point.y)), in: container,
                                              fractionOfDistanceBetweenInsertionPoints: &fraction)
            if index < length {
                let range = ((input.text ?? "") as NSString).rangeOfComposedCharacterSequence(at: index)
                offset = fraction < 0.5 ? range.location : NSMaxRange(range)
            } else {
                offset = length
            }
        }
    }

    func finish(_ value: DragGesture.Value) {
        defer { start = nil }
        guard let input, let target = offset, start == value.startLocation,
              value.time.timeIntervalSince(started) < 0.45,
              hypot(value.translation.width, value.translation.height) < 9 else { return }
        let id = taps
        let text = input.text
        if !input.isFirstResponder { input.becomeFirstResponder() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak input] in
            guard let self, let input, self.taps == id, input.isFirstResponder,
                  input.text == text, input.markedTextRange == nil, input.selectedRange.length == 0,
                  target <= input.textStorage.length else { return }
            input.selectedRange = NSRange(location: target, length: 0)
            input.scrollRangeToVisible(input.selectedRange)
            #if DEBUG
            self.probe()
            #endif
        }
    }

    #if DEBUG
    func probe() {
        guard let input, ProcessInfo.processInfo.arguments.contains("--probe-caret") else { return }
        input.accessibilityLabel = "Промпт · \(input.selectedRange.location) · \(taps) / \(offset ?? -1)"
    }
    #endif
}
