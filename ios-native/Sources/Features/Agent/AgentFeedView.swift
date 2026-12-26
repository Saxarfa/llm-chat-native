import SwiftUI

/// Лента сессии агента. Идёт за новым, пока человек сам у её конца.
struct AgentFeedView: View {
    @Environment(AppModel.self) private var model
    @State private var scroll = ScrollHolder()
    @State private var pace = AgentScrollPace()
    @State private var atBottom = true
    /// Сколько первых частей не построено: длинная сессия целиком не строится. Начало построенного запоминается: иначе каждая
    /// новая часть в конце убирала бы верхнюю, и лента прыгала бы у того, кто читает выше.
    @State private var hidden: Int?
    /// Вход в сессию: текст проступает за 0,1 с, как в чате.
    @State private var entered = false

    private static let portion = 60
    private static let space = "agent-space"
    private static let bottomPad: CGFloat = 14

    var body: some View {
        let agent = model.agent
        let blocks = agent.blocks
        let shown = blocks[skip(blocks.count)...]
        GeometryReader { box in
            ScrollViewReader { proxy in
                ScrollView {
                    // Не ленивый столбец: у ленивого низ ленты обрезался (`docs/native-ios.md`).
                    column(blocks, Array(shown), proxy)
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
                    // У конца ленты лишнее сверху убирается порцией, у читающего выше — никогда.
                    guard pace.following, count - skip(count) > Self.portion * 2 else { return }
                    hidden = count - Self.portion
                    DispatchQueue.main.async { toEnd(animated: false) }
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
        }
        .accessibilityIdentifier("agent.feed")
    }

    private func column(_ blocks: [AgentBlock], _ shown: [AgentBlock], _ proxy: ScrollViewProxy) -> some View {
        let agent = model.agent
        return VStack(alignment: .leading, spacing: 18) {
            if shown.count < blocks.count {
                Button("Показать ранние") { earlier(shown.first?.id, proxy) }
                    .buttonStyle(PillButtonStyle(fill: Theme.fill))
                    .frame(maxWidth: .infinity)
            }
            ForEach(shown) { block in
                AgentBlockView(block: block)
                    .id(block.id)
                    .transition(Self.transition(block))
            }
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
        .animation(Theme.spring, value: agent.questions)
        .animation(AgentMotion.appear, value: blocks.count)
        .animation(AgentMotion.appear, value: agent.card)
        .animation(AgentMotion.appear, value: agent.failure)
        .opacity(entered ? 1 : 0)
        .animation(.easeOut(duration: 0.1), value: entered)
        .onAppear {
            hidden = skip(blocks.count)
            entered = true
        }
    }

    /// Частей могло стать меньше (вернулись к прежнему сообщению) — тогда снова видны последние.
    private func skip(_ count: Int) -> Int {
        guard let hidden, hidden < count else { return max(0, count - Self.portion) }
        return hidden
    }

    /// Свой вопрос поднимается от поля ввода, как в чате; готовый ответ сменяет живой без движения.
    private static func transition(_ block: AgentBlock) -> AnyTransition {
        guard case .item(let item) = block else { return .asymmetric(insertion: .opacity, removal: .identity) }
        switch item.kind {
        case "user": return .asymmetric(insertion: .opacity.combined(with: .offset(y: 220)), removal: .identity)
        case "question": return AgentMotion.card
        case "text": return .identity
        default: return .asymmetric(insertion: .opacity, removal: .identity)
        }
    }

    private func moved(_ edge: CGFloat) {
        guard let view = scroll.view else { return }
        let gap = edge + Self.bottomPad - (view.bounds.height - view.adjustedContentInset.bottom)
        let offset = view.contentOffset.y
        let rising = offset < pace.offset - 0.01
        pace.offset = offset
        let near = gap < 80
        if near || Date() >= pace.jumpUntil, near != atBottom { atBottom = near }
        if view.isTracking || view.isDecelerating {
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
        if animated { pace.jumpUntil = Date().addingTimeInterval(0.35) }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: bottom), animated: animated)
    }

    /// Ранние части встают сверху, а верхняя видимая остаётся на месте.
    private func earlier(_ id: String?, _ proxy: ScrollViewProxy) {
        Haptics.tap()
        pace.following = false
        pace.jumpUntil = Date().addingTimeInterval(0.4)
        hidden = max(0, skip(model.agent.blocks.count) - Self.portion)
        guard let id else { return }
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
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
    var jumpUntil = Date.distantPast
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

private struct AgentStatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let phase = model.agent.live.phase
        ZStack(alignment: .leading) {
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

    var body: some View {
        switch block {
        case .steps(_, let steps): AgentSteps(steps: steps)
        case .item(let item): content(item)
        }
    }

    @ViewBuilder
    private func content(_ item: AgentItem) -> some View {
        switch item.kind {
        case "user": AgentUserMessage(item: item)
        case "text":
            MarkdownView(blocks: model.agent.markdown(item))
            if !item.pictures.isEmpty { AgentPictures(blobs: item.pictures) }
        case "findings":
            ForEach(Array(item.findings.enumerated()), id: \.offset) { _, finding in
                AgentNote(text: finding, bad: false)
            }
        case "summary": AgentSummary(item: item)
        case "question":
            if item.state == "run" { AgentAskForm(item: item) } else { answered(item) }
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
            ForEach(Array(item.attachments.enumerated()), id: \.offset) { _, file in
                Label(file.name, line: "doc.text", size: IconSize.inline)
                    .font(.system(size: TextSize.note)).foregroundStyle(Theme.ink)
                    .lineLimit(1).truncationMode(.middle).padding(12)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
            }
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
                .disabled(edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || agent.busy)
                .padding(.bottom, 18)
            }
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
private struct AgentSummary: View {
    @Environment(AppModel.self) private var model
    let item: AgentItem
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentFoldRow(symbol: "arrow.down.right.and.arrow.up.left", title: "Контекст сжат", open: open) { open.toggle() }
            if open { MarkdownView(blocks: model.agent.markdown(item)).transition(.opacity) }
        }
    }
}

/// Строка, которая раскрывает то, что под ней.
private struct AgentFoldRow: View {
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
    @State private var open = false

    var body: some View {
        let active = steps.last { $0.running }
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
                        ForEach(steps) { AgentStep(step: $0) }
                    }
                    .padding(.leading, 28)
                    .transition(.opacity)
                } else if let active {
                    AgentStep(step: active)
                        .id(active.id)
                        .padding(.leading, 28)
                        .transition(.opacity)
                }
                if !open {
                    let pictures = steps.filter { $0.id != active?.id }.flatMap(\.pictures)
                    if !pictures.isEmpty { AgentPictures(blobs: pictures) }
                }
            }
        }
        .animation(AgentMotion.appear, value: open)
        .onAppear { if model.preview == .agentSteps { open = true } }
    }
}

private struct AgentStep: View {
    @Environment(AppModel.self) private var model
    let step: AgentItem
    @State private var open = false

    var body: some View {
        let failure = step.failure
        VStack(alignment: .leading, spacing: 6) {
            AgentFoldRow(symbol: failure == nil ? step.symbol : "exclamationmark.triangle", title: step.title, detail: failure ?? step.time,
                         bad: failure != nil, added: step.files.reduce(0) { $0 + $1.added }, removed: step.files.reduce(0) { $0 + $1.removed },
                         mono: !step.command.isEmpty && step.title.lowercased() != step.note.lowercased(), active: step.running, open: open) { open.toggle() }
            if step.running, !open { AgentTail(id: step.id, helper: step.isHelper, lines: 3, delay: 1).transition(.opacity) }
            if open { details(failure).transition(.opacity) }
            if !step.pictures.isEmpty { AgentPictures(blobs: step.pictures) }
        }
        .animation(AgentMotion.appear, value: step.running)
    }

    private func details(_ failure: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
                if !step.command.isEmpty { AgentCode(text: step.command) }
                else if !step.target.isEmpty { AgentNote(text: step.target) }
                ForEach(step.files) { AgentDiff(file: $0) }
                if step.moved.count == 2 { AgentNote(text: step.moved[0] + " → " + step.moved[1]) }
                if step.running {
                    AgentTail(id: step.id, helper: step.isHelper, lines: 40)
                } else if !step.printed.isEmpty, step.files.isEmpty || failure != nil || !step.command.isEmpty {
                    AgentCode(text: AgentText.tail(step.isHelper ? AgentText.helperSteps(step.printed) : step.printed))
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
        .modifier(DrawerFreeZone())
    }
}

private struct AgentDiff: View {
    let file: AgentFile
    private static let shown = 120

    var body: some View {
        let rows = file.rows.prefix(Self.shown)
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
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in line(row) }
                        if hidden > 0 { Text("… ещё строк: \(hidden)").foregroundStyle(Theme.subtle) }
                    }
                    .font(.system(size: TextSize.caption, design: .monospaced))
                    .padding(10)
                    .noScrollToTop()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .modifier(DrawerFreeZone())
            }
        }
    }

    @ViewBuilder
    private func line(_ row: AgentFile.Row?) -> some View {
        if let row {
            Text(verbatim: "\(row.number)".padding(toLength: 5, withPad: " ", startingAt: 0) + (row.mark.isEmpty ? " " : row.mark) + " " + row.text)
                .foregroundStyle(row.mark == "+" ? Theme.ready : row.mark == "-" ? Theme.danger : Theme.caption)
                .fixedSize()
        } else {
            Text("…").foregroundStyle(Theme.subtle)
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
                Button("Продолжить") { Task { await agent.resumeTurn() } }
                    .disabled(!agent.ready || agent.busy)
            }
            HStack(spacing: 4) {
                if !answer.isEmpty { CopyButton(text: answer, label: "Скопировать ответ", compact: true) }
                Button { Task { await agent.fork(at: item.number) } } label: {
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
        let undoable = !item.undone && item.turn != nil && item.turn == agent.status?.undoTurn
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
                Button { undoing = true } label: {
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

    init(item: AgentItem) {
        self.item = item
        _answers = State(initialValue: item.questions.map { _ in AgentReply() })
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(blobs.enumerated()), id: \.offset) { _, blob in AgentPictureView(blob: blob, single: blobs.count == 1).id(blob) }
            }
            .noScrollToTop()
        }
        .fixedSize(horizontal: blobs.count == 1, vertical: false)
        .modifier(DrawerFreeZone(leadingGap: 30))
    }
}

private struct AgentPictureView: View {
    @Environment(AppModel.self) private var model
    let blob: String
    let single: Bool
    @State private var image: UIImage?
    @State private var bytes: Data?
    @State private var probe = FrameProbe()
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            if failed { retry += 1; return }
            guard let bytes, let image else { return }
            Keyboard.hide()
            model.viewer = ViewerItem(source: .agentPicture(blob, bytes),
                                      origin: ViewerOrigin(frame: probe.frame, cornerRadius: Radius.control, image: image))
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
            bytes = data
            image = thumb
            failed = thumb == nil
        }
    }
}
