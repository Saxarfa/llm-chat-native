import Observation
import SwiftUI
import UIKit

/// Место курсора поля, в UTF-16.
@MainActor
@Observable
final class ComposerCaret {
    var position = 0
    /// Куда поставить курсор вместе с новым текстом.
    @ObservationIgnored var wanted: Int?
}

/// Нативное многострочное поле с собственным сигналом начала/конца редактирования.
/// В safeAreaBar курсор работал, но SwiftUI FocusState оставался false: капсула
/// не раскрывалась. Делегат привязан только к этому полю, а не ко всем клавиатурам
/// приложения (поиск и поля в открытых sheet не меняют состояние капсулы).
struct ComposerInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let maximumLines: Int
    /// Большая вставка: вместо текста в поле — карточка над ним.
    var onPaste: ((String) -> Void)?
    /// Кому нужно место курсора.
    var caret: ComposerCaret?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = PasteTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: TextSize.reading)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.contentInset = .zero
        view.contentInsetAdjustmentBehavior = .never
        view.showsVerticalScrollIndicator = false
        // Поле — тоже UIScrollView: иначе нажатие на часы не прокручивало бы ленту к началу (`ScrollsToTop`).
        view.scrollsToTop = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "chat.input"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        (view as? PasteTextView)?.onPaste = onPaste
        // Не заменяем текст на каждом обновлении: сохраняем выделение, undo и ввод IME.
        if view.text != text { view.text = text }
        if let caret, let wanted = caret.wanted {
            caret.wanted = nil
            view.selectedRange = NSRange(location: min(wanted, view.text.utf16.count), length: 0)
        }
        view.textColor = UIColor(Theme.ink)
        view.tintColor = UIColor(Theme.ink)
        view.accessibilityLabel = placeholder
        if focused, !view.isFirstResponder {
            // Пока закрывается окно поверх чата (выбор модели, меню «+», системный выбор фото), поле
            // может не принять фокус сразу — тогда пробуем ещё (до ~1,2 с); не вышло — «без фокуса».
            // Поле, созданное в этом же кадре, ещё не в окне: фокус там не приживается, а ответ об этом не говорит.
            if view.window == nil || !view.becomeFirstResponder() { context.coordinator.retryFocus(view, left: Coordinator.attempts) }
        } else if !focused, view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let line = uiView.font?.lineHeight ?? 20
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(min(max(measured.height, line), line * CGFloat(maximumLines))))
    }

    private final class PasteTextView: UITextView {
        var onPaste: ((String) -> Void)?

        override func paste(_ sender: Any?) {
            if let onPaste, let text = UIPasteboard.general.string, LongText.isLargePaste(text) {
                onPaste(text)
            } else {
                super.paste(sender)
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerInput

        init(_ parent: ComposerInput) { self.parent = parent }

        private var retrying = false
        /// Сколько раз с шагом 0,15 с повторять фокус после закрытия окна.
        static let attempts = 8

        func retryFocus(_ view: UITextView, left: Int) {
            guard !retrying || left < Self.attempts else { return }
            retrying = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak view] in
                guard let self, let view else { return }
                guard self.parent.focused, !view.isFirstResponder else { self.retrying = false; return }
                if view.window != nil, view.becomeFirstResponder() {
                    self.retrying = false
                } else if left > 1 {
                    self.retryFocus(view, left: left - 1)
                } else {
                    self.retrying = false
                    self.parent.focused = false
                }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.focused { parent.focused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.focused { parent.focused = false }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let caret = parent.caret else { return }
            let range = textView.selectedRange
            let place = range.location + range.length
            guard caret.position != place else { return }
            // Курсор двигает и сама замена текста, посреди обновления вида.
            DispatchQueue.main.async { if caret.position != place { caret.position = place } }
        }

        func textViewDidChange(_ textView: UITextView) {
            if parent.text != textView.text { parent.text = textView.text }
        }
    }
}
