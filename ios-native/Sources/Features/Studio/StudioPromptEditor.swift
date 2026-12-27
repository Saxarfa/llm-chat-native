import SwiftUI
import UIKit

/// Один редактор в капсуле и над клавиатурой. До раскрытия строки короче,
/// поэтому превращаем касание в позицию в тексте, пока ещё известна старая ширина.
struct StudioPromptEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: TextSize.reading)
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

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.placeCaret(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.textColor = UIColor(Theme.ink)
        view.tintColor = UIColor(Theme.ink)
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

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: StudioPromptEditor
        private var offset: Int?
        private var touchID = 0

        init(_ parent: StudioPromptEditor) { self.parent = parent }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touchID += 1
            offset = nil
            guard let view = gesture.view as? UITextView, touch.tapCount <= 1,
                  view.markedTextRange == nil, view.selectedRange.length == 0 else { return false }
            // UITouch уже учитывает прокрутку UITextView. Пустое место под строками ведёт в конец.
            let point = touch.location(in: view)
            let end = view.endOfDocument
            let target = point.y >= view.caretRect(for: end).maxY ? end : (view.closestPosition(to: point) ?? end)
            offset = view.offset(from: view.beginningOfDocument, to: target)
            return true
        }

        @objc func placeCaret(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view as? UITextView, let offset else { return }
            let id = touchID
            let before = view.text
            if !view.isFirstResponder { view.becomeFirstResponder() }
            // Системный распознаватель может сдвинуть курсор на границу слова.
            // Восстанавливаем позицию после него, пока не начался новый жест или набор.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.touchID == id, view.isFirstResponder,
                      view.markedTextRange == nil, view.selectedRange.length == 0, view.text == before,
                      offset <= view.textStorage.length else { return }
                view.selectedRange = NSRange(location: offset, length: 0)
                view.scrollRangeToVisible(view.selectedRange)
            }
        }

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

        func textViewDidChange(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            let value = StudioText.clip(view.text, 16000)
            if view.text != value { view.text = value }
            if parent.text != value { parent.text = value }
        }
    }
}
