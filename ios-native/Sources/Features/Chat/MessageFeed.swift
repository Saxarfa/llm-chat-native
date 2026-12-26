import AVFoundation
import QuickLook
import SwiftUI
import UIKit

/// Лента сообщений открытого чата. Открывается у последнего сообщения.
///
/// Отправка — как у Claude (решение пользователя 18.11.2026: «ответ идёт и тянет меня с собой… когда
/// генерация закончилась, меня выкинуло в другую часть чата»): свой вопрос встаёт к верху экрана, ответ
/// растёт под ним, а лента стоит. Пока ответ короче экрана, под ним держится пустое место (`room`), чтобы
/// вопрос мог стоять у верха. За новым текстом лента идёт, только если человек сам долистал до конца
/// ответа или нажал «вниз» (`following`).
struct MessageFeed: View {
    @Environment(AppModel.self) private var model
    /// Низ ленты на экране или рядом: кнопка «вниз» не нужна.
    @State private var atBottom = true
    /// Лента идёт за новым текстом. Меняет её только сам человек: долистал до конца ответа — да,
    /// ушёл выше — нет, нажал «вниз» — да. Свой отправленный вопрос — нет.
    @State private var following = true
    /// Сообщение над только что отправленным вопросом: по его низу считается, где стоит вопрос
    /// (сам вопрос въезжает снизу со сдвигом, и его рамка на это время врёт).
    @State private var pinBaseID: String?
    /// Низ этого сообщения в координатах ленты.
    @State private var pinBase: CGFloat?
    /// Вопрос ещё надо поднять к верху — как только посчитано место под ним.
    @State private var pinPending = false
    /// Низ последнего сообщения в координатах ленты.
    @State private var bottomEdge: CGFloat = 0
    /// Пустое место под ответом: без него короткий ответ не дал бы вопросу встать к верху.
    @State private var room: CGFloat = 0
    /// Сколько первых сообщений сессии не построено. При входе строится конец переписки высотой около двух экранов
    /// (`FeedBudget`), а ранние сообщения лента достраивает сама, когда до верха остаётся полтора экрана
    /// (`loadEarlier`). nil — до первого показа: число считается по бюджету.
    @State private var hidden: Int?
    @State private var earlier = EarlierLoad()
    @State private var touch = TouchClock()
    @State private var scroll = ScrollHolder()
    /// Вход в готовый чат («Проявление ленты», `FeedEntrance`). `entered` — вход начат, `enterAnimated` — с
    /// движением (без него, если чат открылся прямо с идущим ответом: там вопрос поднимается от поля ввода).
    @State private var entered = false
    @State private var enterAnimated = false

    private static let bottomID = "feed-bottom"
    private static let space = "feed-space"
    /// Свой столбец ленты: место сообщения в нём не зависит от прокрутки (`PrependMark`).
    private static let column = "feed-column"
    /// Отступы столбца ленты: между сообщениями (`FeedMetrics`), сверху (под шапкой) и снизу.
    private static let spacing = FeedMetrics.messageGap
    static let topPad: CGFloat = 20 + Theme.headerOverhang
    private static let bottomPad: CGFloat = 14

    /// Сколько в ленте своих вопросов: по этому числу анимируется появление нового.
    private var questions: Int {
        model.thread.reduce(0) { $0 + ($1.isUser ? 1 : 0) }
    }

    /// Нижний край видимой части ленты (над полем ввода и клавиатурой) в координатах ленты.
    private func visibleBottom(_ view: UIScrollView) -> CGFloat {
        view.bounds.height - view.adjustedContentInset.bottom
    }

    /// Ленту ведёт палец или она катится после него.
    private func userScrolling(_ view: UIScrollView) -> Bool {
        view.isTracking || view.isDecelerating || Date().timeIntervalSince(touch.last) < 0.3
    }

    /// Свой вопрос отправлен: он поднимется к верху экрана, лента за ответом не пойдёт.
    private func pin(_ question: FeedMessage, in visible: [FeedMessage]) {
        following = false
        guard let index = visible.firstIndex(where: { $0.id == question.id }), index > 0 else {
            // Первый вопрос сессии и так стоит наверху.
            pinBaseID = nil
            pinBase = nil
            room = 0
            return
        }
        pinBaseID = visible[index - 1].id
        pinBase = nil
        pinPending = true
    }

    /// Место под ответом: сколько не хватает, чтобы вопрос мог стоять у верха экрана.
    /// Пока ответ растёт, место убывает на столько же — высота ленты не меняется и ничего не едет.
    private func layoutPin() {
        guard pinBaseID != nil, let base = pinBase, let view = scroll.view else {
            if room != 0 { room = 0 }
            return
        }
        let top = view.adjustedContentInset.top + Self.topPad
        let tail = bottomEdge - (base + Self.spacing)
        let need = max(0, (visibleBottom(view) - top) - tail - Self.bottomPad).rounded()
        if abs(need - room) > 0.5 { room = need }
        if pinPending {
            pinPending = false
            // После того как место под ответом попадёт в разметку.
            DispatchQueue.main.async { scrollToPin() }
        }
    }

    /// Поднимает вопрос к верху — туда, где стоит первое сообщение ленты.
    private func scrollToPin() {
        guard let view = scroll.view, let base = pinBase else { return }
        let top = view.adjustedContentInset.top + Self.topPad
        let shift = (base + Self.spacing) - top
        guard abs(shift) > 0.5 else { return }
        view.setContentOffset(view.contentOffset, animated: false)
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: view.contentOffset.y + shift), animated: true)
    }

    /// Низ ленты сдвинулся. Если человек сам у конца ответа — ведём ленту за текстом.
    private func bottomMoved(_ edge: CGFloat, box: CGSize) {
        bottomEdge = edge
        // Палец ведёт ленту или она катится после него: время для `userScrolling` — по самой прокрутке,
        // без отдельного жеста на ленте (он лишь дублировал `isTracking`).
        if let view = scroll.view, view.isTracking || view.isDecelerating {
            touch.last = Date()
            FeedMotion.last = touch.last
        }
        refreshBottom(box: box)
        layoutPin()
        guard let view = scroll.view else { return }
        let rising = trackGlide(view)
        loadEarlier()
        let gap = edge + Self.bottomPad - visibleBottom(view)
        if userScrolling(view) {
            // Решает только сам человек: у конца ответа — идём за текстом, выше или ниже — нет.
            if Date() >= touch.jumpUntil {
                let wanted = abs(gap) < 80
                if wanted != following { following = wanted }
            }
            return
        }
        // Во время перехода по «вниз» лента и так едет к концу — не перебиваем его анимацию.
        // «Следовать за ответом» можно выключить в настройках, общих с сайтом.
        guard following, (model.settings.shared["autoScroll"] as? Bool) != false,
              !pinPending, Date() >= touch.jumpUntil, gap > 0.5 else { return }
        if rising {
            // Низ ушёл не оттого, что ответ вырос: ленту повели вверх без пальца — нажали на часы. Раньше она тут же
            // возвращалась к концу ответа и обрывала прокрутку к началу (0.17.6: «двигает вверх и всё»). Дальше
            // за текстом не идём — как если бы человек отлистал сам; сдвиг в пару точек этого ещё не значит.
            if earlier.glide >= 12 { following = false }
            return
        }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: view.contentOffset.y + gap), animated: false)
    }

    /// Лента на этом кадре сдвинулась вверх сама, без пальца, — так UIKit ведёт её к началу по нажатию на часы.
    /// Пройденное так подряд копится в `earlier.glide`. Смена нижнего отступа (клавиатура) — не такое движение.
    private func trackGlide(_ view: UIScrollView) -> Bool {
        let offset = view.contentOffset.y
        let inset = view.adjustedContentInset.bottom
        let delta = offset - earlier.lastOffset - FeedMotion.ownShift
        FeedMotion.ownShift = 0
        let sameInset = inset == earlier.lastInset
        let byHand = userScrolling(view)
        earlier.lastOffset = offset
        earlier.lastInset = inset
        if byHand || !sameInset || delta > 0.5 || Date.now.timeIntervalSince(earlier.lastMove) > 0.2 { earlier.glide = 0 }
        // Любой сдвиг вверх: первые кадры анимации UIKit короче полуточки, а при росте ответа
        // смещение не меняется вовсе.
        guard !byHand, sameInset, delta < -0.01 else { return false }
        earlier.glide -= delta
        earlier.lastMove = .now
        return true
    }

    /// Переписка выше видимой части ленты: её есть куда прокручивать.
    private func tallerThanScreen(_ view: UIScrollView) -> Bool {
        guard let end = contentEnd(view) else { return false }
        let inset = view.adjustedContentInset
        return end > view.bounds.height - inset.top - inset.bottom + 1
    }

    /// Нажатие на часы: UIKit довёл ленту до верха построенной части, а переписка начинается выше. Она достраивается
    /// вся — порциями до 40 сообщений, после каждой лента сдвигается на её высоту, и на экране ничего не меняется, —
    /// и лента едет дальше, к настоящему началу. Касание или смена сессии прерывают.
    private func goToStart() {
        guard !earlier.toStart else { return }
        earlier.toStart = true
        earlier.glide = 0
        let load = earlier
        let chat = model.activeChatID
        Task { @MainActor in
            defer { load.toStart = false }
            while let view = scroll.view, !view.isTracking, model.activeChatID == chat {
                let items = current.items
                let skip = Self.skip(hidden, items: items)
                guard skip > 0, skip < items.count else {
                    view.setContentOffset(CGPoint(x: view.contentOffset.x, y: -view.adjustedContentInset.top), animated: true)
                    return
                }
                let count = min(skip, 40)
                let anchor = items[skip].id
                load.anchor = anchor
                #if DEBUG
                HitchMeter.shared.mark("start:\(count)")
                #endif
                hidden = skip - count
                await load.settle(anchor)
            }
        }
    }

    /// Сколько первых сообщений не строить: запомненное число, но не больше, чем по бюджету для нынешней переписки
    /// (после смены ветки она могла стать короче).
    private static func skip(_ hidden: Int?, items: [FeedMessage]) -> Int {
        min(hidden ?? .max, FeedBudget.openingSkip(items))
    }

    /// Лента подошла к верху построенной части — достраивает порцию ранних сообщений (прежде — кнопка «Показать
    /// более ранние»). Пока ленту ведёт палец или она катится, порция встаёт сразу, а лента в том же кадре сдвигается
    /// на её высоту (`PrependMark`): на экране ничего не прыгает. Прокрутку к началу по часам UIKit ведёт своей
    /// анимацией, и сдвиг посреди неё затёрся бы — тогда порция ждёт, пока лента встанет. `settled` — повторная
    /// проверка после паузы.
    private func loadEarlier(settled: Bool = false) {
        // Прежняя порция ещё встаёт: новая поверх неё сбила бы сдвиг (`EarlierLoad.settle`).
        guard let view = scroll.view, !earlier.toStart, earlier.anchor == nil else { return }
        let items = current.items
        let skip = Self.skip(hidden, items: items)
        guard skip > 0, skip < items.count else { return }
        let fromTop = view.contentOffset.y + view.adjustedContentInset.top
        guard fromTop < max(view.bounds.height * 1.5, 900) else { return }
        let wait = earlier.notBefore.timeIntervalSinceNow
        // Лента сама, без пальца, доехала до самого верха построенной части — это прокрутка к началу по часам.
        if fromTop <= 0.5, earlier.glide >= 4, wait <= 0, !userScrolling(view), tallerThanScreen(view) {
            goToStart()
            return
        }
        let still = settled && wait <= 0 && view.contentOffset.y == earlier.offset
        guard (wait <= 0 && (view.isTracking || view.isDecelerating)) || still else {
            guard !earlier.checking else { return }
            earlier.checking = true
            earlier.offset = view.contentOffset.y
            let load = earlier
            let delay = max(wait, 0.15)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                load.checking = false
                loadEarlier(settled: true)
            }
            return
        }
        let count = FeedBudget.count(items, before: skip, budget: FeedBudget.portion, least: 2, most: 20)
        let load = earlier, anchor = items[skip].id
        load.anchor = anchor
        #if DEBUG
        HitchMeter.shared.mark("earlier:\(count)")
        #endif
        hidden = skip - count
        Task { @MainActor in await load.settle(anchor) }
    }

    /// Конец переписки на экране — кнопка «вниз» не нужна. Низ считается видимый — над полем ввода и
    /// клавиатурой: раньше бралась высота всей области, и с открытой клавиатурой конец ленты прятался под ней,
    /// а кнопки «вниз» не было (снимок ui-k5-thread-keyboard 0.16.4, аудит 20.11.2026).
    private func refreshBottom(box: CGSize) {
        let visible = scroll.view.map { visibleBottom($0) } ?? box.height
        let near = bottomEdge - visible < 80
        // Пока лента едет вниз по кнопке, кнопка не возвращается на полпути.
        if near || Date() >= touch.jumpUntil, near != atBottom { atBottom = near }
    }

    /// Низ переписки — низ последнего сообщения с отступом под ним — в координатах содержимого прокрутки.
    /// Считается по самому UIKit (подложка содержимого `ScrollViewCatcher`): запомненный из SwiftUI низ ленты
    /// (`bottomEdge`) отстаёт, пока лента едет, и при двух изменениях подряд (карточка ввода, затем клавиатура)
    /// лента не доезжала до конца (UI-тест сборки 0.16.5 (44), run 44641843961).
    private func contentEnd(_ view: UIScrollView) -> CGFloat? {
        guard let content = scroll.content, content.isDescendant(of: view) else { return nil }
        return content.convert(content.bounds, to: view).maxY - room
    }

    /// Видимый низ ленты поднялся или опустился: открылась клавиатура, раскрылась карточка ввода и обратно.
    /// Если конец переписки был на экране, он остаётся над полем ввода (как у Claude); если человек читал
    /// выше — лента стоит, а над полем появляется «вниз». `old`, `new` — высота видимой части до и после.
    private func visibleChanged(from old: CGFloat, to new: CGFloat, box: CGSize) {
        guard let view = scroll.view, let end = contentEnd(view) else {
            layoutPin()
            refreshBottom(box: box)
            return
        }
        let bottom = visibleBottom(view)
        let shrink = old - new
        // Был ли конец на экране до изменения: видимый низ тогда был ниже на `shrink`; порог — как у «вниз».
        let wasAtEnd = end - view.contentOffset.y - (bottom + shrink) < 80
        let target = end - bottom
        guard shrink > 0.5, wasAtEnd, !view.isTracking, !view.isDecelerating,
              target > view.contentOffset.y + 0.5 else {
            layoutPin()
            refreshBottom(box: box)
            return
        }
        // Смещение меняется сразу, а движется анимацией: следующее изменение (клавиатура после карточки)
        // считается уже от нового места.
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            view.contentOffset = CGPoint(x: view.contentOffset.x, y: target)
        }
        if !atBottom { atBottom = true }
        layoutPin()
    }

    /// Подводит ленту к найденному сообщению: строится переписка от него до конца, и оно встаёт к верху.
    private func reveal(_ target: SearchTarget?, items: [FeedMessage], proxy: ScrollViewProxy) {
        guard let target, target.chatID == model.activeChatID, let index = items.firstIndex(where: { $0.rawID == target.messageID }) else { return }
        model.searchTarget = nil
        following = false
        touch.jumpUntil = Date().addingTimeInterval(1)
        earlier.notBefore = .now.addingTimeInterval(1)
        let skip = Self.skip(hidden, items: items)
        if index < skip { hidden = max(0, index - 2) }
        let id = items[index].id
        Task { @MainActor in
            // Построенная часть должна попасть в разметку.
            try? await Task.sleep(for: .milliseconds(80))
            if let view = scroll.view { view.setContentOffset(view.contentOffset, animated: false) }
            proxy.scrollTo(id, anchor: .top)
            try? await Task.sleep(for: .milliseconds(120))
            proxy.scrollTo(id, anchor: .top)
        }
    }

    /// Кнопка «вниз». Через сам UIScrollView: остановка инерции и анимированный переход
    /// к низу надёжно перебивают текущую прокрутку (SwiftUI scrollTo во время инерции терялся).
    private func jumpToBottom(_ proxy: ScrollViewProxy) {
        Haptics.tap()
        atBottom = true
        following = true
        touch.jumpUntil = Date().addingTimeInterval(0.6)
        guard let view = scroll.view else {
            withAnimation(Theme.spring) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            return
        }
        let inset = view.adjustedContentInset
        let bottom = max(-inset.top, view.contentSize.height - view.bounds.height + inset.bottom)
        view.setContentOffset(view.contentOffset, animated: false)
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: bottom), animated: true)
    }

    /// Что показывать: ленту открытого чата, а пока она не подставлена — копию из кэша.
    /// Так при переходе в другой чат сразу видна переписка, без мигания «загрузки».
    private var current: (state: AppModel.ThreadState, items: [FeedMessage]) {
        if model.threadChatID == model.activeChatID { return (model.threadState, model.thread) }
        if let id = model.activeChatID, let cached = model.threadCache[id] { return (.loaded, cached) }
        return (.loading, [])
    }

    var body: some View {
        let live = model.activeLive
        // Дописанный ответ стоит на месте живого, пока лента не получит сохранённое сообщение.
        let shownLive = live ?? model.activeSettling
        let snapshot = current
        let items = snapshot.items
        switch snapshot.state {
        case .idle, .loading:
            DelayedSpinner()
        case .failed(let message):
            FeedNotice(text: message, actionTitle: "Повторить") {
                Task { await model.loadThread() }
            }
        case .loaded:
            if items.isEmpty && shownLive == nil {
                FeedNotice(text: "В этой сессии пока нет сообщений.", actionTitle: nil, action: {})
            } else {
                let skip = Self.skip(hidden, items: items)
                let visible = items[skip...]
                GeometryReader { box in
                    ScrollViewReader { proxy in
                        ScrollView {
                            // Обычный (не ленивый) столбец: у ленивого высота содержимого
                            // оценивается приблизительно, из-за чего низ ленты обрезался.
                            // Чтобы длинная сессия не строилась целиком, построен только её конец,
                            // а ранние сообщения достраиваются у верха (`loadEarlier`).
                            VStack(alignment: .leading, spacing: Self.spacing) {
                                ForEach(visible) { message in
                                    // Первое сообщение до подгрузки ранних: по его новому месту лента сдвигается.
                                    let mark = PrependMark(id: message.id, load: message.id == earlier.anchor ? earlier : nil,
                                                           scroll: scroll, space: Self.column)
                                    if message.isUser {
                                        UserMessageView(message: message, canEdit: live == nil)
                                            .id(message.id)
                                            // Вопрос поднимается от поля ввода на своё место.
                                            .transition(.asymmetric(
                                                insertion: .opacity.combined(with: .offset(y: 220)),
                                                removal: .identity))
                                            .modifier(PinMark(active: message.id == pinBaseID, space: Self.space))
                                            .modifier(mark)
                                    } else if message.rawID != shownLive?.replacingID {
                                        // Перегенерируемый ответ на время заменяет живая строка.
                                        AssistantMessageView(message: message, canRegenerate: live == nil)
                                            .id(message.id)
                                            .transition(.identity)
                                            .modifier(PinMark(active: message.id == pinBaseID, space: Self.space))
                                            .modifier(mark)
                                    }
                                }
                                if let shownLive {
                                    // Та же ветка и для дописанного ответа: строка не пересоздаётся, раскрытые
                                    // размышления не сворачиваются.
                                    LiveAnswerView(live: shownLive, done: live == nil)
                                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                                } else if let last = items.last, !last.isUser {
                                    // Варианты продолжения — как на сайте, если они не выключены в его настройках.
                                    // Ряд значков ответа заходит в промежуток на `FeedMetrics.actionsOverlap` — подсказки
                                    // и полоса ниже отсчитываются от самих значков.
                                    let suggestions = !last.suggestions.isEmpty
                                        && (model.settings.shared["chatSuggestions"] as? Bool) != false
                                        && model.activeChat?.temporary != true
                                    if suggestions {
                                        SuggestionsView(messageID: last.rawID, items: last.suggestions)
                                            .padding(.top, FeedMetrics.actionsOverlap - 8)
                                            .transition(.opacity)
                                    }
                                    Text("Selene может ошибаться. Проверяйте важную информацию.")
                                        .font(.system(size: TextSize.caption))
                                        .foregroundStyle(Theme.muted)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.top, suggestions ? 8 : FeedMetrics.actionsOverlap)
                                        .padding(.bottom, 12)
                                        .transition(.opacity)
                                }
                                Color.clear
                                    .frame(height: 1)
                                    .background(GeometryReader { mark in
                                        Color.clear.preference(key: BottomEdgeKey.self,
                                                               value: mark.frame(in: .named(Self.space)).maxY)
                                    })
                                    .id(Self.bottomID)
                            }
                            .coordinateSpace(name: Self.column)
                            .modifier(FeedEntrance(entered: entered, animated: enterAnimated))
                            .padding(.horizontal, 15)
                            .padding(.top, Self.topPad)
                            // Под ответом — место, чтобы свой вопрос мог встать к верху экрана (`room`).
                            .padding(.bottom, Self.bottomPad + room)
                            .background(ScrollViewCatcher(holder: scroll))
                            // Короткий чат начинается сверху, а не прижимается к полю ввода.
                            .frame(minHeight: box.size.height, alignment: .top)
                            // Анимация — только когда добавился свой вопрос, а не при дописанном ответе.
                            .animation(Theme.spring, value: questions)
                            .onAppear {
                                guard !entered else { return }
                                // Построенная часть запоминается: новые сообщения в конце не сдвигают её начало.
                                if hidden == nil { hidden = skip }
                                // Ранние сообщения — не раньше, чем доиграет вход в сессию.
                                earlier.notBefore = .now.addingTimeInterval(0.4)
                                // Въезд — только при входе в чат: при возврате в тот же чат из студии
                                // или «Недавних» лента создаётся заново, но сообщения стоят сразу.
                                let fresh = FeedEntry.lastChat != model.activeChatID
                                FeedEntry.lastChat = model.activeChatID
                                // Снимки — без въезда; сцена замера (`longThread`) — как в жизни.
                                enterAnimated = fresh && live == nil && (model.preview == nil || model.preview == .longThread)
                                entered = true
                                if model.preview == .threadTop { following = false }
                            }
                        }
                        .coordinateSpace(name: Self.space)
                        // Только при открытии: «держать низ» при любом росте ленты тянуло читающего
                        // за ответом (так `defaultScrollAnchor` без роли ведёт себя с iOS 18).
                        .modifier(InitialScrollAnchor(anchor: model.preview == .threadTop ? .top : .bottom))
                        .scrollDismissesKeyboard(.interactively)
                        // Замыкания `onPreferenceChange` не привязаны к главному потоку, а вызываются на нём:
                        // `assumeIsolated` — чтобы звать методы ленты без предупреждений Swift 6.
                        .onPreferenceChange(BottomEdgeKey.self) { [size = box.size] edge in
                            MainActor.assumeIsolated { bottomMoved(edge, box: size) }
                        }
                        .onPreferenceChange(PinBaseKey.self) { base in
                            MainActor.assumeIsolated {
                                pinBase = base
                                layoutPin()
                            }
                        }
                        // Клавиатура или раскрытая карточка ввода подняли видимый низ: конец переписки остаётся
                        // над полем ввода. Следующим тактом — когда UIScrollView уже получил новые отступы.
                        .onChange(of: box.size.height - box.safeAreaInsets.bottom) { old, new in
                            let size = box.size
                            DispatchQueue.main.async { visibleChanged(from: old, to: new, box: size) }
                        }
                        // Лента отлистана вверх — кнопка «вниз» над полем ввода, как у Claude.
                        // Это UIButton (стекло iOS 26): касание не забирает себе UIScrollView, пока
                        // лента ещё катится по инерции, — прежняя SwiftUI-кнопка срабатывала только после остановки.
                        .overlay(alignment: .bottom) {
                            if !atBottom {
                                FeedDownButton { jumpToBottom(proxy) }
                                    .frame(width: 40, height: 40)
                                    .padding(2)
                                    .padding(.bottom, 10)
                                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                            }
                        }
                        .animation(.easeOut(duration: 0.18), value: atBottom)
                        // За текстом лента идёт сама — по сдвигу низа (`bottomMoved`), а не по каждому куску.
                        .onChange(of: model.searchTarget, initial: true) { _, target in
                            reveal(target, items: items, proxy: proxy)
                        }
                        .onChange(of: model.thread.count) {
                            // Свой новый вопрос — к верху экрана, даже если лента была отлистана.
                            if let last = model.thread.last, last.isUser {
                                pin(last, in: Array(visible))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// В какой чат вошли последним: по нему лента решает, играть ли въезд сообщений.
enum FeedEntry {
    static var lastChat: String?
}

/// Вход в готовый чат — текст проступает за 0,1 с, без сдвига и без очереди по сообщениям (просьба пользователя
/// 01.12.2026: «быстрое появление текста»). Прежнее «Проявление ленты» (0,22 с с подъёмом на 6 pt, под ним ещё
/// 0,18 с таял прежний чат) шло, пока лента строилась, и на глаз рвалось; въезд «Навстречу» (вопросы справа,
/// ответы слева) не возвращать. До входа лента скрыта; без `animated` встаёт сразу.
private struct FeedEntrance: ViewModifier {
    let entered: Bool
    let animated: Bool

    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .animation(animated ? .easeOut(duration: 0.1) : nil, value: entered)
    }
}

/// Колёсико загрузки появляется не сразу: быстрый ответ сервера не мигает им.
struct DelayedSpinner: View {
    @State private var visible = false

    var body: some View {
        ProgressView()
            .tint(Theme.muted)
            .opacity(visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                withAnimation(.easeOut(duration: 0.2)) { visible = true }
            }
    }
}

/// Время последнего движения пальца по ленте. Класс, а не `@State`-значение:
/// запись не должна перерисовывать ленту.
private final class TouchClock {
    var last = Date.distantPast
    /// До этого времени лента едет вниз по кнопке «вниз».
    var jumpUntil = Date.distantPast
}

/// Когда лента последний раз ехала под пальцем или по инерции. Касание, которым её остановили, —
/// не нажатие по тексту размышлений (`ReasoningView`).
@MainActor
enum FeedMotion {
    static var last = Date.distantPast

    /// Лента стоит дольше четверти секунды.
    static var settled: Bool { Date.now.timeIntervalSince(last) > 0.25 }

    /// На сколько лента сама сдвинула прокрутку в одном кадре с правкой содержимого (порция ранних сообщений, срез
    /// текста размышлений): на экране при этом ничего не едет, и движением ленты такой сдвиг не считается
    /// (`MessageFeed.trackGlide`).
    static var ownShift: CGFloat = 0
}

/// Сколько сообщений строить. Лента — обычный `VStack`, каждое построенное сообщение раскладывается целиком, и вход
/// в длинную сессию с 30 сообщениями держал главный поток на время анимаций входа (замечание пользователя 01.12.2026:
/// «тормоза, когда чат открываешь»). Высота сообщения оценивается по длине текста, без раскладки.
enum FeedBudget {
    /// Вход в сессию: конец переписки высотой около двух экранов (в длинной сессии — последний вопрос с ответом).
    /// Следующую порцию лента достраивает через 0,4 с, когда анимации входа уже доиграли (`EarlierLoad.notBefore`).
    static let opening: CGFloat = 1500
    /// Порция ранних сообщений у верха ленты — около полутора экранов: в длинной сессии это вопрос с ответом, и
    /// рывок на ходу меньше (замер 0.17.6 в CI: порция из 3–4 длинных сообщений — 136–184 мс).
    static let portion: CGFloat = 1200

    /// Примерная высота сообщения: байты UTF-8 (кириллица — два на букву) по ширине строки ленты, плюс шапка,
    /// ряд значков и картинки.
    static func height(_ message: FeedMessage) -> CGFloat {
        // Длинный вопрос свёрнут до нескольких строк.
        let text = CGFloat(message.isUser ? min(message.text.utf8.count, 800) : message.text.utf8.count)
        let media = CGFloat(message.attachments.count + message.arts.count) * 240
        return message.isUser ? 60 + text * 0.25 + media : 100 + text * 0.33 + media
    }

    /// Сколько сообщений перед `end` набирают по высоте `budget` (не меньше `least` и не больше `most`).
    static func count(_ items: [FeedMessage], before end: Int, budget: CGFloat, least: Int, most: Int) -> Int {
        var total: CGFloat = 0
        var taken = 0
        var index = end - 1
        while index >= 0, taken < most {
            total += height(items[index])
            taken += 1
            index -= 1
            if taken >= least, total >= budget { break }
        }
        return taken
    }

    /// Сколько первых сообщений не строить при входе: конец высотой `opening`, от 2 до 30 сообщений.
    static func openingSkip(_ items: [FeedMessage]) -> Int {
        items.count - count(items, before: items.count, budget: opening, least: 2, most: 30)
    }
}

/// Подгрузка ранних сообщений (`MessageFeed.loadEarlier`). Класс, а не состояние: отметки не перерисовывают ленту.
@MainActor
private final class EarlierLoad {
    /// Первое сообщение ленты до порции. Пока порции нет, оно стоит у верха столбца (0); новое место — высота порции.
    var anchor: String?
    /// Раньше этого времени не достраиваем: доигрывает вход в сессию.
    var notBefore = Date.distantPast
    /// Проверка «лента у верха стоит» уже запланирована; `offset` — где лента была в момент планирования.
    var checking = false
    var offset: CGFloat = .nan
    /// Сколько лента подряд проехала вверх сама, без пальца (`MessageFeed.trackGlide`), смещение и нижний отступ
    /// на прошлом кадре прокрутки и время последнего такого сдвига.
    var glide: CGFloat = 0
    var lastOffset: CGFloat = .nan
    var lastInset: CGFloat = .nan
    var lastMove = Date.distantPast
    /// Переписка достраивается целиком для прокрутки к началу (`MessageFeed.goToStart`): обычных порций нет.
    var toStart = false

    /// Порция встала над якорем `id`: лента сдвигается на её высоту в том же кадре — то, что было на экране, стоит
    /// на месте. Отметка прежнего якоря, которая ещё не снята, ленту не двигает.
    func landed(_ id: String, at top: CGFloat, scroll: ScrollHolder) {
        guard anchor == id, top > 0.5 else { return }
        anchor = nil
        scroll.view?.contentOffset.y += top
        FeedMotion.ownShift += top
    }

    /// Порция встаёт со следующим кадром — тогда `landed` снимает якорь. Если не встала, якорь снимается здесь. Счёт —
    /// проверками, а не часами: кадр с порцией может строиться дольше полусекунды, и раньше лента в том же кадре
    /// брала следующую порцию, а сдвиг этой терялся — лента прыгала на её высоту (UI-тест 0.22.1).
    func settle(_ id: String) async {
        var checks = 0
        while anchor == id, checks < 60 {
            try? await Task.sleep(for: .milliseconds(8))
            checks += 1
        }
        if anchor == id { anchor = nil }
    }
}

/// Якорь подгрузки: сообщает новое место бывшего первого сообщения в столбце ленты. `load` — только у якоря.
private struct PrependMark: ViewModifier {
    let id: String
    let load: EarlierLoad?
    let scroll: ScrollHolder
    let space: String

    func body(content: Content) -> some View {
        #if DEBUG
        if load != nil { HitchMeter.stallPortion() }
        #endif
        return content.background {
            if let load {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { top in
                        load.landed(id, at: top, scroll: scroll)
                    }
            }
        }
    }
}

/// Нажатие на часы прокручивает к началу, только если на экране одна прокрутка, которая это умеет. Лента —
/// да; вложенные (код, таблица, вложения у поля ввода, само поле) — нет; шторка — только открытая: закрытая лежит
/// под чатом и тоже считается (аудит 27.11.2026, пункт 7). Вид кладётся внутрь прокрутки и находит её среди родителей.
struct ScrollsToTop: UIViewRepresentable {
    let enabled: Bool
    /// Прокрутки лент (`ScrollViewCatcher`). Проба вложенной прокрутки, которая ещё не попала в свою прокрутку и нашла
    /// среди родителей ленту, ленту не трогает.
    static let feeds = NSHashTable<UIScrollView>.weakObjects()

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.enabled = enabled
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.enabled = enabled
        view.apply()
    }

    final class Probe: UIView {
        var enabled = false

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            apply()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
            // Прокрутку вокруг вида SwiftUI может достроить позже — ещё раз после текущего прохода раскладки.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            var parent = superview
            while let current = parent, !(current is UIScrollView) { parent = current.superview }
            guard let scroll = parent as? UIScrollView, !ScrollsToTop.feeds.contains(scroll) else { return }
            if scroll.scrollsToTop != enabled { scroll.scrollsToTop = enabled }
        }
    }
}

extension View {
    /// Вложенная прокрутка не забирает у ленты прокрутку к началу по нажатию на часы (`ScrollsToTop`).
    func noScrollToTop() -> some View {
        background(ScrollsToTop(enabled: false))
    }
}

/// UIScrollView ленты — для кнопки «вниз» — и подложка её содержимого (по ней считается низ переписки,
/// `MessageFeed.contentEnd`). Слабые ссылки: лента живёт, пока открыт чат.
final class ScrollHolder {
    weak var view: UIScrollView?
    weak var content: UIView?
}

/// Невидимая подложка содержимого ленты: находит свой UIScrollView среди родителей.
struct ScrollViewCatcher: UIViewRepresentable {
    let holder: ScrollHolder

    func makeUIView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.holder = holder
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: CatcherView, context: Context) {
        view.holder = holder
        view.attach()
    }

    final class CatcherView: UIView {
        weak var holder: ScrollHolder?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            holder?.content = self
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    holder?.view = scroll
                    // Нажатие на часы — к началу ленты (вложенные прокрутки это не перехватывают, `ScrollsToTop`).
                    ScrollsToTop.feeds.add(scroll)
                    if !scroll.scrollsToTop { scroll.scrollsToTop = true }
                    return
                }
                parent = view.superview
            }
        }
    }
}

/// Кнопка «К последнему сообщению» — настоящий UIButton со стеклом iOS 26 (на iOS 17–18 — круг
/// цвета поверхности). UIKit-кнопка получает касание даже во время инерции ленты.
struct FeedDownButton: UIViewRepresentable {
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIButton {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .filled()
            config.baseBackgroundColor = UIColor(Theme.surface)
            config.background.strokeColor = UIColor(Theme.line)
            config.background.strokeWidth = 1
        }
        config.cornerStyle = .capsule
        config.image = LineIcon.image("arrow.down", size: IconSize.row)
        config.baseForegroundColor = UIColor(Theme.ink)
        config.contentInsets = .zero
        let coordinator = context.coordinator
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in coordinator.action() })
        button.accessibilityLabel = "К последнему сообщению"
        button.accessibilityIdentifier = "feed.down"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
    }

    final class Coordinator {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
    }
}

/// Положение нижнего края содержимого относительно видимой области ленты.
private struct BottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Низ сообщения над только что отправленным вопросом (`MessageFeed.pinBaseID`) в координатах ленты.
private struct PinBaseKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

/// Отмечает сообщение, по низу которого лента ставит свой вопрос к верху экрана.
private struct PinMark: ViewModifier {
    let active: Bool
    let space: String

    func body(content: Content) -> some View {
        content.background {
            if active {
                GeometryReader { mark in
                    Color.clear.preference(key: PinBaseKey.self, value: mark.frame(in: .named(space)).maxY)
                }
            }
        }
    }
}

/// Где лента открывается. С iOS 18 — только при открытии (`.initialOffset`): без роли
/// `defaultScrollAnchor(.bottom)` ещё и держит низ при каждом росте содержимого.
struct InitialScrollAnchor: ViewModifier {
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.defaultScrollAnchor(anchor, for: .initialOffset)
        } else {
            content.defaultScrollAnchor(anchor)
        }
    }
}

/// Раскрытые строки размышлений. Живой ответ и сменившее его сохранённое сообщение — разные виды,
/// но для глаза одна строка: раскрытая во время ответа остаётся раскрытой и после.
enum ReasoningOpen {
    static var keys: Set<String> = []

    static func liveKey(_ chat: String) -> String { "live:" + chat }

    /// Живой ответ сменился сообщением `message` (nil — сообщения нет или это другой ответ).
    static func handOver(chat: String, to message: String?) {
        guard keys.remove(liveKey(chat)) != nil, let message else { return }
        keys.insert(message)
    }
}

/// Ответ, который пишется прямо сейчас. Ожидание и первые рассуждения занимают одну шапку.
private struct LiveAnswerView: View {
    @Environment(AppModel.self) private var model
    let live: AppModel.LiveState
    /// Ответ уже дописан и ждёт сохранённое сообщение (`AppModel.settling`): статусов нет.
    var done = false

    var body: some View {
        let phase = !done && !working && (live.text.isEmpty || live.stopping)
            ? (live.stopping ? "Останавливаю" : live.phase) : nil
        let headerPhase = live.reasoning.isEmpty && live.text.isEmpty ? phase : nil
        VStack(alignment: .leading, spacing: FeedMetrics.partGap) {
            // Шапка: статус до первых рассуждений и сами рассуждения — одна строка на одном месте, без сдвига.
            if headerPhase != nil || !live.reasoning.isEmpty {
                ReasoningView(text: live.reasoning, modelName: model.activeModelName, modelID: model.activeModelID,
                              spark: working, phase: headerPhase,
                              memoryKey: model.activeChatID.map(ReasoningOpen.liveKey))
                    .transition(.identity)
            }
            if !live.blocks.isEmpty {
                // Пока слова выводятся, новые проступают мягким краем; при паузе и в дописанном ответе — обычный текст.
                MarkdownView(blocks: live.blocks, sources: live.content.sources, streaming: !done && !live.stopping && live.content.flowing, live: true)
            }
            if !live.content.sources.isEmpty || !live.content.webSteps.isEmpty {
                SourcesButton(sources: live.content.sources, steps: live.content.webSteps)
                GoogleSuggestions(steps: live.content.webSteps)
            }
            ForEach(live.arts) { art in
                ArtView(art: art)
            }
            // После первых рассуждений общий этап «Думаю» уже пройден. Конкретные этапы
            // (например, поиск или остановка) по-прежнему видны под содержимым.
            if let phase, headerPhase == nil,
               live.reasoning.isEmpty || LiveStatus.label(phase) != LiveStatus.fallback {
                StatusLine(phase: phase)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.3), value: live.text.isEmpty)
    }

    /// Модель сейчас рассуждает, и текст рассуждений уже идёт (его строка несёт «Атом»).
    private var working: Bool { live.isThinking && !live.reasoning.isEmpty && !live.stopping }
}

/// Статус под содержимым ответа — та же строка, что шапка ответа: «Атом» 20 + подпись, высотой
/// `FeedMetrics.statusLine`. Встаёт туда, где появится следующая строка текста: после шапки — на место первой
/// строки ответа, так что текст сменяет статус без сдвига.
private struct StatusLine: View {
    let phase: String

    var body: some View {
        HStack(spacing: FeedMetrics.statusSpacing) {
            AtomIndicator(size: FeedMetrics.statusLine, orbits: true)
            LivePhaseLabel(phase: phase)
        }
        .foregroundStyle(Theme.muted)
        .frame(height: FeedMetrics.statusLine)
        .accessibilityElement(children: .combine)
    }
}

/// Смена подписи статуса — одна для всех строк: новая въезжает снизу, прежняя уходит вверх, без отскока.
@MainActor
enum StatusSwap {
    static let transition = AnyTransition.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                     removal: .move(edge: .top).combined(with: .opacity))
    static let animation = Animation.smooth(duration: 0.3)
}

/// Серверные этапы сменяются с выдержкой. При появлении рассуждений подпись меняется в тот же кадр.
private struct LivePhaseLabel: View {
    /// nil — уже показываем рассуждения.
    let phase: String?
    @State private var shown: String
    @State private var shownAt = Date.distantPast
    @State private var task: Task<Void, Never>?

    private static let minDwell: TimeInterval = 0.9

    init(phase: String?) {
        self.phase = phase
        _shown = State(initialValue: phase.flatMap(LiveStatus.label) ?? LiveStatus.fallback)
    }

    var body: some View {
        let label = phase == nil ? "Размышляет" : shown
        // Прежняя и новая подписи на время смены лежат друг на друге в одной строке.
        ZStack(alignment: .leading) {
            WaveText(text: label)
                .id(label)
                .transition(StatusSwap.transition)
        }
        .clipped()
        .animation(phase == nil ? nil : StatusSwap.animation, value: label)
        .onChange(of: phase) { _, new in update(new) }
        .onDisappear { task?.cancel() }
    }

    /// Новая подпись ждёт, пока прежняя не продержится `minDwell`; из нескольких быстрых остаётся последняя.
    private func update(_ phase: String?) {
        guard let phase else {
            task?.cancel()
            return
        }
        guard let next = LiveStatus.label(phase) else { return }
        task?.cancel()
        guard next != shown else { return }
        let wait = max(0, Self.minDwell - Date().timeIntervalSince(shownAt))
        task = Task { @MainActor in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            shown = next
            shownAt = Date()
        }
    }
}

/// Индикатор рассуждения «Атом» (вариант A, выбран пользователем 16.11.2026 по макету): три точки
/// летят по наклонённым орбитам (0°, 60°, 120°) с разной скоростью и шлейфом из пяти точек,
/// в центре пульсирует ядро. Размеры считаются в сетке 28×28 и масштабируются под `size`.
///
/// `active: false` — «Атом» в покое (строка готовых размышлений, 18.11.2026): электронов нет, ядро не
/// пульсирует, кадры не идут. При смене `active` с true на false электроны за `collapse` секунд
/// ускоряются и стягиваются в ядро, затем ядро вспыхивает и от него расходится кольцо.
/// `orbits` — тонкие линии орбит; без них «Атом» в покое был бы одной точкой.
struct AtomIndicator: View {
    var size: CGFloat = 24
    var active = true
    var orbits = false

    /// Когда рассуждение закончилось (идёт завершающее движение).
    @State private var stoppedAt: Date?
    /// Завершающее движение доиграно — рисуется неподвижный «Атом», кадры остановлены.
    @State private var settled: Bool
    /// «Атом» не видно (закрытая шторка) — кадры не идут.
    @Environment(\.motionPaused) private var motionPaused

    private static let tilts: [Double] = [0, 60, 120].map { $0 * .pi / 180 }
    private static let periods: [Double] = [1.5, 2.1, 2.8]
    /// Сколько секунд электроны стягиваются в ядро.
    static let collapse: Double = 0.32
    private static let finale: Double = 1.0

    init(size: CGFloat = 24, active: Bool = true, orbits: Bool = false) {
        self.size = size
        self.active = active
        self.orbits = orbits
        _settled = State(initialValue: !active)
    }

    var body: some View {
        // 60 кадров в секунду: на экране 120 Гц точки летели бы с той же скоростью, а работы вдвое больше.
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: settled || motionPaused)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            // Секунды с конца рассуждения: nil — рассуждение идёт, .infinity — «Атом» в покое.
            let since: Double? = active ? nil : (settled ? .infinity : stoppedAt.map { context.date.timeIntervalSince($0) } ?? .infinity)
            Canvas { graphics, canvasSize in
                let unit = canvasSize.width / 28
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                // Доля радиуса орбиты у электронов: 1 — летят, 0 — стянулись в ядро.
                let spread: Double = since.map { max(0, 1 - $0 / Self.collapse) }.map { $0 * $0 } ?? 1
                // Стягиваясь, электроны ускоряются.
                let clock = time + min(since ?? 0, Self.collapse) * 2.5

                if orbits {
                    for tilt in Self.tilts {
                        let ellipse = Path(ellipseIn: CGRect(x: -11 * unit, y: -4.2 * unit, width: 22 * unit, height: 8.4 * unit))
                            .applying(CGAffineTransform(rotationAngle: tilt)
                                .concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
                        graphics.stroke(ellipse, with: .color(Theme.muted.opacity(0.5)), lineWidth: 1)
                    }
                }
                if spread > 0.01 {
                    for orbit in 0..<3 {
                        let tilt = Self.tilts[orbit]
                        for step in 0..<5 {
                            let angle = (clock - Double(step) * 0.05) * 2 * .pi / Self.periods[orbit]
                            let x = 11 * spread * cos(angle)
                            let y = 4.2 * spread * sin(angle)
                            let dx = x * cos(tilt) - y * sin(tilt)
                            let dy = x * sin(tilt) + y * cos(tilt)
                            let radius = (2.1 - Double(step) * 0.32) * unit
                            let rect = CGRect(x: center.x + dx * unit - radius, y: center.y + dy * unit - radius,
                                              width: radius * 2, height: radius * 2)
                            let alpha = (1 - Double(step) * 0.2) * min(1, spread * 1.4)
                            graphics.fill(Path(ellipseIn: rect), with: .color(Theme.muted.opacity(alpha)))
                        }
                    }
                }
                // Вспышка: после стягивания ядро вздувается и опадает, кольцо расходится и гаснет.
                let flash: Double? = since.flatMap { value -> Double? in
                    let part = (value - Self.collapse) / 0.55
                    return part > 0 && part < 1 ? part : nil
                }
                if let flash {
                    let ring = (3 + 10 * flash) * unit
                    graphics.stroke(Path(ellipseIn: CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2)),
                                    with: .color(Theme.ink.opacity((1 - flash) * 0.9)), lineWidth: 1)
                }
                let pulse = since == nil ? 0.5 * sin(time * 5) : 0
                let core = (1.8 + pulse) * (1 + 1.1 * sin(.pi * (flash ?? 0))) * unit
                graphics.fill(Path(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)),
                              with: .color(flash == nil ? Theme.muted : Theme.ink))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onChange(of: active) { _, now in
            if now {
                stoppedAt = nil
                settled = false
            } else {
                let moment = Date()
                stoppedAt = moment
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(Self.finale * 1_000_000_000))
                    if stoppedAt == moment { settled = true }
                }
            }
        }
    }
}

private struct FeedNotice: View {
    let text: String
    let actionTitle: String?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(text)
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .font(.system(size: TextSize.note, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Theme.fill, in: Capsule())
                    .buttonStyle(PressScaleStyle())
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Вопрос пользователя — пузырь справа.
private struct UserMessageView: View {
    @Environment(AppModel.self) private var model
    let message: FeedMessage
    let canEdit: Bool
    /// Открытый файл вопроса.
    @State private var opened: URL?
    @State private var expanded = false

    var body: some View {
        let images = message.attachments.filter { $0.kind == .image }
        let files = message.attachments.filter { $0.kind != .image }
        VStack(alignment: .trailing, spacing: 8) {
            if !images.isEmpty {
                AttachmentGrid(items: images)
                    .contextMenu { menu }
            }
            if !files.isEmpty {
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(files) { file in
                        Button {
                            guard !DrawerSwipe.blocksTaps else { return }
                            open(file)
                        } label: {
                            Label(file.name, line: file.symbol, size: IconSize.inline)
                                .font(.system(size: TextSize.caption))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(Theme.fill, in: Capsule())
                        }
                        .buttonStyle(PressScaleStyle())
                        .contextMenu { menu }
                    }
                }
            }
            if !message.text.isEmpty {
                let long = LongText.isLongQuestion(message.text)
                VStack(alignment: .leading, spacing: 6) {
                    Text(long && !expanded ? String(message.text.prefix(4000)) : message.text)
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(3)
                        .lineLimit(long && !expanded ? LongText.questionLines : nil)
                        .fixedSize(horizontal: false, vertical: true)
                    if long {
                        Button(expanded ? "Свернуть" : "Показать полностью") {
                            guard !DrawerSwipe.blocksTaps else { return }
                            Haptics.tap()
                            expanded.toggle()
                        }
                        .font(.system(size: TextSize.caption, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(minHeight: 28)
                        .buttonStyle(.plain)
                    }
                }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: Radius.question, style: .continuous))
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.question, style: .continuous))
                    .contextMenu { menu }
            }
        }
        .padding(.leading, 44)
        .padding(.trailing, -3)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .quickLookPreview($opened)
    }

    /// Меню вопроса — и на тексте, и на вложениях: у вопроса из одной картинки текста нет.
    @ViewBuilder
    private var menu: some View {
        if !message.text.isEmpty {
            Button {
                UIPasteboard.general.string = message.text
            } label: {
                Label("Скопировать", icon: "doc.on.doc")
            }
        }
        if canEdit {
            Button {
                model.editing = message
            } label: {
                Label("Изменить", icon: "pencil")
            }
            Button {
                Task { await model.forkBranch(at: message) }
            } label: {
                Label("Новая ветка отсюда", icon: "arrow.triangle.branch")
            }
            if model.canPin {
                let pinned = model.isPinned(message)
                Button {
                    Task { await model.togglePin(message) }
                } label: {
                    Label(pinned ? "Снять закрепление" : "Закрепить в контексте", icon: pinned ? "pin.slash" : "pin")
                }
            }
            Button(role: .destructive) {
                model.pendingDelete = message
            } label: {
                Label("Удалить сообщение", icon: "trash")
            }
        }
    }

    private func open(_ file: FeedAttachment) {
        Haptics.tap()
        Task {
            guard let url = await model.attachmentFile(file.id) else {
                Haptics.error()
                model.sendError = "Не удалось открыть «\(file.name)». Повторите через секунду."
                return
            }
            opened = url
        }
    }
}

/// Ответ модели — текст во всю ширину, без пузыря; снизу — действия.
private struct AssistantMessageView: View {
    @Environment(AppModel.self) private var model
    let message: FeedMessage
    let canRegenerate: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: FeedMetrics.partGap) {
            if !message.reasoning.isEmpty {
                ReasoningView(text: message.reasoning,
                              modelName: message.model.isEmpty ? nil : model.settings.modelName(message.model),
                              modelID: message.model, level: message.contextLevel, memoryKey: message.id)
            }
            if !message.blocks.isEmpty {
                MarkdownView(blocks: message.blocks, sources: message.sources)
                    .environment(\.webPictures, message.webPictures)
                    .modifier(AnswerMenu(message: message, canRegenerate: canRegenerate))
            }
            ForEach(message.arts) { art in
                ArtView(art: art)
            }
            if !message.sources.isEmpty || !message.webSteps.isEmpty {
                SourcesButton(sources: message.sources, steps: message.webSteps)
                GoogleSuggestions(steps: message.webSteps)
            }
            if !message.error.isEmpty {
                // Ошибка генерации — только здесь (в тексте ответа её больше нет), как `inline-error` на сайте.
                Text(message.error)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.danger.opacity(0.6)).frame(width: 2)
                    }
                    .textSelection(.enabled)
                if canRegenerate {
                    AnswerPill(title: "Повторить", symbol: "arrow.counterclockwise", identifier: "answer.retry") {
                        await model.regenerate(message)
                    }
                }
            }
            if !message.outcome.isEmpty, !message.text.isEmpty || message.arts.isEmpty {
                Text(message.outcome)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("answer.outcome")
            }
            // Ответ модели телефона упёрся в предел длины.
            if message.truncated, canRegenerate, PhoneModelID.isPhone(message.model), model.thread.last?.id == message.id {
                AnswerPill(title: "Продолжить", symbol: "arrow.right", identifier: "answer.continue") {
                    await model.continueOnPhone(message)
                }
            }
            if !message.text.isEmpty || !message.arts.isEmpty || !message.error.isEmpty {
                // Как под ответом у Claude: скопировать, поделиться, прочитать вслух, ответить заново.
                // Лента едет за пальцем вместе со шторкой, и палец, начавший свайп на кнопке, отпускается
                // на ней же — поэтому каждая кнопка ряда спрашивает `DrawerSwipe.blocksTaps`
                // (замечание 18.11.2026: двигаю шторку, зажав кнопку под ответом, — она нажимается).
                HStack(spacing: 0) {
                    if !message.text.isEmpty {
                        CopyButton(text: message.copyText, label: "Скопировать ответ", compact: true)
                        // Кнопка, а не ShareLink: у ShareLink нет своего действия, где проверить свайп.
                        Button {
                            guard !DrawerSwipe.blocksTaps else { return }
                            Haptics.tap()
                            ChatShare.present(message.copyText)
                        } label: {
                            AnswerIcon(symbol: "square.and.arrow.up")
                        }
                        .buttonStyle(PressScaleStyle())
                        .accessibilityLabel("Поделиться")
                        ReadAloudButton(id: message.id, text: message.text)
                    }
                    if canRegenerate {
                        Button {
                            guard !DrawerSwipe.blocksTaps else { return }
                            Task { await model.regenerate(message) }
                        } label: {
                            AnswerIcon(symbol: "arrow.counterclockwise")
                        }
                        .buttonStyle(PressScaleStyle())
                        .disabled(model.branchBusy)
                        .accessibilityLabel("Ответить заново")
                    }
                    if message.variantCount > 1 {
                        VariantStepper(message: message, enabled: canRegenerate && !model.branchBusy)
                    }
                    if canRegenerate {
                        AnswerMoreMenu(message: message)
                    }
                }
                // Левый край первого значка — на 2 pt правее текста, как у Claude (видимая часть 9…23 из 32 pt).
                .padding(.leading, -7)
                .padding(.top, FeedMetrics.actionsTop)
                .padding(.bottom, -FeedMetrics.actionsOverlap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Отступы ленты — в одном месте, по замеру Claude (скриншоты 22.11.2026, 1,176 px/pt).
/// Строки статусов видны высотой `statusLine`, а нажимаются на 44 pt: разница уходит в отрицательные поля,
/// поэтому видимые промежутки ниже не зависят от зоны нажатия.
enum FeedMetrics {
    /// Между сообщениями.
    static let messageGap: CGFloat = 26
    /// Между частями ответа: шапка, текст, арты, статус, ряд значков.
    static let partGap: CGFloat = 12
    /// Видимая высота строки статуса: «Атом» 20 pt и подпись 15 pt.
    static let statusLine: CGFloat = 20
    /// От «Атома» до подписи.
    static let statusSpacing: CGFloat = 7
    /// Зона нажатия строк и значков.
    static let hitHeight: CGFloat = 44
    /// На сколько зона нажатия выступает за строку статуса сверху и снизу.
    static var hitOverhang: CGFloat { (hitHeight - statusLine) / 2 }
    /// Шапка ответа (статус или размышления) стоит ниже обычного промежутка на 7 pt: от низа вопроса до её
    /// середины ~43 pt. Одно место и до первых рассуждений, и с ними — строка не прыгает, когда они пошли.
    static let headerExtra: CGFloat = 7
    /// От строки шапки до текста ответа: середина первой строки в ~48 pt от середины шапки.
    static let headerBelow: CGFloat = 27
    /// От раскрытых размышлений до текста ответа.
    static let timelineBelow: CGFloat = 20
    /// Ряд значков (44 pt) поднят к тексту: от середины последней строки до значков ~39 pt.
    static let actionsTop: CGFloat = -6
    /// На сколько ряд значков заходит в промежуток до следующего сообщения: до вопроса ~34 pt от их середины.
    static let actionsOverlap: CGFloat = 14
}

/// Значок в ряду под ответом: общая сетка 18 pt, вторичный цвет, шаг 32 pt, зона нажатия 32 × 44.
private struct AnswerIcon: View {
    let symbol: String
    var active = false

    var body: some View {
        LineIcon(symbol, box: IconSize.row)
            .foregroundStyle(active ? Theme.accent : Theme.muted)
            .frame(width: 32, height: 44)
            .contentShape(Rectangle())
    }
}

/// Действие словом под оборвавшимся ответом: «Повторить» — то же, что «Ответить заново» (значок в ряду ниже легко
/// не заметить), «Продолжить». Видимая капсула 34 pt, зона нажатия 44: промежутки ленты не меняются.
private struct AnswerPill: View {
    @Environment(AppModel.self) private var model
    let title: String
    let symbol: String
    let identifier: String
    let action: () async -> Void

    var body: some View {
        Button(action: run) {
            Label(title, line: symbol, size: IconSize.inline)
                .font(.system(size: TextSize.note, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Theme.fill, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(model.branchBusy)
        .padding(.vertical, -5)
        .accessibilityIdentifier(identifier)
    }

    private func run() {
        // Палец, начавший свайп шторки на кнопке, отпускается на ней же — это не нажатие.
        guard !DrawerSwipe.blocksTaps else { return }
        Task { await action() }
    }
}

/// «Прочитать вслух»: голос iOS; повторное нажатие — стоп.
private struct ReadAloudButton: View {
    let id: String
    let text: String
    var body: some View {
        let reader = ReadAloud.shared
        let speaking = reader.speakingID == id
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            reader.toggle(id: id, text: text)
        } label: {
            AnswerIcon(symbol: speaking ? "stop.fill" : "play", active: speaking)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(speaking ? "Остановить чтение" : "Прочитать вслух")
    }
}

/// Чтение ответа вслух. Одно на приложение: новый ответ останавливает предыдущий.
@MainActor
@Observable
final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()

    private(set) var speakingID: String?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    /// Фраза, которую читаем сейчас: конец прерванной ради новой не должен отдавать звук.
    @ObservationIgnored private var current: ObjectIdentifier?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(id: String, text: String) {
        let same = speakingID == id
        synthesizer.stopSpeaking(at: .immediate)
        speakingID = nil
        guard !same else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: Self.plain(text))
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        current = ObjectIdentifier(utterance)
        speakingID = id
        synthesizer.speak(utterance)
    }

    /// Без разметки Markdown: голос не должен читать звёздочки и решётки.
    nonisolated static func plain(_ text: String) -> String {
        var result = MathText.replacingFormulas(in: text)
        for mark in ["```", "**", "__", "`", "#", "*", ">", "|"] {
            result = result.replacingOccurrences(of: mark, with: mark == "|" ? ", " : "")
        }
        return result
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    /// Чтение кончилось или остановлено: звук отдаётся обратно, и музыка, которую оно поставило на паузу,
    /// продолжается (раньше сессия звука оставалась занятой до закрытия приложения).
    private func finished(_ utterance: ObjectIdentifier) {
        guard utterance == current else { return }
        current = nil
        speakingID = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// «‹ 2 / 3 ›» — переключение сохранённых вариантов ответа.
private struct VariantStepper: View {
    @Environment(AppModel.self) private var model
    let message: FeedMessage
    let enabled: Bool

    var body: some View {
        HStack(spacing: 0) {
            step("chevron.left", label: "Предыдущий вариант", to: message.variantIndex - 1)
            Text("\(message.variantIndex + 1)/\(message.variantCount)")
                .font(.system(size: TextSize.caption, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("Вариант \(message.variantIndex + 1) из \(message.variantCount)")
            step("chevron.right", label: "Следующий вариант", to: message.variantIndex + 1)
        }
    }

    private func step(_ symbol: String, label: String, to index: Int) -> some View {
        let possible = index >= 0 && index < message.variantCount
        return Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Task { await model.selectVariant(message, index: index) }
        } label: {
            LineIcon(symbol, size: IconSize.badge, weight: .semibold)
                .foregroundStyle(possible && enabled ? Theme.muted : Theme.subtle.opacity(0.5))
                .frame(width: 32, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!possible || !enabled)
        .accessibilityLabel(label)
    }
}

/// «…» под ответом: ветка от этого места и удаление.
private struct AnswerMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.drawerSwiping) private var drawerSwiping
    let message: FeedMessage
    @State private var showStats = false

    var body: some View {
        Menu {
            if !message.model.isEmpty {
                Text("Ответила: " + model.settings.modelName(message.model))
            }
            Button { showStats = true } label: {
                Label("Статистика", icon: "chart.bar")
            }
            Button {
                Task { await model.forkBranch(at: message) }
            } label: {
                Label("Новая ветка отсюда", icon: "arrow.triangle.branch")
            }
            if model.canPin {
                let pinned = model.isPinned(message)
                Button {
                    Task { await model.togglePin(message) }
                } label: {
                    Label(pinned ? "Снять закрепление" : "Закрепить в контексте", icon: pinned ? "pin.slash" : "pin")
                }
            }
            Button(role: .destructive) {
                model.pendingDelete = message
            } label: {
                Label("Удалить ответ", icon: "trash")
            }
        } label: {
            AnswerIcon(symbol: "ellipsis")
        }
        // Меню открывается системой на отрыве пальца, без действия, где проверить свайп, — поэтому
        // пока шторку ведут или она доезжает, «⋯» выключено.
        .disabled(model.branchBusy || drawerSwiping)
        .accessibilityLabel("Ещё действия с ответом")
        .sheet(isPresented: $showStats) { AnswerStatsSheet(rows: model.answerStats(message)) }
    }
}

/// Размышления модели — шапка ответа (вид выбран пользователем 18.11.2026 по макету): «Атом», подпись,
/// стрелка; свёрнуты, раскрываются по нажатию. Пока модель думает — электроны летят, по слову
/// «Размышляет» идёт волна. Когда рассуждение кончилось — электроны стягиваются в ядро, вспышка, и
/// снизу по буквам въезжает «<имя модели> · размышляла». У готовых ответов строка неподвижна.
/// Подпись не зависит от темы вопроса (просьба пользователя): только имя модели.
private struct ReasoningView: View {
    let text: String
    /// Имя ответившей модели; без него подпись — «Размышления».
    var modelName: String?
    let modelID: String
    let level: ContextLevel?
    /// Идёт рассуждение: «Атом» живой.
    var spark = false
    /// Начальный этап ответа до первого фрагмента рассуждений.
    let phase: String?
    /// Ключ в `ReasoningOpen`: раскрытая строка остаётся раскрытой, когда живой ответ сменяется сообщением.
    var memoryKey: String?
    @State private var open: Bool
    /// Блок размышлений построен: на время сворачивания он ещё в ленте.
    @State private var mounted: Bool
    /// Высота окна, через которое видно блок; `nil` — раскрыт целиком и растёт вместе с текстом.
    @State private var mask: CGFloat?
    /// Номер нажатия: окончание прежней анимации не трогает новую.
    @State private var turn = 0
    @State private var reveal = RevealState()
    @State private var probe = FrameProbe()
    @State private var headProbe = FrameProbe()
    /// Сколько текста сверху срезано при сворачивании из середины: окно показывает текст с этого места.
    @State private var cut: CGFloat = 0
    /// Подпись «Размышляет» держится, пока электроны стягиваются, и сменяется на вспышке.
    @State private var thinkingLabel: Bool
    /// Рассуждение закончилось на глазах — итоговая подпись собирается по буквам.
    @State private var celebrate = false

    init(text: String, modelName: String? = nil, modelID: String = "", level: ContextLevel? = nil,
         spark: Bool = false, phase: String? = nil, memoryKey: String? = nil) {
        self.text = text
        self.modelID = modelID
        self.level = level
        self.modelName = modelName
        self.spark = spark
        self.phase = phase
        self.memoryKey = memoryKey
        let remembered = memoryKey.map { ReasoningOpen.keys.contains($0) } ?? false
        _open = State(initialValue: remembered)
        _mounted = State(initialValue: remembered)
        _thinkingLabel = State(initialValue: spark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                guard !text.isEmpty, !DrawerSwipe.blocksTaps else { return }
                Haptics.tap()
                let opening = !open
                if opening { expand() } else { collapse() }
                if let memoryKey {
                    if opening { ReasoningOpen.keys.insert(memoryKey) } else { ReasoningOpen.keys.remove(memoryKey) }
                }
            } label: {
                HStack(spacing: FeedMetrics.statusSpacing) {
                    if !modelID.isEmpty, phase == nil, !spark, !thinkingLabel {
                        ModelPortrait(modelID: modelID, size: FeedMetrics.statusLine, level: level)
                    } else {
                        AtomIndicator(size: FeedMetrics.statusLine, active: phase != nil || spark, orbits: true)
                    }
                    Group {
                        if phase != nil || spark || thinkingLabel {
                            LivePhaseLabel(phase: phase)
                                .transition(StatusSwap.transition)
                        } else {
                            ReasoningTitle(modelName: modelName, byLetter: celebrate)
                                .accessibilityLabel("Размышления")
                                .transition(StatusSwap.transition)
                        }
                    }
                    if !text.isEmpty {
                        // Шеврон встаёт сразу, не поворачивается (значки не анимируются, как на сайте).
                        LineIcon(open ? "chevron.down" : "chevron.right", size: IconSize.badge, weight: .semibold)
                            .foregroundStyle(Theme.subtle)
                            .frame(width: 12)
                            .transaction { $0.animation = nil }
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(Theme.muted)
                .clipped()
                .frame(minHeight: FeedMetrics.hitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .frameProbe(headProbe)
            .allowsHitTesting(!text.isEmpty)
            .accessibilityIdentifier("reasoning.header")
            .accessibilityRemoveTraits(text.isEmpty ? .isButton : [])
            .accessibilityHint(text.isEmpty ? "" : (open ? "Свернуть" : "Развернуть"))

            if mounted && !text.isEmpty {
                // Раскрытие и сворачивание — окном маски: текст внутри стоит на месте, движется только край окна
                // и ответ под ним (выбор пользователя 23.11.2026). Шаги проявляются сами (`ReasoningTimeline`).
                ReasoningTimeline(text: text, live: spark)
                    .fixedSize(horizontal: false, vertical: true)
                    .frameProbe(probe)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        reveal.height = height
                        if reveal.pendingOpen, height > 0 {
                            reveal.pendingOpen = false
                            unfold()
                        }
                    }
                    // Текст гаснет быстрее, чем закрывается окно.
                    .animation(.easeOut(duration: 0.12)) { $0.opacity(open ? 1 : 0) }
                    .offset(y: -cut)
                    .frame(height: mask, alignment: .top)
                    .clipped()
                    .contentShape(.rect)
                    .onTapGesture(perform: foldFromText)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { windowChanged($0) }
                    .transition(.identity)
            }
        }
        // Строка — шапка ответа, всегда на одном месте (`FeedMetrics.headerExtra`): и пока это лишь статус
        // («Думаю», «Ищу в интернете»), и когда пошли размышления. Раньше статус стоял на 15 pt выше и съезжал
        // вниз с первыми размышлениями. Пока размышлений нет, раскладка кончается по низу видимой строки:
        // её уход с первым текстом меняет высоту ленты лишь на несколько pt, лента за ним не дёргается.
        .padding(.top, FeedMetrics.headerExtra - FeedMetrics.hitOverhang)
        .padding(.bottom, text.isEmpty
                 ? -FeedMetrics.hitOverhang
                 : (open ? FeedMetrics.timelineBelow : FeedMetrics.headerBelow - FeedMetrics.hitOverhang) - FeedMetrics.partGap)
        .task(id: spark) {
            if spark {
                thinkingLabel = true
                celebrate = false
            } else if thinkingLabel {
                try? await Task.sleep(nanoseconds: UInt64(AtomIndicator.collapse * 1_000_000_000))
                guard !Task.isCancelled else { return }
                celebrate = true
                withAnimation(StatusSwap.animation) { thinkingLabel = false }
            }
        }
    }

    /// Раскрытие и сворачивание — без отскока: пружина с отскоком на длинном пути и давала «пролёт» ответа.
    private static let opening = Animation.smooth(duration: 0.32)
    private static let closing = Animation.smooth(duration: 0.28)

    private func expand() {
        turn += 1
        reveal.pendingCollapse = false
        reveal.pendingShift = 0
        if cut != 0 {
            // Раскрыли снова, пока блок складывался после нажатия по тексту: окно опять показывает текст с начала.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { cut = 0 }
        }
        if mounted {
            // Нажали во время сворачивания — раскрываться от текущего края окна.
            unfold()
        } else {
            mask = 0
            mounted = true
            // Высота блока известна после первой раскладки — раскрытие начинается с неё.
            reveal.pendingOpen = true
        }
    }

    private func unfold() {
        let current = turn
        withAnimation(Self.opening) {
            open = true
            mask = reveal.height
        } completion: {
            // Раскрыт целиком: дальше блок растёт вместе с текстом, без окна.
            guard turn == current else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { mask = nil }
        }
    }

    /// Ниже края экрана блок и так не виден: эта часть убирается сразу, а плавно закрывается только видимая.
    /// Так ответ под длинными размышлениями едет не дальше одного экрана (замечание пользователя 22.11.2026).
    private func collapse() {
        turn += 1
        reveal.pendingOpen = false
        reveal.pendingShift = 0
        if mask == nil, foldFromMiddle() { return }
        let visible = probe.visibleHeight
        if mask == nil, visible < reveal.window - 0.5 {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { mask = visible }
            // Анимация пойдёт от сжатого окна, когда оно попадёт в раскладку.
            reveal.pendingCollapse = true
        } else {
            fold()
        }
    }

    private func fold() {
        let current = turn
        withAnimation(Self.closing) {
            open = false
            mask = 0
        } completion: {
            guard turn == current else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                mounted = false
                mask = nil
                cut = 0
            }
        }
    }

    /// Окно попало в раскладку. Ждавшее сворачивание начинается отсюда; если сверху срезан текст, лента отматывается
    /// назад на столько же в том же кадре, что и срез.
    private func windowChanged(_ height: CGFloat) {
        reveal.window = height
        guard reveal.pendingCollapse else { return }
        reveal.pendingCollapse = false
        if reveal.pendingShift > 0, let scroll = headProbe.scrollView {
            scroll.contentOffset.y -= reveal.pendingShift
            FeedMotion.ownShift -= reveal.pendingShift
        }
        reveal.pendingShift = 0
        fold()
    }

    /// Шапка ушла за верх ленты — свернули нажатием по тексту посреди чтения. Текст над экраном убирается сразу,
    /// а лента в том же кадре отматывается назад на столько же: на экране ничего не сдвигается, шапка встаёт к верху
    /// ленты, на место шапки первого сообщения. Дальше, как обычно, плавно закрывается только видимая часть.
    /// `false` — шапка и так на экране.
    private func foldFromMiddle() -> Bool {
        guard let scroll = headProbe.scrollView, let head = headProbe.top(in: scroll),
              let window = probe.top(in: scroll) else { return false }
        let landing = scroll.bounds.minY + scroll.adjustedContentInset.top
            + MessageFeed.topPad + FeedMetrics.headerExtra - FeedMetrics.hitOverhang
        let shift = min(landing - head, reveal.height)
        guard shift > 0.5 else { return false }
        // Видимая часть окна после отмотки: от его верха до низа экрана, не больше оставшегося текста.
        let visible = min(max(0, scroll.bounds.maxY - shift - window), reveal.height - shift)
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            cut = shift
            mask = visible
        }
        // Лента отмотается и анимация пойдёт, когда новое окно попадёт в раскладку.
        reveal.pendingShift = shift
        reveal.pendingCollapse = true
        return true
    }

    /// Нажатие по самому тексту сворачивает размышления там, где человек читает (выбор пользователя 28.11.2026
    /// по живому примеру). Касание, которым остановили катящуюся ленту, не считается; при открытой клавиатуре
    /// первое касание только убирает её, как по всей ленте.
    private func foldFromText() {
        guard open, !DrawerSwipe.blocksTaps else { return }
        if Keyboard.isEditing {
            Keyboard.hide()
            return
        }
        guard FeedMotion.settled else { return }
        Haptics.tap()
        collapse()
        if let memoryKey { ReasoningOpen.keys.remove(memoryKey) }
    }
}

/// Замеры раскрытого блока размышлений для окна маски. Класс, а не состояние: замеры не перерисовывают строку.
@MainActor
private final class RevealState {
    /// Полная высота блока.
    var height: CGFloat = 0
    /// Высота окна маски.
    var window: CGFloat = 0
    /// Блок построен и ждёт первого замера, чтобы раскрыться.
    var pendingOpen = false
    /// Окно мгновенно сжато до видимой части и ждёт раскладки, чтобы свернуться.
    var pendingCollapse = false
    /// На сколько отмотать ленту назад, когда срезанное сверху окно попадёт в раскладку.
    var pendingShift: CGFloat = 0
}

/// Слово с волной по буквам: каждая буква по очереди светлеет и чуть приподнимается.
/// Один `Text` с атрибутами на каждую букву (а не ряд отдельных букв): интервалы между буквами
/// те же, что у обычного текста, и ширина слова не меняется.
///
/// Это вид всех статусов работы в приложении (решение пользователя 18.11.2026: «все статусы — как
/// строка размышлений»): «Атом» с орбитами + слово с волной. Размер и цвет — у каждого места свои.
struct WaveText: View {
    let text: String
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    var color: Color = Theme.muted
    /// Волну не видно (закрытая шторка) — кадры не идут.
    @Environment(\.motionPaused) private var motionPaused

    var body: some View {
        // 30 кадров в секунду хватает волне (гребень проходит слово за 1,3 с); на экране 120 Гц она
        // пересчитывалась вчетверо чаще (аудит 20.11.2026).
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: motionPaused)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            if #available(iOS 18.0, *) {
                // Текст раскладывается один раз, а каждый кадр буквы только рисуются со своим подъёмом и
                // прозрачностью (`WaveRenderer`). Прежняя строка с атрибутами на каждую букву раскладывалась заново.
                Text(text)
                    .font(.system(size: size, weight: weight))
                    .foregroundStyle(color)
                    .textRenderer(WaveRenderer(time: time, lift: size / 10))
            } else {
                Text(wave(time: time))
            }
        }
        .frame(height: size + 5)
        .fixedSize()
        .accessibilityLabel(text)
    }

    /// Подъём буквы `index` в момент `time`, 0…1: гребень волны проходит слово за 1,3 с, между буквами 0,07 с.
    /// Без привязки к главному потоку: её зовёт и `WaveRenderer` при отрисовке.
    nonisolated static func rise(time: Double, index: Int) -> Double {
        let phase = ((time - Double(index) * 0.07).truncatingRemainder(dividingBy: 1.3) + 1.3)
            .truncatingRemainder(dividingBy: 1.3) / 1.3
        return phase < 0.6 ? sin(.pi * phase / 0.6) : 0
    }

    /// iOS 17: строка с атрибутами на каждую букву.
    private func wave(time: Double) -> AttributedString {
        var result = AttributedString()
        for (index, letter) in text.enumerated() {
            let lift = Self.rise(time: time, index: index)
            var piece = AttributedString(String(letter))
            piece.swiftUI.font = .system(size: size, weight: weight)
            piece.swiftUI.foregroundColor = color.opacity(0.45 + 0.55 * lift)
            piece.swiftUI.baselineOffset = size / 10 * lift
            result += piece
        }
        return result
    }
}

/// Волна по буквам при отрисовке уже разложенного текста (iOS 18+): буква светлеет и чуть поднимается.
@available(iOS 18.0, *)
private struct WaveRenderer: TextRenderer {
    let time: Double
    /// Наибольший подъём буквы, pt.
    let lift: CGFloat

    var displayPadding: EdgeInsets { EdgeInsets(top: lift, leading: 0, bottom: 0, trailing: 0) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var index = 0
        for line in layout {
            for run in line {
                for glyph in run {
                    let rise = WaveText.rise(time: time, index: index)
                    var copy = context
                    copy.opacity = 0.45 + 0.55 * rise
                    copy.translateBy(x: 0, y: -lift * rise)
                    copy.draw(glyph)
                    index += 1
                }
            }
        }
    }
}

/// Итоговая подпись строки размышлений: «<имя модели> · размышляла» или «Размышления».
/// `byLetter` — собрать по буквам (рассуждение закончилось на глазах); иначе текст стоит сразу.
/// В обоих случаях это один `Text` с одной и той же обрезкой имени: когда живой ответ становится
/// сохранённым сообщением, подпись не меняет ни ширину, ни текст.
private struct ReasoningTitle: View {
    let modelName: String?
    let byLetter: Bool
    @State private var start = Date()
    @State private var done = false

    /// Шаг между буквами и время въезда одной буквы, секунды.
    private static let step = 0.022
    private static let rise = 0.3

    private var name: String? {
        guard let modelName, !modelName.isEmpty else { return nil }
        return modelName.count > 26 ? String(modelName.prefix(25)) + "…" : modelName
    }

    private var parts: [(text: String, weight: Font.Weight, color: Color)] {
        guard let name else { return [("Размышления", .regular, Theme.muted)] }
        return [(name, .medium, Theme.ink.opacity(0.82)), (" · ", .regular, Theme.subtle), ("размышляла", .regular, Theme.muted)]
    }

    private var length: Int { parts.reduce(0) { $0 + $1.text.count } }

    var body: some View {
        Group {
            if byLetter, !done {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                    Text(title(elapsed: context.date.timeIntervalSince(start)))
                }
                .task {
                    let total = Double(length) * Self.step + Self.rise + 0.05
                    try? await Task.sleep(nanoseconds: UInt64(total * 1_000_000_000))
                    done = true
                }
            } else {
                Text(title(elapsed: nil))
            }
        }
        .lineLimit(1)
        .frame(height: 20)
    }

    /// Подпись; `elapsed` — секунды с начала сборки по буквам, `nil` — готовая.
    private func title(elapsed: Double?) -> AttributedString {
        var result = AttributedString()
        var index = 0
        for part in parts {
            for letter in part.text {
                var shown = 1.0
                if let elapsed {
                    let raw = min(max((elapsed - Double(index) * Self.step) / Self.rise, 0), 1)
                    shown = 1 - pow(1 - raw, 3)
                }
                var piece = AttributedString(String(letter))
                piece.swiftUI.font = .system(size: TextSize.note, weight: part.weight)
                piece.swiftUI.foregroundColor = part.color.opacity(shown)
                piece.swiftUI.baselineOffset = -7 * (1 - shown)
                result += piece
                index += 1
            }
        }
        return result
    }
}

/// Раскрытые рассуждения — шаги с заголовками на линии времени (вариант B из макета): у шага точка,
/// между точками тонкая линия, у идущего шага точка «дышит». Без абзацев и заголовков — обычный текст
/// с полосой слева, как раньше.
private struct ReasoningTimeline: View {
    let text: String
    let live: Bool
    /// Раскрытие: шаги появляются по очереди, линия растёт сверху вниз, точки выскакивают.
    @State private var appeared = false

    /// Задержка появления шага; дальние шаги не ждут дольше седьмого.
    private func delay(_ index: Int) -> Double { Double(min(index, 7)) * 0.04 }

    /// Появление при раскрытии — коротко и без отскока.
    private static let reveal = Animation.easeOut(duration: 0.22)

    var body: some View {
        content
            .onAppear { appeared = true }
    }

    @ViewBuilder
    private var content: some View {
        let steps = ReasoningSteps.parse(text)
        if steps.count == 1, steps[0].heading == nil {
            Text(InlineMarkdown.render(steps[0].body, size: 15))
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 14)
                .opacity(appeared ? 1 : 0)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.fillActive).frame(width: 3)
                        .scaleEffect(y: appeared ? 1 : 0.01, anchor: .top)
                }
                // Полоса — под центром «Атома» (20 pt) в строке выше.
                .padding(.leading, 8.5)
                .animation(Self.reveal, value: appeared)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(steps) { step in
                    let last = step.id == steps.count - 1
                    VStack(alignment: .leading, spacing: 3) {
                        if let heading = step.heading {
                            Text(heading)
                                .font(.system(size: TextSize.note, weight: .medium))
                                .foregroundStyle(Theme.ink)
                        }
                        if !step.body.isEmpty {
                            Text(InlineMarkdown.render(step.body, size: 15))
                                .font(.system(size: TextSize.note))
                                .foregroundStyle(Theme.muted)
                                .lineSpacing(4)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 24)
                    .opacity(appeared ? 1 : 0)
                    .offset(x: appeared ? 0 : -6)
                    // Отступ между шагами — внутри строки: линия ниже тянется до следующей точки.
                    .padding(.bottom, last ? 0 : 14)
                    // Точка и линия — поверх строки: так линия всегда ровно в высоту шага
                    // (в колонке рядом с текстом в ленте прокрутки она оставалась короткой).
                    .overlay(alignment: .topLeading) {
                        ZStack(alignment: .top) {
                            if !last {
                                Rectangle().fill(Theme.line)
                                    .frame(width: 1)
                                    .padding(.top, 12)
                                    .frame(maxHeight: .infinity, alignment: .top)
                                    .scaleEffect(y: appeared ? 1 : 0.01, anchor: .top)
                            }
                            Dot(pulsing: live && last)
                                .padding(.top, 2)
                                .scaleEffect(appeared ? 1 : 0.01)
                        }
                        .frame(width: 14)
                    }
                    .animation(Self.reveal.delay(delay(step.id)), value: appeared)
                }
            }
            // Точки — под центром «Атома» (20 pt) в строке выше.
            .padding(.leading, 3)
            .animation(Self.reveal, value: steps.count)
        }
    }

    /// Точка шага; у идущего шага плавно пульсирует.
    private struct Dot: View {
        let pulsing: Bool
        @Environment(\.motionPaused) private var motionPaused

        var body: some View {
            Group {
                if pulsing {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: motionPaused)) { context in
                        let time = context.date.timeIntervalSinceReferenceDate
                        Circle()
                            .fill(Theme.muted)
                            .frame(width: 7, height: 7)
                            .scaleEffect(1 + 0.4 * (0.5 + 0.5 * sin(time * 5)))
                    }
                } else {
                    Circle().fill(Theme.subtle).frame(width: 7, height: 7)
                }
            }
            .frame(width: 14, height: 9)
        }
    }
}
