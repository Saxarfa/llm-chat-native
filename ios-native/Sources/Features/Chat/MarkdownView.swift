import SwiftUI

private enum MathFragment: AttributedStringKey {
    typealias Value = Bool
    static let name = "llmchat.math"
}

private struct CitationSources: EnvironmentKey {
    static let defaultValue: [FeedSource] = []
}

private extension EnvironmentValues {
    var citationSources: [FeedSource] {
        get { self[CitationSources.self] }
        set { self[CitationSources.self] = newValue }
    }
}

import UIKit

/// Строчная разметка (жирный, курсив, `код`, ссылки, зачёркивание) средствами системы.
/// Готовый результат кэшируется по тексту и размеру: абзац разбирается один раз, а не при каждой перерисовке,
/// и последние ответы чата разбираются заранее в фоне (`warm`) — раньше `AttributedString(markdown:)` шёл в
/// `body` каждого абзаца и при входе в длинный чат держал главный поток (аудит 20.11.2026).
enum InlineMarkdown {
    private final class Rendered {
        let value: AttributedString
        /// Чей это результат — только у последнего обрывка (`tail`).
        let key: NSString?
        init(_ value: AttributedString, key: NSString? = nil) {
            self.value = value
            self.key = key
        }
    }

    /// `NSCache` потокобезопасен: кэш заполняется и с главного потока, и из фоновой задачи `warm`.
    private static let cache: NSCache<NSString, Rendered> = {
        let cache = NSCache<NSString, Rendered>()
        cache.countLimit = 4000
        return cache
    }()

    /// Место последнего обрывка растущего абзаца в кэше.
    private static let tail: NSString = "tail"

    /// `design` и `weight` — шрифт вида: у индексов и степеней формул он задаётся явно, меньшего размера. `keep` — `false` у
    /// абзаца, который ещё пишется: его обрывки, 30 в секунду, вытеснили бы из кэша разметку других сессий.
    static func render(_ text: String, size: CGFloat = 17, design: Font.Design = .default,
                       weight: Font.Weight = .regular, keep: Bool = true) -> AttributedString {
        let key = "\(size)|\(design)|\(weight)|\(text)" as NSString
        if let ready = cache.object(forKey: key) { return ready.value }
        if !keep, let last = cache.object(forKey: tail), last.key == key { return last.value }
        let result = make(text, size: size, design: design, weight: weight)
        if keep { cache.setObject(Rendered(result), forKey: key) } else { cache.setObject(Rendered(result, key: key), forKey: tail) }
        return result
    }

    /// Ссылки принадлежат конкретному ответу: не сохраняем их в общем кэше разметки абзацев.
    static func citing(_ text: AttributedString, sources: [FeedSource], size: CGFloat = 17) -> AttributedString {
        guard !sources.isEmpty, text.characters.contains("[") else { return text }
        let plain = String(text.characters)
        var result = AttributedString()
        // Один проход: место каждой сноски отсчитывается от конца прошлой, а не от начала абзаца.
        var from = text.startIndex, at = plain.startIndex
        for group in Citations.find(in: plain, sources: sources) {
            let start = text.characters.index(from, offsetBy: plain.distance(from: at, to: group.range.lowerBound))
            let end = text.characters.index(start, offsetBy: plain.distance(from: group.range.lowerBound, to: group.range.upperBound))
            guard let link = group.link, text[start..<end].runs.allSatisfy({ run in
                run.link == nil && run.inlinePresentationIntent?.contains(.code) != true && run[MathFragment.self] != true
            }) else { continue }
            let around = text[start..<end].runs.first?.attributes ?? AttributeContainer()
            var chip = AttributedString(group.label, attributes: around)
            chip.link = link
            chip.swiftUI.font = .system(size: size * 0.7, weight: .medium)
            chip.swiftUI.foregroundColor = Theme.muted
            chip.swiftUI.backgroundColor = Theme.fillActive
            chip.swiftUI.baselineOffset = size * 0.08
            for number in group.missing { chip.append(AttributedString("[\(number)]", attributes: around)) }
            result.append(text[from..<start])
            result.append(chip)
            from = end
            at = group.range.upperBound
        }
        guard at != plain.startIndex else { return text }
        result.append(text[from...])
        return result
    }

    /// Строчная разметка последних ответов — заранее, в фоне (вызывается из разбора ленты, `apply`).
    /// Размеры те же, что у видов ленты (`AnswerStyle`, ячейки таблиц — 15 pt).
    static func warm(_ messages: ArraySlice<FeedMessage>, style: AnswerStyle = .current) {
        for message in messages where !message.isUser { warm(message.blocks, style: style) }
    }

    static func warm(_ blocks: [MarkdownBlock], style: AnswerStyle = .current) {
        for block in blocks {
            switch block.kind {
            case .heading(let level, let text):
                _ = render(text, size: style.heading(level), design: style.design, weight: .semibold)
            case .paragraph(let text), .quote(let text):
                _ = render(text, size: style.textSize, design: style.design)
            case .list(let items):
                for item in items { _ = render(item.text, size: style.textSize, design: style.design) }
            case .table(let header, let rows):
                for cell in header + rows.flatMap({ $0 }) { _ = render(TableCell.clean(cell), size: TextSize.note) }
            case .math(let tex):
                _ = MathCache.nodes(tex)
            case .code, .image, .rule:
                break
            }
        }
    }

    private static func make(_ text: String, size: CGFloat, design: Font.Design, weight: Font.Weight) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        // Формулы на время разбора заменены метками: `_` и `*` в них — не разметка, а `\` она бы съела.
        let formulas = text.contains("\u{E000}") ? [] : MathText.spans(in: text)
        var source = text
        for (number, span) in formulas.enumerated().reversed() {
            source.replaceSubrange(span.range, with: mark(number))
        }
        guard var result = try? AttributedString(markdown: source, options: options) else {
            return AttributedString(text)
        }
        for (number, span) in formulas.enumerated() {
            guard let range = result.range(of: mark(number)) else { continue }
            let around = result[range].runs.first?.attributes ?? AttributeContainer()
            let formula = MathText.runs(MathCache.nodes(span.tex))
            var fragment = attributed(formula, size: size, design: design, weight: weight, around: around)
            fragment[MathFragment.self] = true
            result.replaceSubrange(range, with: fragment)
        }

        var codeRanges: [Range<AttributedString.Index>] = []
        var linkRanges: [Range<AttributedString.Index>] = []
        for run in result.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                codeRanges.append(run.range)
            }
            if run.link != nil {
                linkRanges.append(run.range)
            }
        }
        for range in codeRanges {
            result[range].swiftUI.font = .system(size: size * 0.88, design: .monospaced)
            result[range].swiftUI.backgroundColor = Theme.fillActive
        }
        for range in linkRanges {
            result[range].swiftUI.foregroundColor = Theme.ink
            result[range].swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: Theme.subtle)
        }
        return result
    }

    private static func mark(_ number: Int) -> String { "\u{E000}\(number)\u{E001}" }

    /// Формула с начертаниями: переменные курсивом, индексы и степени мельче и со сдвигом. `around` — атрибуты текста
    /// вокруг (жирный, ссылка).
    static func attributed(_ formula: [MathRun], size: CGFloat, design: Font.Design, weight: Font.Weight = .regular,
                           around: AttributeContainer = AttributeContainer()) -> AttributedString {
        var result = AttributedString()
        for run in formula {
            var piece = AttributedString(run.text, attributes: around)
            if run.scale != 1 || run.rise != 0 {
                var font = Font.system(size: size * CGFloat(run.scale), weight: run.bold ? .bold : weight, design: design)
                if run.italic { font = font.italic() }
                piece.swiftUI.font = font
                piece.swiftUI.baselineOffset = size * CGFloat(run.rise)
            } else if run.italic || run.bold {
                var intent = around.inlinePresentationIntent ?? []
                if run.italic { intent.insert(.emphasized) }
                if run.bold { intent.insert(.stronglyEmphasized) }
                piece.inlinePresentationIntent = intent
            }
            result.append(piece)
        }
        return result
    }
}

/// Разобранные формулы: каждая разбирается один раз, а не при каждой перерисовке.
enum MathCache {
    private final class Parsed {
        let nodes: [MathNode]
        init(_ nodes: [MathNode]) { self.nodes = nodes }
    }

    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 1000
        return cache
    }()

    static func nodes(_ tex: String) -> [MathNode] {
        let key = tex as NSString
        if let ready = cache.object(forKey: key) { return ready.nodes }
        let nodes = MathText.parse(tex)
        cache.setObject(Parsed(nodes), forKey: key)
        return nodes
    }
}

/// Место на экране, о котором спрашивают только в начале свайпа. Прозрачный вид UIKit: своё положение он сообщает по
/// запросу. Раньше рамку вёл `GeometryReader` в координатах экрана, и каждая лента, таблица и правка «Агента»
/// пересчитывала её на каждом кадре движения шторки.
@MainActor
final class TouchMark: UIView {
    private static let marks = NSHashTable<TouchMark>.weakObjects()
    /// Полоса слева, где свайп вправо всё же открывает меню.
    var gap: CGFloat = 0
    /// Не зона, а кнопка: на время свайпа, начатого на ней, она выключается.
    var lock: ((Bool) -> Void)?
    private var locked = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { Self.marks.remove(self) } else { Self.marks.add(self) }
    }

    private var zone: CGRect {
        let frame = convert(bounds, to: nil)
        let cut = gap > 0 ? max(0, gap - frame.minX) : 0
        return CGRect(x: frame.minX + cut, y: frame.minY, width: max(0, frame.width - cut), height: frame.height)
    }

    static func covers(_ point: CGPoint) -> Bool {
        marks.allObjects.contains { $0.lock == nil && $0.zone.contains(point) }
    }

    /// Точка в полосе слева, где свайп вправо открывает меню, хотя сама лента листается.
    static func inGap(_ point: CGPoint) -> Bool {
        marks.allObjects.contains { $0.gap > 0 && $0.convert($0.bounds, to: nil).contains(point) && !$0.zone.contains(point) }
    }

    static func hold(at point: CGPoint) {
        for mark in marks.allObjects where mark.lock != nil && mark.zone.contains(point) {
            mark.locked = true
            mark.lock?(true)
        }
    }

    static func release() {
        for mark in marks.allObjects where mark.locked {
            mark.locked = false
            mark.lock?(false)
        }
    }
}

struct TouchMarker: UIViewRepresentable {
    var gap: CGFloat = 0
    var lock: ((Bool) -> Void)?

    func makeUIView(context: Context) -> TouchMark {
        let view = TouchMark()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TouchMark, context: Context) {
        view.gap = gap
        view.lock = lock
    }
}

/// Горизонтальные ленты, на которых свайп вправо листает ленту, а не открывает боковое меню.
@MainActor
enum HorizontalScrollGuard {
    static func covers(_ point: CGPoint) -> Bool { TouchMark.covers(point) }

    /// Виды под пальцем, от верхнего к корню.
    private static func views(at point: CGPoint) -> [UIView] {
        for scene in UIApplication.shared.connectedScenes {
            guard let window = (scene as? UIWindowScene)?.keyWindow, let top = window.hitTest(point, with: nil) else { continue }
            return Array(sequence(first: top) { $0.superview })
        }
        return []
    }

    /// Палец повёл шторку: лента под ним больше не листается. Отменяется сам жест прокрутки — `scrollDisabled` на всём
    /// экране пересчитывал каждую прокрутку в ленте, в начале и в конце свайпа.
    static func stopScrolling(at point: CGPoint) {
        for case let scroll as UIScrollView in views(at: point) where scroll.panGestureRecognizer.isEnabled {
            scroll.panGestureRecognizer.isEnabled = false
            scroll.panGestureRecognizer.isEnabled = true
        }
    }

    /// Палец лёг на горизонтальную прокрутку, которой есть куда листать (блок кода, таблица,
    /// вложения). Проверяется по самим видам под пальцем, без жестов на блоках: прежний
    /// «сторож» (DragGesture с нулевым порогом на блоке кода) перехватывал касание, и ленту
    /// нельзя было листать вверх-вниз, если палец начинал на коде (замечание 13.11.2026).
    static func scrollsSideways(at point: CGPoint) -> Bool {
        views(at: point).contains { view in
            (view as? UIScrollView).map { $0.contentSize.width > $0.bounds.width + 1 } ?? false
        }
    }
}

/// Отмечает горизонтальную ленту как зону, где свайп вправо не открывает боковое меню.
struct DrawerFreeZone: ViewModifier {
    /// Полоса слева, где свайп вправо всё же открывает меню (у сцены студии, которая листается свайпом).
    var leadingGap: CGFloat = 0

    func body(content: Content) -> some View {
        content.background(TouchMarker(gap: leadingGap))
    }
}

/// Ответ модели: блоки Markdown один под другим.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    var sources: [FeedSource] = []
    /// Ответ ещё пишется: новые слова последнего абзаца проступают из прозрачности (`StreamTail`).
    var streaming = false
    /// Ответ, который писался при человеке: только у его абзацев есть проявление (`StreamTail`). У сохранённых его нет вовсе —
    /// раньше каждый абзац ленты держал своё состояние и задачу, и вход в длинную сессию создавал их сотнями.
    var live = false
    /// Ответ не дописан, даже если слова сейчас не идут: его конец показывается без начатой разметки (`MarkdownTail`), а схема
    /// ждёт своего кода. По умолчанию — то же, что `live`.
    var writing: Bool?
    /// Шрифт ответов из настроек (по умолчанию — с засечками, как у Claude). Читается здесь, один раз на ответ;
    /// блоки получают готовый `AnswerStyle`.
    @AppStorage(AnswerFont.key) private var font = AnswerFont.serif
    @AppStorage(AnswerSize.key) private var size = AnswerSize.regular

    var body: some View {
        let style = AnswerStyle(font: font, size: size)
        let growing = writing ?? live
        let shown = growing ? MarkdownTail.tidy(blocks) : blocks
        let last = shown.last?.id
        VStack(alignment: .leading, spacing: 14) {
            ForEach(shown) { block in
                MarkdownBlockView(block: block, style: style, live: live, growing: growing, last: block.id == last,
                                  tail: streaming && block.id == last)
            }
        }
        .environment(\.citationSources, sources)
        .modifier(CitationCard(sources: sources, live: live))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Нажатие на плашку с несколькими сайтами — лист с её источниками; остальные ссылки уходят дальше.
private struct CitationCard: ViewModifier {
    let sources: [FeedSource]
    /// У живого ответа источники приходят посреди текста: смена ветки построила бы весь показанный текст заново.
    let live: Bool
    @Environment(\.openURL) private var openURL
    @State private var shown: Shown?

    private struct Shown: Identifiable {
        let id = UUID()
        let sources: [FeedSource]
    }

    func body(content: Content) -> some View {
        if sources.isEmpty, !live {
            content
        } else {
            content
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == Citations.scheme else {
                        openURL(url)
                        return .handled
                    }
                    let wanted = Citations.indices(of: url)
                    shown = Shown(sources: wanted.compactMap { id in sources.first { $0.id == id } })
                    return .handled
                })
                .sheet(item: $shown) { SourcesSheet(sources: $0.sources, steps: []) }
        }
    }
}

private struct MarkdownBlockView: View {
    @Environment(\.citationSources) private var sources
    @Environment(\.agentVisual) private var visual
    let block: MarkdownBlock
    let style: AnswerStyle
    /// Блок живого ответа (`MarkdownView.live`).
    let live: Bool
    /// Ответ ещё пишется, и `last` — блок, который пишется сейчас.
    let growing: Bool
    let last: Bool
    /// Последний блок выводимого ответа: у его текста мягкий край.
    var tail = false

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            Text(InlineMarkdown.citing(InlineMarkdown.render(text, size: style.heading(level), design: style.design, weight: .semibold), sources: sources, size: style.heading(level)))
                .font(.system(size: style.heading(level), weight: .semibold, design: style.design))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            BodyText(text: text, style: style, live: live, tail: tail)
        case .code(let language, let text):
            if let example = visual?.blocks[block.id], example.ready {
                AgentVisualBlock(block: example, entry: visual?.entry)
            } else if let kind = DiagramKind(language: language, code: text) {
                DiagramBlockView(kind: kind, code: text, writing: growing && last) { back in
                    CodeBlockView(language: language, code: text, live: live, growing: growing, onPicture: back)
                }
            } else {
                CodeBlockView(language: language, code: text, live: live, growing: growing)
            }
        case .list(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(.system(size: style.textSize, design: style.design).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                            .frame(minWidth: 16, alignment: .trailing)
                        BodyText(text: item.text, style: style, live: live, tail: tail && item.id == items.last?.id)
                    }
                    .padding(.leading, CGFloat(item.indent) * 20)
                }
            }
        case .quote(let text):
            BodyText(text: text, style: style, color: Theme.muted, live: live, tail: tail)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.fillActive).frame(width: 3)
                }
        case .table(let header, let rows):
            TableBlockView(header: header, rows: rows)
        case .math(let tex):
            MathBlockView(tex: tex, style: style)
        case .image(let caption, let path):
            if WebPicture.isStored(path) {
                WebPictureView(caption: caption, path: path)
            } else if let url = FeedSource.web(path) {
                Link(caption.isEmpty ? "Изображение" : caption, destination: url)
                    .font(.system(size: style.textSize, design: style.design))
            } else {
                BodyText(text: caption, style: style, color: Theme.muted)
            }
        case .rule:
            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4)
        }
    }
}

private struct BodyText: View {
    @Environment(\.citationSources) private var sources
    let text: String
    let style: AnswerStyle
    var color: Color = Theme.ink
    /// Абзац живого ответа: только у него есть проявление (`StreamTail`). Не меняется за жизнь вида.
    var live = false
    /// Мягкий край выводимого ответа (`StreamTail`).
    var tail = false

    var body: some View {
        // Текст ответа — шрифтом из настроек; по умолчанию с засечками, как в приложении Claude.
        let points = style.textSize
        let rendered = InlineMarkdown.citing(InlineMarkdown.render(text, size: points, design: style.design, keep: !tail), sources: sources, size: points)
        let paragraph = Text(rendered)
            .font(.system(size: points, design: style.design))
            .foregroundStyle(color)
            .lineSpacing(5)
        Group {
            if live {
                // Длина считается только у выводимого абзаца.
                paragraph.modifier(StreamTail(active: tail, length: tail ? rendered.characters.count : 0))
            } else {
                paragraph
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Проявление выводимого ответа: каждое новое слово проступает из прозрачности за `RevealMark.fade` со своего
/// появления (выбор пользователя 23.11.2026). Раньше прозрачность зависела от расстояния до конца, и уже
/// показанные слова светлели скачками вместе с приходом новых. После конца ответа или паузы ~0,4 с
/// недопроявленное за 0,35 с становится обычным текстом. iOS 18+ (`TextRenderer`); на iOS 17 — без проявления.
private struct StreamTail: ViewModifier {
    let active: Bool
    /// Длина текста в знаках: по её росту видно, какие слова новые.
    let length: Int
    @State private var marks = RevealMarks()
    /// Абзац только что перестал выводиться: проявление ещё гаснет (`RevealMark.settle`).
    @State private var lingering = false
    /// Шторка открыта — кадры не идут.
    @Environment(\.motionLayer) private var layer
    private var motionPaused: Bool { layer.paused }

    func body(content: Content) -> some View {
        // Свой рисовальщик и таймлайн — только у выводимого абзаца и пока гаснет его проявление.
        // У всей ленты они делали медленной каждую перерисовку: в 0.17.1 набор в капсуле терял
        // буквы (UI-тест `testCardWithoutContextLine`, CI 45089805176).
        Group {
            if active || lingering {
                revealing(content)
            } else {
                content
            }
        }
        .task(id: active) {
            if active { lingering = true; return }
            guard lingering else { return }
            try? await Task.sleep(for: RevealMark.settle)
            if !Task.isCancelled { lingering = false }
        }
    }

    @ViewBuilder
    private func revealing(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            let _ = note()
            let items = marks.items, settled = marks.settled, shown = marks.length, strength: Double = active ? 1 : 0
            // 30 кадров в секунду хватает проявлению за 0,3 с; текст при этом не раскладывается заново.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || motionPaused)) { context in
                content.textRenderer(TailRenderer(strength: strength, marks: items, settled: settled, length: shown,
                                                  now: context.date.timeIntervalSinceReferenceDate))
            }
            // Проявление включается сразу (вместе с первыми новыми словами), а гаснет плавно.
            .animation(active ? nil : .easeOut(duration: 0.35), value: active)
        } else {
            content
        }
    }

    /// Отметка о новых словах — в момент, когда они впервые попадают в разметку.
    private func note() {
        if active { marks.note(length, at: Date().timeIntervalSinceReferenceDate) }
    }
}

/// Сколько знаков было показано к моменту `time` (секунды от отсчёта `Date`).
private struct RevealMark: Sendable {
    let end: Int
    let time: Double

    /// За сколько секунд слово проступает целиком.
    static let fade = 0.3
    /// Сколько после конца вывода абзац ещё рисуется с проявлением: оно гаснет за 0,35 с.
    static let settle: Duration = .milliseconds(400)
}

/// Когда появлялись знаки выводимого абзаца. Класс, а не состояние: отметки не перерисовывают абзац.
@MainActor
private final class RevealMarks {
    private(set) var items: [RevealMark] = []
    /// Знаки до этого места уже проявились полностью.
    private(set) var settled = 0
    /// Длина абзаца на последней отметке.
    private(set) var length = 0

    func note(_ value: Int, at time: Double) {
        if value < length {
            // Текст заменён (разметка разобрана иначе) — он уже на экране, отсчёт заново.
            items.removeAll()
            settled = value
            length = value
            return
        }
        guard value > length else { return }
        items.append(RevealMark(end: value, time: time))
        length = value
        // Проявившиеся отметки больше не нужны: всё до их конца — обычный текст.
        while items.count > 1, let first = items.first, time - first.time > RevealMark.fade {
            settled = first.end
            items.removeFirst()
        }
    }
}

@available(iOS 18.0, *)
private struct TailRenderer: TextRenderer {
    /// 1 — проявление идёт, 0 — обычный текст (анимируется при конце ответа).
    var strength: Double
    let marks: [RevealMark]
    let settled: Int
    /// Длина текста в знаках на последней отметке.
    let length: Int
    let now: Double

    var animatableData: Double {
        get { strength }
        set { strength = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard strength > 0.01, !marks.isEmpty else {
            for line in layout { context.draw(line) }
            return
        }
        let counts = layout.map { line in line.reduce(0) { $0 + $1.count } }
        // Знаки текста и глифы раскладки сверяются от конца: расхождения (переводы строк) бывают раньше края.
        let shift = length - counts.reduce(0, +)
        var index = 0
        for (number, line) in layout.enumerated() {
            if index + counts[number] + shift <= settled {
                // Строка целиком проявилась — рисуется как обычно.
                context.draw(line)
                index += counts[number]
                continue
            }
            for run in line {
                for glyph in run {
                    let shown = visibility(index + shift)
                    if shown > 0.999 {
                        context.draw(glyph)
                    } else {
                        var copy = context
                        copy.opacity = shown
                        copy.draw(glyph)
                    }
                    index += 1
                }
            }
        }
    }

    /// Непрозрачность знака `position`: от его появления — плавный подъём к 1 за `RevealMark.fade`.
    private func visibility(_ position: Int) -> Double {
        guard position >= settled, let last = marks.last else { return 1 }
        let time = marks.first { $0.end > position }?.time ?? last.time
        let progress = min(max((now - time) / RevealMark.fade, 0), 1)
        let eased = 1 - (1 - progress) * (1 - progress)
        return 1 - strength * (1 - eased)
    }
}

/// Кнопка «Скопировать»: на полторы секунды сменяется галочкой.
struct CopyButton: View {
    let text: String
    var label = "Скопировать"
    /// В ряду под ответом — мелкий значок, как остальные там.
    var compact = false
    @State private var copied = false

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            UIPasteboard.general.string = text
            Haptics.tap()
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            Group {
                if compact {
                    // В ряду под ответом — та же сетка, что у соседних значков (`AnswerIcon`).
                    LineIcon(copied ? "checkmark" : "doc.on.doc", box: IconSize.row)
                } else {
                    IconSwap(copied ? "checkmark" : "doc.on.doc", size: IconSize.inline)
                }
            }
            .foregroundStyle(copied ? Theme.ink : Theme.muted)
            .frame(width: compact ? 32 : 44, height: compact ? 44 : 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(copied ? "Скопировано" : label)
    }
}

private struct CodeBlockView: View {
    let language: String
    let code: String
    /// Код живого ответа раскрыт и остаётся раскрытым, когда ответ дописан: иначе лента прыгнула бы.
    var live = false
    /// Ответ ещё пишется: сворачивать рано.
    var growing = false
    /// Код схемы: вернуться к рисунку.
    var onPicture: (() -> Void)?
    @State private var open: Bool?
    @State private var wraps = false

    var body: some View {
        let count = LongText.lines(code)
        let long = count > LongText.codeLines
        let shown = !long || (open ?? (live || CodeFold.wasLive(code)))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(language.isEmpty ? "код" : language.lowercased())
                    .font(.system(size: TextSize.caption, design: .monospaced))
                    .foregroundStyle(Theme.subtle)
                    .lineLimit(1)
                if long {
                    Text(LongText.lineCount(count))
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                        .lineLimit(1)
                        .padding(.leading, 8)
                }
                Spacer(minLength: 8)
                if let onPicture { CodeHeaderButton(symbol: "photo", label: "Показать рисунок", action: onPicture) }
                if long, !growing {
                    Button {
                        guard !DrawerSwipe.blocksTaps else { return }
                        Haptics.tap()
                        open = !shown
                    } label: {
                        LineIcon(shown ? "chevron.up" : "chevron.down", size: IconSize.inline, weight: .semibold)
                            .foregroundStyle(Theme.muted)
                            .frame(width: 44, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel(shown ? "Свернуть код" : "Показать код полностью")
                }
                CopyButton(text: code, label: "Скопировать код")
                Menu {
                    Toggle("Переносить строки", isOn: $wraps)
                    Button(CodeLanguage.isText(language) ? "Скачать текст" : "Скачать код", icon: "square.and.arrow.down", action: save)
                } label: {
                    LineIcon("ellipsis", size: IconSize.inline)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .modifier(DrawerLock())
                .accessibilityLabel("Другие действия")
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)

            if wraps {
                text(shown)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { text(shown).noScrollToTop() }
                    // Короткий код не «гуляет» вбок: прокрутка — только когда строки шире блока.
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .onChange(of: code, initial: true) { _, text in if growing { CodeFold.note(text) } }
    }

    private func text(_ shown: Bool) -> some View {
        CodeText(code: shown ? code : LongText.head(code), language: CodeLanguage.name(language), growing: growing, wraps: wraps)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
    }

    private func save() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("code-" + UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(CodeLanguage.fileName(language))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((code + "\n").utf8).write(to: file)
            ChatShare.present(items: [file])
        } catch {
            Haptics.error()
        }
    }
}

/// Код кусками: пока он пишется, заново измеряется и рисуется только последний, а не весь блок на каждом шаге вывода.
private struct CodeText: View {
    let code: String
    let language: String
    let growing: Bool
    let wraps: Bool
    @State private var paint = CodePaint()

    var body: some View {
        let pieces = TextPieces.split(code)
        // Раскрашенное раньше видно с первого кадра.
        let ready = paint.texts.isEmpty && !growing ? CodeColors.ready(pieces, language) : nil
        VStack(alignment: .leading, spacing: 4) {
            ForEach(pieces.indices, id: \.self) { index in
                let text = pieces[index]
                Text(Self.edged(ready?[index] ?? paint.piece(index, text) ?? AttributedString(text), text,
                                first: index == 0, last: index == pieces.count - 1))
                    .font(.system(size: TextSize.caption, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(4)
                    .fixedSize(horizontal: !wraps, vertical: true)
            }
        }
        .frame(maxWidth: wraps ? .infinity : nil, alignment: .leading)
        .onChange(of: code, initial: true) { _, _ in paint.paint(pieces, language, keep: !growing) }
        .onChange(of: language) { _, _ in paint.paint(pieces, language, keep: !growing) }
    }

    /// Пустая строка на стыке кусков держит высоту неразрывным пробелом.
    private static func edged(_ piece: AttributedString, _ text: String, first: Bool, last: Bool) -> AttributedString {
        var piece = piece
        if !first, text.isEmpty || text.hasPrefix("\n") { piece = AttributedString("\u{00A0}") + piece }
        if !last, text.hasSuffix("\n") { piece += AttributedString("\u{00A0}") }
        return piece
    }
}

/// Какой код выводился при пользователе. По началу кода: конец ещё дописывается.
@MainActor
private enum CodeFold {
    private static var seen: Set<String> = []

    private static func key(_ code: String) -> String { String(LongText.head(code).prefix(400)) }

    static func note(_ code: String) {
        guard LongText.lines(code) > LongText.codeLines else { return }
        if seen.count > 200 { seen.removeAll() }
        seen.insert(key(code))
    }

    static func wasLive(_ code: String) -> Bool { !seen.isEmpty && seen.contains(key(code)) }
}

/// Последняя измеренная ширина ответа — общая для всех таблиц ленты (читается и пишется из вида, на главном потоке).
enum TableWidth {
    static var last: CGFloat = 0
}

/// Ширина текста ячейки таблицы: вся строка и самое длинное слово. Ячейка меряется один раз: пока таблица
/// печатается, заново меряются только новые ячейки (раньше вся таблица — на каждом шаге вывода, ~30 раз
/// в секунду; аудит 20.11.2026). Только с главного потока — из `body` таблицы.
@MainActor
private enum TableMeasure {
    private static var cells: [String: (line: CGFloat, word: CGFloat)] = [:]

    static func cell(_ text: String, header: Bool) -> (line: CGFloat, word: CGFloat) {
        let key = (header ? "h|" : "c|") + text
        if let ready = cells[key] { return ready }
        if cells.count > 3000 { cells.removeAll(keepingCapacity: true) }
        let font = UIFont.systemFont(ofSize: TextSize.note, weight: header ? .semibold : .regular)
        // Тот же размер, что у самой ячейки (`TableCell`): разметка берётся из общего кэша.
        let plain = String(InlineMarkdown.render(TableCell.clean(text), size: TextSize.note).characters)
        var widest: CGFloat = 0
        var longestWord: CGFloat = 0
        for line in plain.split(separator: "\n", omittingEmptySubsequences: false) {
            widest = max(widest, (String(line) as NSString).size(withAttributes: [.font: font]).width)
            for word in line.split(separator: " ") {
                longestWord = max(longestWord, (String(word) as NSString).size(withAttributes: [.font: font]).width)
            }
        }
        let size = (line: widest, word: longestWord)
        cells[key] = size
        return size
    }
}

/// Таблица ответа. Ширины столбцов считаются заранее по тексту ячеек, а не отдаются Grid:
/// Grid внутри горизонтальной прокрутки мерял высоту строки по одной строчке текста, и перенесённый
/// текст налезал на соседние строки (снимок 16.11.2026, Qwen3.5 9B). Узкая таблица лежит в ширину
/// ответа, широкая листается вбок.
struct TableBlockView: View {
    let header: [String]
    let rows: [[String]]
    /// Стоит внутри другого блока: его ширина другим таблицам не подходит.
    var nested = false

    private static let padding: CGFloat = 12
    private static let minColumn: CGFloat = 76
    private static let maxColumn: CGFloat = 240

    /// Ширины столбцов по тексту: естественная (вся строка ячейки, до `maxColumn`) и наименьшая —
    /// по самому длинному слову, чтобы при сжатии слова не рвались посередине («поддержива / ется»,
    /// снимок 0.15.0 (28)).
    private var measured: (natural: [CGFloat], least: [CGFloat]) {
        var natural: [CGFloat] = []
        var least: [CGFloat] = []
        for column in header.indices {
            var widest: CGFloat = 0
            var longestWord: CGFloat = 0
            let all = [header[column]] + rows.map { $0.indices.contains(column) ? $0[column] : "" }
            for (index, cell) in all.enumerated() {
                let size = TableMeasure.cell(cell, header: index == 0)
                widest = max(widest, size.line)
                longestWord = max(longestWord, size.word)
            }
            let wanted = ceil(widest * 1.04) + Self.padding * 2 + 2
            let full = min(max(wanted, Self.minColumn), Self.maxColumn)
            natural.append(full)
            least.append(min(full, max(Self.minColumn, ceil(longestWord * 1.04) + Self.padding * 2 + 2)))
        }
        return (natural, least)
    }

    /// Ширина ответа, измеренная по месту. Начальное значение — последняя измеренная (у всех ответов она
    /// одна): таблица, заново появившаяся при прокрутке, сразу рисуется в своём размере, без рывка высоты
    /// (из-за рывка лента «не доезжала до низа» и кнопка «вниз» не пропадала, run 43787353104).
    @State private var available: CGFloat = TableWidth.last

    var body: some View {
        let (natural, least) = measured
        // Шире ответа — широкие столбцы сужаются под его ширину (текст переносится по словам); прокрутка вбок —
        // только если не влезает даже при наименьших столбцах. `ViewThatFits` в ленте выбирал прокрутку
        // и для таблиц, которые помещались (0.15.0, run 43785551079), поэтому ширина меряется явно.
        let fitted = Self.fit(natural, least: least, into: available)
        let fits = available > 0 && fitted.reduce(0, +) <= available + 0.5
        Group {
            if fits {
                grid(fitted)
            } else {
                // Не влезает — столбцы самые узкие без разрыва слов: за краем прячется как можно меньше.
                ScrollView(.horizontal, showsIndicators: false) { grid(fitted).noScrollToTop() }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { remember(geo.size.width) }
                    .onChange(of: geo.size.width) { _, width in remember(width) }
            }
        }
    }

    private func remember(_ width: CGFloat) {
        guard width > 0 else { return }
        if !nested { TableWidth.last = width }
        if abs(width - available) > 0.5 { available = width }
    }

    /// Ширины под доступное место: лишнее сверх наименьшей ширины снимается со столбцов пропорционально.
    /// Не помещается и при наименьших — возвращаются наименьшие (вызывающий уходит в прокрутку).
    static func fit(_ columns: [CGFloat], least: [CGFloat], into width: CGFloat) -> [CGFloat] {
        let total = columns.reduce(0, +)
        guard width > 0, total > width else { return columns }
        let floor = least.reduce(0, +)
        let extra = zip(columns, least).reduce(0) { $0 + max(0, $1.0 - $1.1) }
        guard width > floor, extra > 0 else { return least }
        let factor = (width - floor) / extra
        return zip(columns, least).map { ($0.1 + max(0, $0.0 - $0.1) * factor).rounded(.down) }
    }

    private func grid(_ columns: [CGFloat]) -> some View {
        let total = columns.reduce(0, +)
        return VStack(alignment: .leading, spacing: 0) {
            TableLine(cells: header, widths: columns, isHeader: true)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(Theme.line).frame(width: total, height: 1)
                TableLine(cells: row, widths: columns, isHeader: false)
            }
        }
        .frame(width: total, alignment: .leading)
        .background(Theme.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }
}

private struct TableLine: View {
    let cells: [String]
    let widths: [CGFloat]
    let isHeader: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
                TableCell(text: cells.indices.contains(index) ? cells[index] : "", isHeader: isHeader)
                    .frame(width: width, alignment: .topLeading)
            }
        }
    }
}

private struct TableCell: View {
    @Environment(\.citationSources) private var sources
    let text: String
    let isHeader: Bool

    /// Переносы `<br>` из ответов моделей становятся настоящими. Без привязки к главному потоку: её зовёт и
    /// разбор разметки заранее, в фоне (`InlineMarkdown.warm`).
    nonisolated static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
    }

    var body: some View {
        Text(InlineMarkdown.citing(InlineMarkdown.render(Self.clean(text), size: TextSize.note), sources: sources, size: TextSize.note))
            .font(.system(size: TextSize.note, weight: isHeader ? .semibold : .regular))
            .foregroundStyle(isHeader ? Theme.ink : Theme.ink.opacity(0.92))
            .lineSpacing(3)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            // Поля ячейки — 12 pt, как у Claude (было 14: таблица из трёх столбцов не влезала на 5 pt).
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
    }
}
