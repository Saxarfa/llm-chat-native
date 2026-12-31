import SwiftUI

/// Лента сессии агента. Идёт за новым, пока человек сам у её конца.
struct AgentFeedView: View {
    @Environment(AppModel.self) private var model
    @State private var scroll = ScrollHolder()
    @State private var pace = AgentScrollPace()
    @State private var atBottom = true
    /// Сколько первых частей не построено: вход строит конец сессии (`AgentBudget`), ранние достраиваются у верха
    /// (`loadEarlier`). Начало построенного запоминается: иначе каждая новая часть в конце убирала бы верхнюю, и лента
    /// прыгала бы у того, кто читает выше.
    @State private var hidden: Int?
    /// Вход в сессию: текст проступает за 0,1 с, как в чате.
    @State private var entered = false

    /// Больше частей у конца ленты не держится.
    private static let most = 120
    private static let space = "agent-space"
    /// Свой столбец ленты: место части в нём не зависит от прокрутки (`AgentPrependMark`).
    private static let columnSpace = "agent-column"
    private static let bottomPad: CGFloat = 14

    var body: some View {
        let agent = model.agent
        let blocks = agent.blocks
        let shown = blocks[skip(blocks)...]
        GeometryReader { box in
            ScrollView {
                // Не ленивый столбец: у ленивого низ ленты обрезался (`docs/native-ios.md`).
                column(blocks, Array(shown))
                .padding(.horizontal, 15)
                .padding(.top, 20)
                .padding(.bottom, Self.bottomPad)
                .background(ScrollViewCatcher(holder: scroll))
                .frame(minHeight: box.size.height, alignment: .top)
            }
            .coordinateSpace(name: Self.space)
            .modifier(InitialScrollAnchor(anchor: .bottom))
            .scrollDismissesKeyboard(.interactively)
            .onPreferenceChange(AgentBottomKey.self) { edge in
                MainActor.assumeIsolated { moved(edge) }
            }
            // Клавиатура или очередь над полем подняли видимый низ: конец остаётся над полем.
            .onChange(of: box.size.height - box.safeAreaInsets.bottom) { _, _ in
                guard pace.following else { return }
                DispatchQueue.main.async { toEnd(animated: true) }
            }
            .onChange(of: blocks.count) { _, count in
                var next = skip(blocks)
                pace.count = count
                // У конца ленты лишнее сверху убирается, у читающего выше — никогда.
                if pace.following, count - next > Self.most { next = AgentBudget.openingSkip(blocks, detailed: agent.detailed) }
                guard next != hidden else { return }
                hidden = next
                guard pace.following else { return }
                pace.cut = true
                DispatchQueue.main.async {
                    pace.cut = false
                    toEnd(animated: false)
                }
            }
            .onChange(of: blocks.last?.id) { _, _ in
                // Своё сообщение — всегда к концу, даже если лента была отлистана.
                if case .item(let item)? = blocks.last, item.kind == "user" {
                    pace.following = true
                    DispatchQueue.main.async { toEnd(animated: true) }
                }
            }
            .overlay(alignment: .bottom) {
                if !atBottom {
                    FeedDownButton {
                        pace.following = true
                        toEnd(animated: true)
                    }
                    .frame(width: 40, height: 40)
                    .padding(2)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: atBottom)
        }
        .accessibilityIdentifier("agent.feed")
    }

    private func column(_ blocks: [AgentBlock], _ shown: [AgentBlock]) -> some View {
        let agent = model.agent
        let last = blocks.last?.id
        return VStack(alignment: .leading, spacing: 18) {
            ForEach(shown) { block in
                AgentBlockView(block: block, last: block.id == last)
                    .modifier(AgentPrependMark(id: block.id, pace: block.id == pace.anchor ? pace : nil, scroll: scroll, space: Self.columnSpace))
                    .id(block.id)
                    .transition(Self.transition(block))
            }
            if agent.detailed { AgentLiveThought() }
            AgentLiveAnswer()
            if let card = agent.card {
                AgentApproval(card: card)
                    .id(card.id)
                    .transition(AgentMotion.card)
            }
            if let failure = agent.failure { AgentNote(text: failure, bad: true).transition(.opacity) }
            AgentStatusLine()
            Color.clear
                .frame(height: 1)
                .background(GeometryReader { mark in
                    Color.clear.preference(key: AgentBottomKey.self, value: mark.frame(in: .named(Self.space)).maxY)
                })
        }
        .coordinateSpace(name: Self.columnSpace)
        .animation(Theme.spring, value: agent.questions)
        .animation(AgentMotion.appear, value: blocks.count)
        .animation(AgentMotion.appear, value: agent.card)
        .animation(AgentMotion.appear, value: agent.failure)
        .opacity(entered ? 1 : 0)
        .animation(.easeOut(duration: 0.1), value: entered)
        .onAppear {
            hidden = skip(blocks)
            pace.count = blocks.count
            // Ранние части — не раньше, чем доиграет вход.
            pace.notBefore = Date().addingTimeInterval(0.4)
            entered = true
        }
    }

    /// Частей могло стать меньше (вернулись к прежнему сообщению) — тогда снова видны последние. Снимок после обрыва приносит
    /// сразу много: у конца ленты снова строится только её конец, а не всё пропущенное.
    private func skip(_ blocks: [AgentBlock]) -> Int {
        guard let hidden, hidden < blocks.count, !pace.following || blocks.count - pace.count <= 12 else {
            return AgentBudget.openingSkip(blocks, detailed: model.agent.detailed)
        }
        return hidden
    }

    /// Свой вопрос поднимается от поля ввода, как в чате; готовый ответ сменяет живой без движения.
    private static func transition(_ block: AgentBlock) -> AnyTransition {
        guard case .item(let item) = block else { return .asymmetric(insertion: .opacity, removal: .identity) }
        switch item.kind {
        case "user": return .asymmetric(insertion: .opacity.combined(with: .offset(y: 220)), removal: .identity)
        case "question": return AgentMotion.card
        // Пересказ доигрывает сцену сжатия: он встаёт на её место без появления.
        case "text", "summary": return .identity
        default: return .asymmetric(insertion: .opacity, removal: .identity)
        }
    }

    private func moved(_ edge: CGFloat) {
        guard let view = scroll.view else { return }
        let inset = view.adjustedContentInset
        let gap = edge + Self.bottomPad - (view.bounds.height - inset.bottom)
        let offset = view.contentOffset.y
        let rising = offset < pace.offset - 0.01
        let byHand = view.isTracking || view.isDecelerating
        // Смена нижнего отступа (клавиатура) — не прокрутка к началу.
        pace.glide = rising && !byHand && inset.bottom == pace.inset ? pace.glide + pace.offset - offset : 0
        pace.offset = offset
        pace.inset = inset.bottom
        loadEarlier()
        // Порция ранних частей встаёт или только что встала: низ посчитан до сдвига ленты, по нему решать нельзя.
        guard pace.anchor == nil, Date().timeIntervalSince(pace.landedAt) > 0.1 else { return }
        if pace.cut, gap < -0.5 {
            // Верх ленты убран: смещение меняется в том же кадре.
            pace.cut = false
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: max(-inset.top, offset + gap)), animated: false)
            return
        }
        let near = gap < 80
        if near || Date() >= pace.jumpUntil, near != atBottom { atBottom = near }
        if byHand {
            if Date() >= pace.jumpUntil { pace.following = near }
            return
        }
        // Человек раскрыл шаг: строка под пальцем остаётся на месте, а не уезжает вслед за концом ленты.
        if Date() < AgentMotion.holdUntil {
            pace.following = near
            return
        }
        guard pace.following, (model.settings.shared["autoScroll"] as? Bool) != false,
              Date() >= pace.jumpUntil, gap > 0.5 else { return }
        if rising {
            // Ленту ведёт вверх нажатие на часы: возвращать её к концу нельзя.
            if !near { pace.following = false }
            return
        }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: offset + gap), animated: false)
    }

    private func toEnd(animated: Bool) {
        guard let view = scroll.view else { return }
        let inset = view.adjustedContentInset
        let bottom = max(-inset.top, view.contentSize.height - view.bounds.height + inset.bottom)
        if animated {
            pace.jumpUntil = Date().addingTimeInterval(0.35)
            // Порция, вставшая на ходу, сбила бы цель перехода.
            pace.notBefore = max(pace.notBefore, pace.jumpUntil)
        }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: bottom), animated: animated)
    }

    /// Лента подошла к верху построенного — сверху встаёт порция ранних частей, а прокрутка в том же кадре сдвигается на её
    /// высоту: на экране ничего не прыгает. Правила — как у ленты чата (`MessageFeed.loadEarlier`).
    private func loadEarlier(settled: Bool = false) {
        guard let view = scroll.view, !pace.toStart, pace.anchor == nil else { return }
        let blocks = model.agent.blocks
        let skip = skip(blocks)
        guard skip > 0, skip < blocks.count else { return }
        let inset = view.adjustedContentInset
        let fromTop = view.contentOffset.y + inset.top
        guard fromTop < max(view.bounds.height * 1.5, 900) else { return }
        let wait = pace.notBefore.timeIntervalSinceNow
        let byHand = view.isTracking || view.isDecelerating
        // Лента сама доехала до верха построенного — её вело нажатие на часы.
        if fromTop <= 0.5, pace.glide >= 4, wait <= 0, !byHand, view.contentSize.height > view.bounds.height - inset.top - inset.bottom + 1 {
            goToStart()
            return
        }
        guard wait <= 0, byHand || (settled && view.contentOffset.y == pace.checkedAt) else {
            guard !pace.checking else { return }
            pace.checking = true
            pace.checkedAt = view.contentOffset.y
            let pace = pace
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(wait, 0.15)))
                pace.checking = false
                loadEarlier(settled: true)
            }
            return
        }
        let end = view.contentSize.height - view.contentOffset.y
        prepend(AgentBudget.count(blocks, before: skip, budget: AgentBudget.portion, least: 2, most: 30, detailed: model.agent.detailed),
                to: blocks, skip)
        Task { @MainActor in
            await settle()
            // Пока порция вставала, лента за концом не шла. Догонять надо только дописанное: чуть отлистанная лента стоит.
            try? await Task.sleep(for: .milliseconds(120))
            guard !byHand, pace.following, (model.settings.shared["autoScroll"] as? Bool) != false, let view = scroll.view,
                  view.contentSize.height - view.contentOffset.y > end + 0.5, !view.isTracking, !view.isDecelerating,
                  Date() >= pace.jumpUntil, Date() >= AgentMotion.holdUntil else { return }
            toEnd(animated: false)
        }
    }

    private func prepend(_ count: Int, to blocks: [AgentBlock], _ skip: Int) {
        pace.anchor = blocks[skip].id
        hidden = skip - count
    }

    /// Порция встаёт со следующим кадром. Счёт — проверками, а не часами: кадр с порцией бывает долгим (`EarlierLoad.settle`).
    private func settle() async {
        let pace = pace
        guard let anchor = pace.anchor else { return }
        var checks = 0
        while pace.anchor == anchor, checks < 60 {
            try? await Task.sleep(for: .milliseconds(8))
            checks += 1
        }
        if pace.anchor == anchor { pace.anchor = nil }
    }

    /// Нажатие на часы: сессия достраивается до самого начала, и лента едет к нему. Касание прерывает.
    private func goToStart() {
        pace.toStart = true
        pace.glide = 0
        pace.following = false
        let pace = pace
        Task { @MainActor in
            defer { pace.toStart = false }
            while let view = scroll.view, !view.isTracking {
                let blocks = model.agent.blocks
                let skip = skip(blocks)
                guard skip > 0, skip < blocks.count else {
                    view.setContentOffset(CGPoint(x: view.contentOffset.x, y: -view.adjustedContentInset.top), animated: true)
                    return
                }
                prepend(min(skip, 30), to: blocks, skip)
                await settle()
            }
        }
    }
}

/// Движение «Агента»: одно на все его части.
@MainActor
enum AgentMotion {
    /// Новое в ленте.
    static let appear = Theme.appear
    /// Раскрытие строки: без пружины и перелёта.
    static let fold = Animation.smooth(duration: 0.26)
    /// Карточка, которая ждёт человека.
    static let card = AnyTransition.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98, anchor: .top)), removal: .opacity)
    static let button = AnyTransition.scale(scale: 0.8).combined(with: .opacity)
    /// До этого времени лента не идёт за концом: раскрывают строку.
    static var holdUntil = Date.distantPast

    static func unfold(_ change: () -> Void) {
        holdUntil = Date().addingTimeInterval(0.4)
        Haptics.tap()
        withAnimation(fold, change)
    }
}

/// Состояние прокрутки вне разметки: его смена не перерисовывает ленту.
@MainActor
private final class AgentScrollPace {
    var following = true
    var offset: CGFloat = 0
    var inset: CGFloat = 0
    var jumpUntil = Date.distantPast
    /// Сколько частей было в ленте при прошлом её изменении.
    var count = 0
    /// Верх ленты только что убран.
    var cut = false
    /// Сколько лента подряд проехала вверх сама, без пальца.
    var glide: CGFloat = 0
    /// Сессия достраивается целиком для прокрутки к началу.
    var toStart = false
    /// Первая часть ленты до порции ранних: по её новому месту в столбце лента сдвигается.
    var anchor: String?
    var landedAt = Date.distantPast
    /// Раньше этого времени ранние части не строятся.
    var notBefore = Date.distantPast
    /// Проверка «лента у верха стоит» запланирована; `checkedAt` — где она была.
    var checking = false
    var checkedAt = CGFloat.nan

    func landed(_ id: String, at top: CGFloat, in view: UIScrollView?) {
        guard anchor == id, top > 0.5, let view else { return }
        anchor = nil
        landedAt = Date()
        view.contentOffset.y += top
        offset += top
    }
}

/// Сообщает новое место бывшей первой части ленты. `pace` — только у неё.
private struct AgentPrependMark: ViewModifier {
    let id: String
    let pace: AgentScrollPace?
    let scroll: ScrollHolder
    let space: String

    func body(content: Content) -> some View {
        content.background {
            if let pace {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { top in
                        pace.landed(id, at: top, in: scroll.view)
                    }
            }
        }
    }
}

private struct AgentBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Слова идущего ответа: читает только `AgentLive`, поэтому лента с каждым куском не перерисовывается.
private struct AgentLiveAnswer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let content = model.agent.live.content
        if !content.blocks.isEmpty {
            MarkdownView(blocks: content.blocks, streaming: content.flowing, live: true)
                .transition(.identity)
        }
    }
}

/// Размышления: в подробной ленте раскрыты.
private struct AgentThought: View {
    let text: String
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            AgentFoldRow(symbol: "lightbulb", title: "Размышления", open: open) { open.toggle() }
            if open {
                Text(text)
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 28)
                    .transition(.opacity)
            }
        }
    }
}

/// Идущие размышления: виден их конец, раскладывать каждый раз весь текст дорого.
private struct AgentLiveThought: View {
    @Environment(AppModel.self) private var model
    private static let shown = 3000

    var body: some View {
        let text = model.agent.live.thought
        if !text.isEmpty { AgentThought(text: AgentText.tail(text, limit: Self.shown)).transition(.identity) }
    }
}

private struct AgentStatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Сжатие показано своей сценой вместо строки хода.
        let phase = model.agent.squeezing == nil ? model.agent.live.phase : nil
        ZStack(alignment: .leading) {
            AgentSqueezing()
            if let phase { line(phase).transition(.asymmetric(insertion: .opacity, removal: .identity)) }
        }
        .animation(AgentMotion.appear, value: phase == nil)
    }

    private func line(_ phase: String) -> some View {
        HStack(spacing: FeedMetrics.statusSpacing) {
                MoonIndicator(size: FeedMetrics.statusLine)
                ZStack(alignment: .leading) {
                    WaveText(text: phase)
                        .id(phase)
                        .transition(StatusSwap.transition)
                }
                .clipped()
                .animation(StatusSwap.animation, value: phase)
            }
            .frame(height: FeedMetrics.statusLine)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("agent.status")
    }
}

struct AgentNote: View {
    let text: String
    var bad = false

    var body: some View {
        Text(text)
            .font(.system(size: TextSize.caption))
            .foregroundStyle(bad ? Theme.danger : Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentBlockView: View {
    @Environment(AppModel.self) private var model
    let block: AgentBlock
    let last: Bool

    var body: some View {
        switch block {
        case .steps(_, let steps): AgentSteps(steps: steps, last: last)
        case .item(let item): content(item)
        }
    }

    @ViewBuilder
    private func content(_ item: AgentItem) -> some View {
        switch item.kind {
        case "user": AgentUserMessage(item: item)
        // Одна часть — один вид: по нему меряется место части (`AgentPrependMark`).
        case "text":
            VStack(alignment: .leading, spacing: 18) {
                MarkdownView(blocks: model.agent.markdown(item)).environment(\.agentVisual, model.agent.visual(item))
                if !item.pictures.isEmpty { AgentPictures(blobs: item.pictures) }
            }
        case "findings":
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(item.findings.enumerated()), id: \.offset) { _, finding in AgentFindingView(finding: finding) }
            }
        case "summary":
            let agent = model.agent
            AgentSummary(item: item, live: agent.squeezed.flatMap { $0.item == item.id ? $0.from : nil })
        case "question":
            if item.state == "run" { AgentAskForm(item: item, saved: model.agent.replies[model.agent.replyKey(item)]) } else { answered(item) }
        case "reasoning": AgentThought(text: item.text)
        case "end": AgentTurnEnd(item: item)
        case "note": AgentNote(text: item.text, bad: item.bad)
        default: EmptyView()
        }
    }

    private func answered(_ item: AgentItem) -> some View {
        let answers = AgentText.answers(item)
        let lines = item.questions.enumerated().map { index, asked in
            asked.question + " — " + (answers.indices.contains(index) && !answers[index].isEmpty ? answers[index] : "без ответа")
        }
        return AgentNote(text: lines.joined(separator: "\n"))
    }
}

/// Находка проверки: важность и место, суть, затем когда она проявится.
private struct AgentFindingView: View {
    let finding: AgentFinding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let level = finding.level {
                    Text(level).foregroundStyle(finding.severity == "important" ? Theme.danger : Theme.muted).fixedSize()
                }
                Text(finding.place).foregroundStyle(Theme.muted).truncationMode(.middle)
            }
            .font(.system(size: TextSize.caption))
            .lineLimit(1)
            Text(finding.summary)
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !finding.scenario.isEmpty { AgentNote(text: finding.scenario) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Файл сообщения: нажатие скачивает его с ПК.
private struct AgentAttachment: View {
    @Environment(AppModel.self) private var model
    let file: AgentGiven

    var body: some View {
        let busy = model.agent.fetching.contains(file.id)
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            Task { await model.agent.openFile(file) }
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    LineIcon("doc.text", size: IconSize.inline).opacity(busy ? 0 : 1)
                    if busy { MoonIndicator(size: 16) }
                }
                Text(file.name).font(.system(size: TextSize.note)).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(Theme.ink)
            .padding(12)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(file.id.isEmpty || busy)
        .accessibilityIdentifier("agent.attachment")
    }
}

private struct AgentUserMessage: View {
    @State private var editing = false
    @State private var edited = ""
    @State private var rewindSession: String?
    @State private var editingSession: String?
    @Environment(AppModel.self) private var model
    let item: AgentItem

    var body: some View {
        let agent = model.agent
        let words = AgentText.userWords(item.text)
        VStack(alignment: .trailing, spacing: 8) {
            if !item.pictures.isEmpty { AgentPictures(blobs: item.pictures) }
            ForEach(Array(item.attachments.enumerated()), id: \.offset) { _, file in AgentAttachment(file: file) }
            if !words.isEmpty {
                Text(words)
                    .font(.system(size: TextSize.reading))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
            }
        }
        .contextMenu {
            if !words.isEmpty { Button("Скопировать", icon: "doc.on.doc") { UIPasteboard.general.string = words } }
            if item.editable {
                Button("Изменить в новой ветке", icon: "pencil") {
                    edited = words
                    editingSession = agent.session
                    editing = true
                }
                .disabled(!agent.ready || agent.busy)
            }
            Button("Новая ветка отсюда", icon: "arrow.triangle.branch") { Task { await agent.fork(at: item.number) } }
                .disabled(!agent.ready || agent.busy)
            if item.rewind {
                Button("Вернуться к сообщению", icon: "clock") { rewindSession = agent.session }
                    .disabled(!agent.ready || agent.busy)
            }
        }
        .sheet(isPresented: $editing) {
            VStack {
                SheetHeader(title: "Изменить в новой ветке")
                TextEditor(text: $edited).scrollContentBackground(.hidden)
                    .foregroundStyle(Theme.ink).padding(.horizontal, 16)
                Button("Отправить в новой ветке") {
                    let value = edited
                    editing = false
                    Task {
                        if editingSession == agent.session { await agent.fork(at: item.number, edited: value) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !agent.ready || agent.busy)
                .padding(.bottom, 18)
            }
            .interactiveDismissDisabled(edited != words)
            .presentationBackground(Theme.sheet)
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Вернуться к состоянию до сообщения?",
                            isPresented: Binding(get: { rewindSession != nil }, set: { if !$0 { rewindSession = nil } }),
                            titleVisibility: .visible, presenting: rewindSession) { session in
            Button("Только разговор", role: .destructive) {
                Task { await agent.rewind(item, conversation: true, files: false, expected: session) }
            }
            Button("Только файлы", role: .destructive) {
                Task { await agent.rewind(item, conversation: false, files: true, expected: session) }
            }
            Button("Разговор и файлы", role: .destructive) {
                Task { await agent.rewind(item, conversation: true, files: true, expected: session) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Восстановление файлов отменит правки агента с этого сообщения. При возврате разговора последующие ответы исчезнут из сессии.")
        }
        .padding(.leading, 44)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 8)
    }
}

/// Пересказ после сжатия контекста.
/// Строка, которая раскрывает то, что под ней.
struct AgentFoldRow: View {
    let symbol: String
    let title: String
    var detail = ""
    var bad = false
    var added = 0
    var removed = 0
    var mono = false
    /// Шаг идёт: строка ярче остальных.
    var active = false
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            AgentMotion.unfold(action)
        } label: {
            HStack(spacing: 8) {
                LineIcon(symbol, size: IconSize.inline)
                    .foregroundStyle(bad ? Theme.danger : active ? Theme.ink : Theme.subtle)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: mono ? TextSize.caption : TextSize.note, design: mono ? .monospaced : .default))
                    .foregroundStyle(active ? Theme.ink : Theme.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                AgentCounts(added: added, removed: removed)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(bad ? Theme.danger : Theme.subtle)
                        .lineLimit(1)
                }
                LineIcon("chevron.right", size: IconSize.badge, weight: .semibold)
                    .foregroundStyle(Theme.subtle)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .animation(AgentMotion.appear, value: active)
            .frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

private struct AgentCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 5) {
            if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(Theme.ready) }
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(Theme.danger) }
        }
        .font(.system(size: TextSize.caption).monospacedDigit())
        .fixedSize()
    }
}

/// Подряд идущие шаги — одна строка с итогом; идущий шаг виден под ней сразу.
private struct AgentSteps: View {
    @Environment(AppModel.self) private var model
    let steps: [AgentItem]
    /// Блок в конце ленты.
    let last: Bool
    @State private var open = false
    /// Сколько строк раскрытого блока построено: сотни сразу съедали начало раскрытия.
    @State private var built = 0
    private static let portion = 24

    var body: some View {
        // Между шагами идущего вызова нет: прежний остаётся на месте, иначе конец ленты прыгал бы на каждом шаге.
        let active = steps.last { $0.running } ?? (last && model.agent.busy && model.agent.live.phase != nil ? steps.last : nil)
        let failed = steps.filter { $0.failure != nil }.count
        let files = steps.flatMap(\.files)
        let summary = AgentText.summary(steps)
        VStack(alignment: .leading, spacing: 0) {
            if steps.count == 1, let step = steps.first {
                AgentStep(step: step)
            } else {
                AgentFoldRow(symbol: "checklist", title: summary.isEmpty ? "Шаги" : summary,
                             detail: failed > 0 ? "ошибок: \(failed)" : "",
                             added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed }, open: open) { open.toggle() }
                if open {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(steps.prefix(max(built, Self.portion))) { AgentStep(step: $0) }
                    }
                    .padding(.leading, 28)
                    .task { await build() }
                    .onDisappear { built = 0 }
                    .transition(.opacity)
                } else if let active {
                    // Смена шага — растворением на том же месте.
                    ZStack(alignment: .topLeading) {
                        AgentStep(step: active)
                            .id(active.id)
                            .transition(.opacity)
                    }
                    .animation(AgentMotion.appear, value: active.id)
                    .padding(.leading, 28)
                    .transition(.opacity)
                }
                if !open {
                    let pictures = steps.filter { $0.id != active?.id }.flatMap(\.pictures)
                    if !pictures.isEmpty { AgentPictures(blobs: pictures) }
                }
            }
        }
        .onAppear { if model.preview == .agentSteps { open = true } }
    }

    /// Остальные строки встают порциями, когда раскрытие доиграло: они ниже края экрана.
    private func build() async {
        if steps.count > Self.portion { try? await Task.sleep(for: .milliseconds(320)) }
        while !Task.isCancelled, max(built, Self.portion) < steps.count {
            built = max(built, Self.portion) + Self.portion
            try? await Task.sleep(for: .milliseconds(32))
        }
        // Пришедшие позже шаги встают сразу.
        if !Task.isCancelled { built = .max }
    }
}

private struct AgentStep: View {
    @Environment(AppModel.self) private var model
    let step: AgentItem
    /// Что выбрали рукой; без этого шаг раскрывает подробная лента.
    @State private var choice: Bool?

    var body: some View {
        let failure = step.failure
        let open = choice ?? model.agent.detailed
        VStack(alignment: .leading, spacing: 6) {
            AgentFoldRow(symbol: failure == nil ? step.symbol : "exclamationmark.triangle", title: step.title, detail: failure ?? step.time,
                         bad: failure != nil, added: step.files.reduce(0) { $0 + $1.added }, removed: step.files.reduce(0) { $0 + $1.removed },
                         mono: !step.command.isEmpty && step.title.lowercased() != step.note.lowercased(), active: step.running, open: open) { choice = !open }
            if step.running, !open { AgentTail(id: step.id, helper: step.isHelper, lines: 3, delay: 1).transition(.opacity) }
            if open { details(failure).transition(.opacity) }
            if !step.pictures.isEmpty { AgentPictures(blobs: step.pictures) }
        }
        .animation(AgentMotion.appear, value: step.running)
    }

    /// Раскрытое лентой показывает немного: шагов на экране много. Рукой — всё.
    private func details(_ failure: String?) -> some View {
        let whole = choice == true
        return VStack(alignment: .leading, spacing: 6) {
                if !step.command.isEmpty { AgentCode(text: step.command) }
                else if !step.target.isEmpty { AgentNote(text: step.target) }
                ForEach(step.files) { AgentDiff(file: $0, shown: whole ? AgentDiff.most : AgentBudget.glanceRows) }
                if step.moved.count == 2 { AgentNote(text: step.moved[0] + " → " + step.moved[1]) }
                if step.running {
                    AgentTail(id: step.id, helper: step.isHelper, lines: whole ? 40 : 12)
                } else if !step.printed.isEmpty, step.files.isEmpty || failure != nil || !step.command.isEmpty {
                    AgentCode(text: AgentText.tail(step.isHelper ? AgentText.helperSteps(step.printed) : step.printed,
                                                   limit: whole ? 6000 : AgentBudget.glanceText))
                }
        }
        .padding(.bottom, 8)
    }
}

/// Последние строки идущей команды.
private struct AgentTail: View {
    @Environment(AppModel.self) private var model
    let id: String
    let helper: Bool
    let lines: Int
    /// Быстрая команда кончается раньше, чем её вывод успел бы мелькнуть.
    var delay = 0.0
    @State private var late = false

    var body: some View {
        let raw = model.agent.live.outputs[id] ?? ""
        let text = helper ? AgentText.helperSteps(raw) : raw
        let shown = !text.isEmpty && (late || delay == 0)
        ZStack(alignment: .topLeading) {
            if shown { AgentCode(text: AgentText.lastLines(text, lines)).transition(.opacity) }
        }
        .animation(AgentMotion.appear, value: shown)
        .task {
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { late = true }
        }
    }
}

private struct AgentCode: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .font(.system(size: TextSize.caption, design: .monospaced))
                .foregroundStyle(Theme.caption)
                .textSelection(.enabled)
                .fixedSize()
                .padding(10)
                .noScrollToTop()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
    }
}

struct AgentDiff: View {
    let file: AgentFile
    static let most = 120
    var shown = AgentDiff.most
    @State private var paint = CodePaint()
    @State private var width: CGFloat = 0

    var body: some View {
        let rows = file.rows.prefix(shown)
        let texts = rows.map { $0?.text ?? "" }
        let hidden = file.more + file.rows.count - rows.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(file.path)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if file.what == "created" { Text("создан").foregroundStyle(Theme.ready) }
                if file.what == "deleted" { Text("удалён").foregroundStyle(Theme.danger) }
            }
            .font(.system(size: TextSize.caption))
            if !rows.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    // Сетка: подложка строк — во всю ширину самой длинной.
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            GridRow { line(row, painted: paint.piece(index, texts[index])) }
                        }
                        if hidden > 0 {
                            GridRow { Text("… ещё строк: \(hidden)").foregroundStyle(Theme.subtle).padding(.horizontal, 10) }
                        }
                    }
                    .font(.system(size: TextSize.caption, design: .monospaced))
                    .padding(.vertical, 8)
                    .noScrollToTop()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.fill)
                .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .onChange(of: texts, initial: true) { _, texts in paint.paint(texts, CodeLanguage.of(path: file.path)) }
            }
        }
    }

    @ViewBuilder
    private func line(_ row: AgentFile.Row?, painted: AttributedString?) -> some View {
        if let row {
            let tint: Color? = row.mark == "+" ? Theme.ready : row.mark == "-" ? Theme.danger : nil
            let place = "\(row.number)".padding(toLength: 5, withPad: " ", startingAt: 0) + (row.mark.isEmpty ? " " : row.mark) + " "
            (Text(verbatim: place).foregroundStyle(tint ?? Theme.subtle) + Text(painted ?? AttributedString(row.text)))
                .foregroundStyle(Theme.ink)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(minWidth: width, maxWidth: .infinity, alignment: .leading)
                .background((tint ?? .clear).opacity(0.13))
        } else {
            Text("…").foregroundStyle(Theme.subtle).padding(.horizontal, 10)
        }
    }
}

/// Конец хода: что изменено, «Откатить», копирование ответа и ветка.
private struct AgentTurnEnd: View {
    @Environment(AppModel.self) private var model
    let item: AgentItem
    @State private var opened: Set<String> = []
    @State private var undoing = false

    var body: some View {
        let agent = model.agent
        let stopped = item.text.hasPrefix("Остановлено.")
        let answer = agent.answer(before: item.id)
        VStack(alignment: .leading, spacing: 8) {
            if item.text != "Готово." { AgentNote(text: stopped ? "Остановлено" : item.text, bad: item.bad && !stopped) }
            if !item.files.isEmpty { changes }
            if item.bad, agent.canContinue(item) {
                Button("Продолжить") {
                    guard !DrawerSwipe.blocksTaps else { return }
                    Task { await agent.resumeTurn() }
                }
                .disabled(!agent.ready || agent.busy)
            }
            HStack(spacing: 4) {
                if !answer.isEmpty { CopyButton(text: answer, label: "Скопировать ответ", compact: true) }
                Button {
                    guard !DrawerSwipe.blocksTaps else { return }
                    Task { await agent.fork(at: item.number) }
                } label: {
                    LineIcon("arrow.triangle.branch", size: IconSize.inline)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(!agent.ready || agent.busy)
                .accessibilityLabel("Новая ветка отсюда")
            }
            .padding(.leading, -8)
        }
    }

    private var changes: some View {
        let agent = model.agent
        let undoable = !item.undone && item.turn != nil && item.turn == agent.undoTurn
        let foreign = undoable ? agent.foreignFiles(after: item.id) : nil
        return SettingsCard {
            ForEach(Array(item.files.enumerated()), id: \.offset) { index, file in
                if index > 0 { CardDivider() }
                VStack(alignment: .leading, spacing: 6) {
                    AgentFoldRow(symbol: file.what == "created" ? "doc.badge.plus" : file.what == "deleted" ? "trash" : "pencil",
                                 title: file.name, added: file.added, removed: file.removed, open: opened.contains(file.path)) {
                        if opened.remove(file.path) == nil { opened.insert(file.path) }
                    }
                    if opened.contains(file.path) { AgentDiff(file: file).padding(.bottom, 10).transition(.opacity) }
                }
                .padding(.horizontal, 12)
            }
            if item.undone {
                CardDivider()
                AgentNote(text: "Правки отменены").padding(12)
            } else if undoable {
                CardDivider()
                Button { if !DrawerSwipe.blocksTaps { undoing = true } } label: {
                    Text(foreign == nil ? "Откатить" : "Всё равно откатить")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                .disabled(!agent.ready || agent.busy)
                .accessibilityIdentifier("agent.undo")
            }
        }
        .confirmationDialog("Откатить правки хода?", isPresented: $undoing, titleVisibility: .visible) {
            Button("Откатить", role: .destructive) { Task { await agent.undo(force: foreign != nil) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            if let foreign { Text("После хода изменены: \(foreign)") }
        }
    }
}

/// Действие, которое ждёт разрешения.
private struct AgentApproval: View {
    @Environment(AppModel.self) private var model
    let card: AgentCard
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(card.title).font(.system(size: TextSize.reading)).foregroundStyle(Theme.ink)
            if !card.command.isEmpty { AgentCode(text: card.command) }
            ForEach(card.files) { AgentDiff(file: $0) }
            HStack(spacing: 8) {
                Button("Разрешить") { answer(true) }
                    .buttonStyle(PillButtonStyle(fill: Theme.fillActive))
                    .accessibilityIdentifier("agent.approve")
                Button("Отклонить") { answer(false) }
                    .buttonStyle(PillButtonStyle(fill: Theme.fill))
            }
            .disabled(busy || !model.agent.ready)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).strokeBorder(Theme.line))
    }

    private func answer(_ approve: Bool) {
        guard !DrawerSwipe.blocksTaps else { return }
        busy = true
        Haptics.tap()
        Task {
            if await model.agent.answer(card, approve: approve) { Haptics.success() }
            busy = false
        }
    }
}

/// Вопрос модели: один ответ уходит сразу, несколько — кнопкой.
private struct AgentAskForm: View {
    @Environment(AppModel.self) private var model
    let item: AgentItem
    @State private var answers: [AgentReply]
    @State private var busy = false

    /// `saved` — недописанные ответы: они переживают уход в другой раздел или сессию.
    init(item: AgentItem, saved: [AgentReply]?) {
        self.item = item
        let kept = saved?.count == item.questions.count ? saved : nil
        _answers = State(initialValue: kept ?? item.questions.map { _ in AgentReply() })
    }

    private var single: Bool { item.questions.count == 1 && item.questions.first?.multiple == false }

    var body: some View {
        let complete = !answers.contains(where: \.isEmpty)
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(item.questions.enumerated()), id: \.offset) { index, asked in
                question(index, asked)
            }
            if !single || complete {
                Button("Ответить") { send(answers) }
                    .buttonStyle(PillButtonStyle(fill: Theme.fillActive))
                    .disabled(!complete)
                    .accessibilityIdentifier("agent.reply")
            }
        }
        .disabled(busy || !model.agent.ready)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).strokeBorder(Theme.line))
        .onChange(of: answers) { _, list in model.agent.replies[model.agent.replyKey(item)] = list }
    }

    private func question(_ index: Int, _ asked: AgentAsk) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(asked.question).font(.system(size: TextSize.reading)).foregroundStyle(Theme.ink)
            ForEach(Array(asked.options.enumerated()), id: \.offset) { option, title in
                let chosen = answers[index].choices.contains(option)
                Button { choose(index, option, multiple: asked.multiple) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: TextSize.reading)).foregroundStyle(Theme.ink)
                            if !asked.details[option].isEmpty {
                                Text(asked.details[option]).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                            }
                        }
                        Spacer(minLength: 0)
                        if chosen { SelectedMark() }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .background(chosen ? Theme.fillActive : Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .animation(.easeOut(duration: 0.15), value: chosen)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
            }
            TextField("Свой ответ", text: Binding(get: { answers[index].words }, set: { answers[index].words = $0 }), axis: .vertical)
                .font(.system(size: TextSize.reading))
                .foregroundStyle(Theme.ink)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
    }

    private func choose(_ index: Int, _ option: Int, multiple: Bool) {
        guard !DrawerSwipe.blocksTaps else { return }
        Haptics.selection()
        if single, answers[index].words.isEmpty {
            send([AgentReply(choices: [option])])
        } else if answers[index].choices.contains(option) {
            answers[index].choices.removeAll { $0 == option }
        } else {
            answers[index].choices = multiple ? answers[index].choices + [option] : [option]
        }
    }

    private func send(_ list: [AgentReply]) {
        busy = true
        Keyboard.hide()
        Task {
            if await model.agent.reply(item, list) { Haptics.success() }
            busy = false
        }
    }
}

private struct AgentPictures: View {
    let blobs: [String]

    var body: some View {
        let single = blobs.count == 1
        ScrollView(.horizontal, showsIndicators: false) {
            Group {
                if single, let blob = blobs.first { AgentPictureView(blob: blob, single: true).id(blob) } else {
                    // Ленивый ряд: снимков экрана в ходе бывают десятки.
                    LazyHStack(spacing: 8) {
                        ForEach(Array(blobs.enumerated()), id: \.offset) { _, blob in AgentPictureView(blob: blob, single: false).id(blob) }
                    }
                }
            }
            .noScrollToTop()
        }
        .frame(height: single ? nil : 132)
        .fixedSize(horizontal: single, vertical: false)
    }
}

private struct AgentPictureView: View {
    @Environment(AppModel.self) private var model
    let blob: String
    let single: Bool
    @State private var image: UIImage?
    @State private var probe = FrameProbe()
    @State private var failed = false
    @State private var retry = 0

    init(blob: String, single: Bool) {
        self.blob = blob
        self.single = single
        _image = State(initialValue: ImageStore.image(Self.key(blob)))
    }

    private static func key(_ blob: String) -> String { "agent:\(blob):t" }

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            if failed { retry += 1; return }
            guard let image else { return }
            Keyboard.hide()
            Task {
                // Оригинал лежит на диске: у каждой плитки в памяти он занимал бы мегабайты.
                guard let bytes = await model.agent.picture(blob) else { return Haptics.error() }
                model.viewer = ViewerItem(source: .agentPicture(blob, bytes),
                                          origin: ViewerOrigin(frame: probe.frame, cornerRadius: Radius.control, image: image,
                                                               place: { [probe] in probe.frame }))
            }
        } label: {
            Theme.fill
                .overlay {
                    if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
                    else if failed { Text("Повторить").foregroundStyle(Theme.muted) }
                    else { MoonIndicator(size: 24) }
                }
                .animation(AgentMotion.appear, value: image == nil)
                .frame(width: single ? 212 : 132, height: single ? 194 : 132)
                .frameProbe(probe)
                .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Открыть картинку")
        .accessibilityIdentifier("agent.picture")
        .task(id: retry) {
            guard image == nil else { return }
            failed = false
            guard let data = await model.agent.picture(blob) else { failed = !Task.isCancelled; return }
            let thumb = await Task.detached(priority: .utility) { ImageStore.downsample(data, maxPixel: 720) }.value
            guard !Task.isCancelled else { return }
            if let thumb { ImageStore.put(thumb, key: Self.key(blob)) }
            image = thumb
            failed = thumb == nil
        }
    }
}
