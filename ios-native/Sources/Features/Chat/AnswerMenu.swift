import SwiftUI
import UIKit

/// Долгое нажатие на текст сохранённого ответа — системное меню, как у вопроса: «Скопировать», «Выделить текст»,
/// «Поделиться», «Ответить заново». У живого ответа меню нет: текст менялся бы под пальцем.
struct AnswerMenu: ViewModifier {
    /// nil — ответ ещё пишется: меню пустое и не открывается.
    let message: FeedMessage?
    @State private var selecting = false

    /// Поле вокруг текста в поднятой карточке меню. В ленте его не видно: фон — цвет ленты, а отступ
    /// снимается снаружи, так что раскладка и промежутки `FeedMetrics` прежние.
    private static let inset = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
    private static let outset = EdgeInsets(top: -10, leading: -12, bottom: -10, trailing: -12)

    func body(content: Content) -> some View {
        content
            // Меню открывается с любого места ответа, а не только с букв.
            .contentShape(Rectangle())
            .padding(Self.inset)
            // Фон не ловит касания: поле вокруг текста не перехватывает соседние кнопки.
            .background { Theme.canvas.allowsHitTesting(false) }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
            .contextMenu { items }
            .padding(Self.outset)
            .sheet(isPresented: $selecting) {
                SelectTextSheet(blocks: message?.blocks ?? [])
            }
    }

    @ViewBuilder
    private var items: some View {
        if let message {
            Button {
                UIPasteboard.general.string = message.copyText
                Haptics.tap()
            } label: {
                Label("Скопировать", icon: "doc.on.doc")
            }
            Button {
                selecting = true
            } label: {
                Label("Выделить текст", icon: "selection.pin.in.out")
            }
            Button {
                ChatShare.present(message.copyText)
            } label: {
                Label("Поделиться", icon: "square.and.arrow.up")
            }
            AnswerAgainItem(message: message)
        }
    }
}

/// «Ответить заново» в меню ответа. Отдельный вид: идёт ли ответ, узнаётся, когда меню открывают.
private struct AnswerAgainItem: View {
    @Environment(AppModel.self) private var model
    let message: FeedMessage

    var body: some View {
        if !model.answering {
            Divider()
            Button { Task { await model.regenerate(message) } } label: {
                Label("Ответить заново", icon: "arrow.counterclockwise")
            }
            .disabled(model.branchBusy)
        }
    }
}

/// «Выделить текст»: ответ обычным текстом, в котором работает системное выделение — ручки, лупа, «Скопировать».
struct SelectTextSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Фрагмент, который переводят или уточняют.
    @State private var translating: Fragment?
    @State private var clarifying: Fragment?
    @State private var question = ""
    let blocks: [MarkdownBlock]
    @AppStorage(AnswerFont.key) private var font = AnswerFont.serif
    @AppStorage(AnswerSize.key) private var size = AnswerSize.regular

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Выделить текст", symbol: "xmark", label: "Закрыть", action: { dismiss() })
            SelectableText(content: .init(blocks: blocks, style: AnswerStyle(font: font, size: size)), onAction: act)
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .accessibilityIdentifier("answer.select")
        .onDisappear { ReadAloud.shared.stopFragment() }
        .sheet(item: $translating) { FragmentTranslationSheet(text: $0.text) }
        .alert("Уточнить фрагмент", isPresented: Binding(get: { clarifying != nil }, set: { if !$0 { clarifying = nil } })) {
            TextField("Что хотите уточнить?", text: $question)
            Button("Спросить") {
                if let fragment = clarifying, !question.trimmingCharacters(in: .whitespaces).isEmpty { ask(fragment.text, question) }
                clarifying = nil
            }
            Button("Отмена", role: .cancel) { clarifying = nil }
        }
    }

    private struct Fragment: Identifiable {
        let id = UUID()
        let text: String
    }

    private func act(_ action: SelectionAction, _ text: String) {
        switch action {
        case .explain: ask(text, "")
        case .translate: translating = Fragment(text: text)
        case .speak: ReadAloud.shared.toggle(id: ReadAloud.fragment + text, text: text)
        case .clarify:
            question = ""
            clarifying = Fragment(text: text)
        }
    }

    private func ask(_ text: String, _ question: String) {
        dismiss()
        Task { await model.ask(SelectedText.prompt(text, question: question)) }
    }
}

/// Действия с выделенным, как панель над выделением на сайте (`SelectionActions.tsx`).
enum SelectionAction: CaseIterable {
    case explain, translate, speak, clarify

    var title: String {
        switch self {
        case .explain: return "Объяснить"
        case .translate: return "Перевести"
        case .speak: return "Озвучить"
        case .clarify: return "Уточнить"
        }
    }

    var symbol: String {
        switch self {
        case .explain: return "book"
        case .translate: return "character.bubble"
        case .speak: return "speaker.wave.2"
        case .clarify: return "questionmark.bubble"
        }
    }
}

/// Текст только для чтения с системным выделением.
private struct SelectableText: UIViewRepresentable {
    /// Что показано: ответ и его шрифт. По нему видно, что текст и правда другой.
    struct Content: Equatable {
        let blocks: [MarkdownBlock]
        let style: AnswerStyle
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var shown: Content?
        var onAction: (SelectionAction, String) -> Void = { _, _ in }

        /// Свои действия — первыми в системном меню выделения.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let text = (textView.text as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf16.count <= SelectedText.limit else { return nil }
            let own = SelectionAction.allCases.map { action in
                UIAction(title: action.title, image: LineIcon.menuImage(action.symbol)) { [weak self] _ in self?.onAction(action, text) }
            }
            return UIMenu(children: own + suggestedActions)
        }
    }

    let content: Content
    let onAction: (SelectionAction, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 6, left: 20, bottom: 40, right: 20)
        view.textContainer.lineFragmentPadding = 0
        view.alwaysBounceVertical = true
        view.tintColor = UIColor(Theme.accent)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onAction = onAction
        // Текст ставится заново, только если он другой: иначе любая перерисовка окна сбрасывала бы выделение.
        guard context.coordinator.shown != content else { return }
        context.coordinator.shown = content
        view.attributedText = AnswerPlainText.make(content.blocks, style: content.style)
    }
}

/// Ответ без разметки — для выделения: строчная разметка снята, у заголовков и кода свой шрифт, строки таблиц —
/// ячейками через табуляцию (так они вставляются в таблицы). Шрифт и размер — как у ответов в ленте.
enum AnswerPlainText {
    static func make(_ blocks: [MarkdownBlock], style: AnswerStyle) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ink = UIColor(Theme.ink)
        let muted = UIColor(Theme.muted)
        let body = font(style.textSize, design: style.design)
        for block in blocks {
            let piece: (text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat)
            switch block.kind {
            case .heading(let level, let text):
                piece = (plain(text), font(style.heading(level), weight: .semibold, design: style.design), ink, 3)
            case .paragraph(let text):
                piece = (plain(text), body, ink, 5)
            case .quote(let text):
                piece = (plain(text), body, muted, 5)
            case .list(let items):
                let lines = items.map { String(repeating: "    ", count: $0.indent) + $0.marker + " " + plain($0.text) }
                piece = (lines.joined(separator: "\n"), body, ink, 5)
            case .code(_, let text):
                piece = (text, UIFont.monospacedSystemFont(ofSize: TextSize.caption, weight: .regular), ink, 4)
            case .table(let header, let rows):
                let lines = ([header] + rows).map { row in row.map { cell($0) }.joined(separator: "\t") }
                piece = (lines.joined(separator: "\n"), font(TextSize.note, design: .default), ink, 3)
            case .math(let tex):
                piece = (MathText.plain(tex), body, ink, 5)
            case .image(let caption, _):
                guard !caption.isEmpty else { continue }
                piece = (caption, font(TextSize.caption, design: .default), muted, 3)
            case .rule:
                continue
            }
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            let start = result.length
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = piece.lineSpacing
            result.append(NSAttributedString(string: piece.text, attributes: [
                .font: piece.font, .foregroundColor: piece.color, .paragraphStyle: paragraph,
            ]))
            // Промежуток между блоками — как в ленте (14 pt), только после последней строки блока.
            let last = (piece.text as NSString).range(of: "\n", options: .backwards)
            let lastStart = start + (last.location == NSNotFound ? 0 : last.location + 1)
            let gap = NSMutableParagraphStyle()
            gap.lineSpacing = piece.lineSpacing
            gap.paragraphSpacing = 14
            result.addAttribute(.paragraphStyle, value: gap, range: NSRange(location: lastStart, length: result.length - lastStart))
        }
        return result
    }

    /// Текст без строчной разметки (жирный, курсив, `код`, ссылки); степени и индексы формул — знаками.
    private static func plain(_ text: String) -> String {
        let value = InlineMarkdown.render(text)
        return value.runs.map { run -> String in
            let piece = String(value[run.range].characters)
            guard let offset = run.swiftUI.baselineOffset, offset != 0 else { return piece }
            return MathText.shifted(piece, up: offset > 0)
        }.joined()
    }

    /// Ячейка таблицы в одну строку: переносы `<br>` — пробелами, иначе строка таблицы распалась бы.
    private static func cell(_ text: String) -> String {
        var value = text
        for tag in ["<br>", "<br/>", "<br />"] {
            value = value.replacingOccurrences(of: tag, with: " ", options: .caseInsensitive)
        }
        return plain(value)
    }

    private static func font(_ size: CGFloat, weight: UIFont.Weight = .regular, design: Font.Design) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let system: UIFontDescriptor.SystemDesign
        switch design {
        case .serif: system = .serif
        case .rounded: system = .rounded
        case .monospaced: system = .monospaced
        default: system = .default
        }
        guard let descriptor = base.fontDescriptor.withDesign(system) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}
