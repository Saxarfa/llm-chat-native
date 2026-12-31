import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Экран чата: шапка, лента сообщений (или приветствие нового чата) и поле ввода у клавиатуры.
struct ChatScreen: View {
    @Environment(AppModel.self) private var model
    let onMenu: DrawerAction
    // Состояние редактирования приходит от самого UITextView: FocusState внутри
    // safeAreaBar в проверенной версии iOS не обновлялся при появлении курсора.
    @State private var composerFocused = false
    /// Приветствие нового чата и капсула появились (см. `playArrival`). Изначально true: если
    /// что-то пойдёт не так, экран остаётся видимым.
    @State private var arrived = true
    @State private var capsuleArrived = true
    @AppStorage("llm_new_year_style") private var snowing = false
    @State private var showParameters = false
    @State private var showBranches = false
    @State private var showContext = false
    /// Фрагмент базы знаний, открытый по номеру в тексте ответа.
    @State private var chunk: FeedSource?
    /// Сессия, стоимость которой открыта: id запоминается при открытии, и окно не пустеет, если сессию тем
    /// временем закрыли (например, удалили на сайте).
    @State private var costChat: CostChat?
    @State private var renaming: ChatSummary?
    @State private var deleting: ChatSummary?

    var body: some View {
        Group {
            if model.activeChatID == nil {
                // Без прокрутки: приветствие стоит по центру свободного места и вместе с ним
                // плавно поднимается за клавиатурой и опускается обратно, как у Claude
                // (внутри ScrollView с containerRelativeFrame оно прыгало). Смахивание вниз убирает клавиатуру.
                welcome
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        let snow = snowing && !model.incognitoMode
                        ZStack {
                            if snow {
                                FallingSnow().ignoresSafeArea(.container, edges: .top).transition(.opacity)
                            }
                        }
                        .animation(Theme.appear, value: snow)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Keyboard.hide() }
                    .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                        if value.translation.height > 30 { Keyboard.hide() }
                    })
                    .animation(Theme.appear, value: model.offline)
                    // Части приветствия появляются сами («Восход», `playArrival`), поэтому здесь только проявление.
                    .transition(.opacity)
            } else {
                ChatFeed(chunk: $chunk)
                    .contentShape(Rectangle())
                    .onTapGesture { Keyboard.hide() }
                    // Свой экземпляр ленты на каждый чат: позиция прокрутки не переносится.
                    .id(model.activeChatID)
                    // Переход между чатами: прежний уходит сразу, текст нового быстро проступает сам
                    // (`FeedEntrance` в `MessageFeed`). Две ленты разом, одна сквозь другую, здесь не рисуются.
                    .transition(.identity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.activeChatID)
        // Закрытие клавиатуры привязано только к содержимому, не к контейнеру панелей.
        .softEdgeBar(edge: .top, tint: Theme.canvas, hasScrollContent: model.activeChatID != nil) {
            VStack(spacing: 0) {
                header
                if model.offline {
                    OfflineBanner()
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .transition(.opacity)
                }
            }
            .animation(Theme.appear, value: model.offline)
        }
        .softEdgeBar(edge: .bottom, tint: Theme.canvas, hasScrollContent: model.activeChatID != nil) {
            // Текст поля капсула читает сама: прочитанный здесь, он пересчитывал бы весь экран на каждую букву.
            VStack(spacing: 0) {
                ComposerBar(focused: $composerFocused, onCost: { costChat = CostChat(id: $0) })
                    // В новом чате капсула проявляется после логотипа; в открытом чате стоит всегда.
                    // (только при запуске: при переходе из открытого чата капсула уже на экране и не мигает).
                    .opacity(capsuleArrived ? 1 : 0)
                    .offset(y: capsuleArrived ? 0 : 12)
                    .animation(.spring(response: 0.5, dampingFraction: 0.86).delay(0.4), value: capsuleArrived)
                if !composerFocused { SectionBar().transition(.opacity) }
            }
            .animation(Theme.keyboardMorph, value: composerFocused)
        }
        .onAppear {
            // Один раз за запуск: при возврате из студии или «Недавних» экран создаётся заново,
            // и появление с миганием капсулы повторялось бы. В режиме снимков не играем вовсе —
            // тесты снимают экран через секунду, приветствие к этому времени ещё не доиграно.
            guard model.activeChatID == nil, model.preview == nil, !Arrival.played else { return }
            Arrival.played = true
            playArrival(capsule: true)
        }
        .onChange(of: model.activeChatID == nil) { _, fresh in
            guard fresh else { return }
            // Новая сессия: следующий вход в любой чат снова играет въезд сообщений.
            FeedEntry.lastChat = nil
            if model.preview == nil { playArrival(capsule: false) }
        }
        // Начатая правка здесь не сбрасывается: экран создаётся заново и при возврате из другого раздела.
        .task(id: model.activeChatID) { await model.loadThread() }
        // Кнопки остановки у прежней сессии уже нет.
        .onChange(of: model.activeChatID) { ReadAloud.shared.stop() }
        // Картинка — поверх экрана (под ней размыт сам чат); видео — отдельным окном с плеером.
        .overlay { ViewerLayer() }
        .background { VideoCover() }
        .sheet(isPresented: $showParameters) {
            ModelSettingsSheet()
        }
        .sheet(isPresented: $showBranches) {
            BranchesSheet()
        }
        .sheet(isPresented: $showContext) { ContextSheet() }
        .sheet(item: $chunk) { KnowledgeSourceSheet(source: $0) }
        .sheet(item: $costChat) { chat in
            ChatCostSheet(chatID: chat.id)
        }
        .chatActions(renaming: $renaming, deleting: $deleting)
        .confirmationDialog(model.pendingDelete?.isUser == true ? "Удалить сообщение?" : "Удалить ответ?",
                            isPresented: Binding(get: { model.pendingDelete != nil },
                                                 set: { if !$0 { model.pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let message = model.pendingDelete {
                    Task { await model.deleteMessage(message) }
                }
                model.pendingDelete = nil
            }
            Button("Отмена", role: .cancel) { model.pendingDelete = nil }
        }
        .onAppear {
            if model.preview == .parameters || model.preview == .phoneParameters { showParameters = true }
            if model.preview == .branches { showBranches = true }
            if model.preview == .cost, let id = model.activeChatID { costChat = CostChat(id: id) }
        }
    }

    /// Стеклянные кнопки 44 pt в 20 pt от краёв.
    /// В правой капсуле новой сессии — снег и инкогнито. У открытой — новая сессия и меню.
    private var header: some View {
        let incognito = model.incognitoMode
        return ZStack {
            if incognito {
                Text("Инкогнито")
                    .font(.system(size: TextSize.body, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .transition(.opacity)
                    .accessibilityIdentifier("chat.incognitoTitle")
            }
            HStack(spacing: 8) {
                CircleIconButton(symbol: "line.3.horizontal", label: "Меню", action: { onMenu() })
                Spacer(minLength: 0)
                if let chat = model.activeChat, !chat.temporary {
                    openChatCapsule(chat)
                        .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .trailing)))
                } else if !incognito {
                    newChatCapsule
                        .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .trailing)))
                } else {
                    incognitoButton
                        .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .trailing)))
                }
            }
        }
        .animation(Theme.spring, value: model.activeChatID == nil)
        .animation(Theme.spring, value: incognito)
        .padding(.horizontal, Theme.headerInset)
        .frame(height: Theme.headerButton)
    }

    /// В меню остаются название сессии и данные контекста.
    private func openChatCapsule(_ chat: ChatSummary) -> some View {
        HStack(spacing: 0) {
            headerIcon(label: "Новая сессия", action: { model.activeChatID = nil }) {
                LineIcon("square.and.pencil", size: Theme.headerGlyph)
            }
            .accessibilityIdentifier("chat.new")
            Menu {
                Section(chat.title) {
                    ContextMenuItem {
                        Keyboard.hide()
                        showContext = true
                    }
                }
                Button {
                    openParameters()
                } label: {
                    Label("Настройки модели", icon: "slider.horizontal.3")
                }
                Button {
                    Keyboard.hide()
                    showBranches = true
                } label: {
                    Label("Ветки сессии", icon: "arrow.triangle.branch")
                }
                // Как «Стоимость» в меню чата на сайте: журнал токенов облачных моделей по ценам с сайта.
                if Prices.shown {
                    Button {
                        Keyboard.hide()
                        costChat = CostChat(id: chat.id)
                    } label: {
                        Label("Стоимость", icon: "dollarsign.circle")
                    }
                }
                Divider()
                ChatMenuItems(chat: chat, onRename: { renaming = chat }, onDelete: { deleting = chat })
            } label: {
                LineIcon("ellipsis", size: Theme.headerGlyph)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .frame(width: 48, height: Theme.headerButton)
                    .contentShape(Rectangle())
            }
            .modifier(DrawerLock())
            .accessibilityLabel("Ещё")
            .accessibilityIdentifier("chat.more")
        }
        .glassChrome(Capsule())
    }

    private var newChatCapsule: some View {
        HStack(spacing: 0) {
            headerIcon(label: snowing ? "Выключить снег" : "Включить снег", action: {
                snowing.toggle()
            }) {
                IconSwap(snowing ? "snowflake" : "snowflake.slash", size: IconSize.tab)
            }
            .accessibilityIdentifier("chat.snow")
            headerIcon(label: "Инкогнито", action: { model.toggleIncognito() }) {
                GhostGlyph(lineWidth: 1.5)
                    .frame(width: 18, height: 20)
            }
            .accessibilityIdentifier("chat.incognito")
        }
        .glassChrome(Capsule())
    }

    /// Режим «Инкогнито»: светлый круг с призраком, как у Claude; нажатие выходит из режима.
    private var incognitoButton: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            model.toggleIncognito()
        } label: {
            GhostGlyph(lineWidth: 1.6)
                .frame(width: 18, height: 20)
                .foregroundStyle(Theme.buttonPrimaryText)
                .frame(width: Theme.headerButton, height: Theme.headerButton)
                .glassChrome(Circle(), tint: Theme.buttonPrimary)
                .contentShape(Circle())
        }
        .glassPressStyle()
        .accessibilityLabel(model.activeChatID == nil ? "Выключить инкогнито" : "Закрыть сессию инкогнито")
        .accessibilityIdentifier("chat.incognitoOff")
    }

    /// Половина капсулы шапки: 48×44, глиф ~18 pt.
    private func headerIcon<Glyph: View>(label: String, action: @escaping () -> Void,
                                        @ViewBuilder content: () -> Glyph) -> some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            action()
        } label: {
            content()
                .foregroundStyle(Theme.ink.opacity(0.92))
                .frame(width: 48, height: Theme.headerButton)
                .contentShape(Rectangle())
        }
        .glassPressStyle()
        .accessibilityLabel(label)
    }

    private func openParameters() {
        Keyboard.hide()
        Haptics.tap()
        showParameters = true
    }

    /// Приветствие новой сессии; в режиме «Инкогнито» — призрак и пояснение, как у Claude.
    private var welcome: some View {
        ZStack {
            if model.incognito {
                VStack(spacing: 16) {
                    GhostGlyph(filled: true)
                        .frame(width: 30, height: 33)
                        .foregroundStyle(Theme.ink)
                    Text("Сессия без истории")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .accessibilityIdentifier("chat.incognitoWelcome")
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                // С клавиатурой («Вместе с клавиатурой», выбрано пользователем 23.11.2026) логотип и приветствие
                // остаются: стоят по центру свободного места, поднимаются с ним и чуть уменьшаются. Ничего не гаснет
                // и не подменяется — прежний переезд приветствия в поле ввода требовал совпадения двух текстов.
                VStack(spacing: 14) {
                    SeleneMark(size: 36, shown: arrived)
                    GreetingLine(text: Self.greeting(model), shown: arrived)
                }
                .scaleEffect(typing ? 0.92 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(Theme.keyboardMorph, value: typing)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.22), value: model.incognito)
    }

    /// Печатают в новой сессии: приветствие чуть уменьшается.
    private var typing: Bool { composerFocused && !model.incognito }

    /// Появление нового чата «Восход»: волна, из-за неё луна, приветствие по словам, капсула
    /// проявляется и чуть поднимается. Прячем без анимации, показываем следующим тактом — тогда
    /// отложенные анимации играют только на появление.
    private func playArrival(capsule: Bool) {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            arrived = false
            if capsule { capsuleArrived = false }
        }
        DispatchQueue.main.async {
            arrived = true
            capsuleArrived = true
        }
    }

    static func greeting(_ model: AppModel) -> String {
        if let actor = model.activeActor { return actor.greeting.isEmpty ? actor.name : actor.greeting }
        if Calendar.current.component(.hour, from: Date()) < 6 { return "Привет, сова" }
        guard let name = model.user?.shownName, !name.isEmpty else { return "Привет" }
        return "Привет, \(name)"
    }
}

/// Лента и ссылки на фрагменты базы знаний из ответов. Отдельным видом: действие ссылки не сравнить с прежним, и созданное
/// в теле экрана оно на каждый его пересчёт заставляло бы сверять окружение всю ленту.
private struct ChatFeed: View {
    @Environment(AppModel.self) private var model
    @Binding var chunk: FeedSource?

    var body: some View {
        MessageFeed()
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == FeedSource.chunkScheme, let id = url.host else { return .systemAction }
                chunk = model.source(ofChunk: id)
                return .handled
            })
    }
}

/// Открытая картинка. Читает её сам, иначе с началом и концом полёта пересчитывался бы весь экран.
struct ViewerLayer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let item = model.viewer, !item.isVideo {
            ImageViewer(item: item) { model.viewer = nil }
                .id(item.id)
        }
    }
}

/// Открытое видео — отдельным окном с плеером.
private struct VideoCover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .fullScreenCover(item: Binding(get: { model.viewer?.isVideo == true ? model.viewer : nil },
                                           set: { model.viewer = $0 })) { item in
                if case .video(_, let url) = item.source {
                    VideoViewer(url: url)
                }
            }
    }
}

/// «Контекст» в меню сессии. Занятость растёт с каждым куском ответа, поэтому читается здесь, а не в теле экрана.
private struct ContextMenuItem: View {
    @Environment(AppModel.self) private var model
    let open: () -> Void

    var body: some View {
        if let share = model.activeContext?.fraction {
            Button(action: open) {
                Label("Контекст · \(ContextSheet.percent(share))", icon: "gauge.with.dots.needle.67percent")
            }
            .accessibilityIdentifier("chat.context")
        }
    }
}

/// Сессия для окна «Стоимость» (`sheet(item:)`).
struct CostChat: Identifiable {
    let id: String
}

/// Появление нового чата при запуске уже сыграно (см. `ChatScreen.playArrival`).
enum Arrival {
    static var played = false
}

/// Приветствие нового чата: при появлении проступает по словам. Если слова в строку не помещаются
/// (длинное имя) — обычный текст в несколько строк, проявляется целиком.
private struct GreetingLine: View {
    let text: String
    let shown: Bool

    var body: some View {
        let words = text.split(separator: " ").map(String.init)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                ForEach(words.indices, id: \.self) { index in
                    Text(words[index])
                        .opacity(shown ? 1 : 0)
                        .animation(.easeOut(duration: 0.4).delay(0.6 + Double(index) * 0.12), value: shown)
                }
            }
            .fixedSize()
            Text(text)
                .multilineTextAlignment(.center)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.4).delay(0.6), value: shown)
        }
        .font(Theme.display(TextSize.greeting))
        .foregroundStyle(Theme.ink.opacity(0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// Поле ввода, как у Claude. Без клавиатуры — строка-капсула: «+», подсказка, микрофон, «Отправить».
/// С клавиатурой (или когда уже есть текст и вложения) — карточка в две строки: сверху текст,
/// снизу «+», модель, микрофон и «Отправить»; пока модель отвечает — «Стоп», а набранный вопрос
/// встаёт в очередь.
struct ComposerBar: View {
    @Environment(AppModel.self) private var model
    @Binding var focused: Bool
    let onCost: (String) -> Void
    @State private var showModels = false
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var compactRequested = false
    @State private var showTools = false
    /// Что выбрали в меню «+»: открывается, когда меню закрылось.
    @State private var pendingSource: ComposerToolsSheet.Source?
    @State private var picked: [PhotosPickerItem] = []
    @State private var dictation = Dictation()
    /// Окно моделей открыли при клавиатуре: карточка не складывается в строку, пока оно открыто,
    /// а с его закрытием клавиатура возвращается (просьба пользователя 18.11.2026).
    @State private var returnFocus = false
    /// Подпись чипа, замороженная на время окна выбора: под окном смену не видно, поэтому новая
    /// подпись встаёт после его закрытия, с анимацией (`chipMotion`).
    @State private var heldChip: ChipLabel?
    @State private var showContext = false
    @State private var showModelSettings = false
    @AppStorage("llm_new_year_style") private var snowing = false

    /// Смена модели из окна выбора — «счётчик уровня» (выбор пользователя 23.11.2026): название
    /// перетекает через размытие, уровень прокручивается, ширина чипа идёт той же пружиной.
    private static let chipMotion = Animation.spring(response: 0.42, dampingFraction: 0.72)
    /// Пауза после начала закрытия окна, чтобы смена пришлась на уже открывшийся чип.
    private static let chipDelay: Duration = .milliseconds(180)

    /// Модель телефона читает текст, код и документы: их текст достаёт сам телефон.
    private static let phoneTypes: [UTType] = {
        var types: [UTType] = [.text, .plainText, .sourceCode, .json, .xml, .commaSeparatedText, .html, .rtf, .pdf,
                               .png, .jpeg, .webP, .heic]
        for kind in ["md", "markdown", "docx", "xlsx", "csv", "log", "yaml", "yml", "toml", "ini"] {
            if let type = UTType(filenameExtension: kind) { types.append(type) }
        }
        return types
    }()

    private var fileTypes: [UTType] {
        let id = model.activeModelID
        if PhoneModelID.isPhone(id) { return Self.phoneTypes }
        // UTType для редких расширений создаём только при открытии «Файлов», а не при каждом вводе.
        guard showFiles else { return [.data] }
        return [.text, .sourceCode, .json, .xml] + AttachmentPrep.extensions(for: id).sorted().compactMap { UTType(filenameExtension: $0) }
    }

    /// Текст поля. Меняется на каждую букву, поэтому читает его только капсула.
    private var text: String {
        get { model.composerText }
        nonmutating set { model.composerText = newValue }
    }

    private var attachmentProblem: String? {
        model.editing == nil ? AttachmentPrep.problem(model.draftAttachments, model: model.activeModelID) : nil
    }

    private var hasText: Bool {
        text.contains { !$0.isWhitespace } || (model.editing == nil && !model.draftPastes.isEmpty)
    }

    private var canSend: Bool {
        if model.attachmentsBusy || attachmentProblem != nil || model.branchBusy { return false }
        if let id = model.activeChatID, model.threadChatID != id || model.threadState == .loading { return false }
        if let editing = model.editing { return hasText || !editing.attachments.isEmpty }
        return hasText || !model.draftAttachments.isEmpty
    }

    /// Карточка в две строки — когда печатают или уже есть что отправить; иначе строка-капсула.
    private var expanded: Bool {
        focused || hasText || model.editing != nil || !model.draftAttachments.isEmpty
            || model.attachmentsBusy || dictation.active || returnFocus
    }

    /// Подпись чипа целиком: модель и уровень рассуждений. Смена не из окна выбора (другая сессия)
    /// не анимируется — новая подпись встаёт сразу (просьба пользователя 22.11.2026).
    private var chipText: String { model.activeModelName + "·" + (reasoning.text ?? "") }

    private var liveChip: ChipLabel {
        let id = model.activeModelID
        let thinking = reasoning
        var label = ChipLabel(modelID: id, name: model.activeModelName, short: model.activeModelName, level: thinking.text, bulb: thinking.toggle)
        guard PhoneModelID.isPhone(id) else { return label }
        let file = PhoneModelID.file(of: id)
        if label.name == PhoneModelNames.display(id) { label.short = PhoneModelNames.title(file) }
        if model.phone.loadingFile == file {
            label.memory = .loading
        } else {
            label.memory = model.phone.loadedFile == file ? .ready : .away
        }
        return label
    }

    /// От чего зависит занятость контекста: поменялось — кружок пересчитывается.
    private var contextKey: [String] {
        [model.activeChatID ?? "", model.activeModelID, model.activeBranchID, String(model.summaryRevision),
         model.panelChoice?.level ?? "", String(model.thread.count), model.activeLive == nil ? "" : "live",
         model.threadState == .loaded ? "loaded" : "", model.phone.loadedFile ?? "", String(model.phone.contextSize)]
    }

    /// Окно выбора закрывается — замороженная подпись отпускается с анимацией.
    private func releaseChip() {
        Task {
            try? await Task.sleep(for: Self.chipDelay)
            guard !showModels else { return }
            withAnimation(Self.chipMotion) { heldChip = nil }
        }
    }

    var body: some View {
        let live = model.activeLive
        let expanded = self.expanded
        let choices: [SlashCommand] = focused && text.first == "/" ? SlashCommand.suggestions(text, from: commands) : []
        let snow = snowing && !model.incognitoMode
        let parts = CapsuleParts(busy: model.attachmentsBusy, answering: live != nil, dictating: dictation.active,
                                 pastes: model.draftPastes.count, editing: model.editing?.id, problem: dictation.problem)
        VStack(spacing: 8) {
            if !choices.isEmpty { CommandMenu(commands: choices, choose: perform) }
            if let problem = attachmentProblem {
                Text(problem)
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = model.sendError {
                errorBanner(error, onRetry: canRetry(error) ? submit : nil)
            }
            if let problem = dictation.problem {
                errorBanner(problem, onClose: { dictation.problem = nil })
            }
            ForEach(model.activeQueue) { item in
                queuedRow(item)
            }
            VStack(spacing: 0) {
                card(live: live, expanded: expanded)
                    .overlay(alignment: .top) {
                        ZStack {
                            if snow && model.activeChatID == nil && !expanded {
                                ComposerSnow().allowsHitTesting(false).transition(.opacity)
                            }
                        }
                        .animation(Theme.appear, value: snow)
                    }
                if Prices.shown || model.preview == .cost, let chat = model.activeChat, !chat.temporary, !model.offline {
                    SessionCostBadge(chat: chat, open: onCost)
                        .id(chat.id)
                }
            }
        }
        .padding(.horizontal, expanded ? 7 : 16)
        .padding(.top, 6)
        // Без клавиатуры под капсулой — панель разделов, отступ до неё задаёт она.
        .padding(.bottom, focused ? 8 : 0)
        // Размытием под капсулой управляет softEdgeBar родительского экрана.
        .animation(Theme.keyboardMorph, value: expanded)
        .animation(Theme.keyboardMorph, value: focused)
        .animation(.easeOut(duration: 0.15), value: canSend)
        .animation(.easeOut(duration: 0.18), value: model.sendError)
        .animation(.easeOut(duration: 0.18), value: model.draftAttachments)
        .animation(Theme.appear, value: choices.isEmpty)
        .animation(.easeOut(duration: 0.18), value: model.activeQueue)
        // Последним: раскрытие и фокус, если меняются в том же такте, идут по своей кривой — она ближе к содержимому.
        .animation(Theme.appear, value: parts)
        .sheet(isPresented: $showModels, onDismiss: confirmFocus) {
            ModelPickerSheet(height: model.panel.layout.height)
        }
        // Окно начало закрываться — клавиатура возвращается сразу, вместе с его уходом.
        .onChange(of: showModels) { _, open in
            guard !open else { return }
            if returnFocus { focused = true }
            releaseChip()
        }
        .sheet(isPresented: $showTools, onDismiss: openPending) {
            ComposerToolsSheet { source in pendingSource = source }
        }
        .sheet(isPresented: $showContext, onDismiss: { compactRequested = false; confirmFocus() }) {
            ContextSheet(requestCompact: compactRequested)
        }
        .sheet(isPresented: $showModelSettings) {
            ModelSettingsSheet()
        }
        .onChange(of: showContext) { _, open in
            if !open, returnFocus { focused = true }
        }
        // Поставили курсор — модель телефона грузится, пока пишется вопрос.
        .onChange(of: focused) { _, focused in
            if focused { model.phone.preload(model.activeModelID) }
        }
        .task(id: contextKey) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await model.measureContext()
        }
        // Закончили с «+» — капсула поднимается вместе с клавиатурой (просьба пользователя 18.11.2026):
        // сразу, как меню начало уходить, а если из него открыли камеру, «Фото» или «Файлы» — после них.
        .onChange(of: showTools) { _, open in
            if !open, returnFocus, pendingSource == nil { focused = true }
        }
        .onChange(of: showPhotos) { _, open in if !open { finishTools() } }
        .onChange(of: showFiles) { _, open in if !open { finishTools() } }
        .onChange(of: showCamera) { _, open in if !open { finishTools() } }
        // Без перекодировки в JPEG: снимок всё равно сжимаем сами, а она стоит секунды.
        .photosPicker(isPresented: $showPhotos, selection: $picked, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFiles,
                      allowedContentTypes: fileTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { await model.addFiles(urls) }
            }
        }
        // Модель дописала ответ (или открыт другой чат) — уходит следующий вопрос из очереди.
        .onChange(of: model.queueDestination, initial: true) { _, ready in
            if ready != nil { model.runQueue() }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                if let image { Task { await model.addCamera(image) } }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            if [.models, .phoneModels, .phoneSettings, .phoneMemory, .actors].contains(model.preview) { showModels = true }
            if model.preview == .tools { showTools = true }
            if model.preview == .context { showContext = true }
            if model.preview == .phoneLoading { focused = true }
        }
        .onChange(of: model.draftKey) { _, _ in dictation.stop() }
        .onChange(of: model.draftPlace, initial: true) { _, _ in model.settleDraft() }
        // Ушли в другой раздел: капсулы больше нет, и остановить запись было бы нечем.
        .onDisappear { dictation.cancel() }
        .onChange(of: model.editing) { _, message in
            // В поле теперь другой текст. Распознанное уже стоит в своём.
            dictation.cancel()
            if message != nil { focused = true }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await model.addPhotos(items) }
        }
    }

    // Размеры сняты со снимков приложения Claude на этом же iPhone (3 px = 1 pt):
    // строка — высота 50, кнопки 36 с полем 7–8; карточка с клавиатурой — высота 96,
    // текст 16 pt сверху (поле 16), ряд кнопок 36 снизу (поле 7).
    private func card(live: AppModel.LiveState?, expanded: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? Radius.panel : Radius.composer, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if model.editing != nil {
                editBanner
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            } else if !model.draftAttachments.isEmpty || !model.draftPastes.isEmpty || model.attachmentsBusy {
                DraftAttachmentStrip()
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }
            // Одно и то же поле в обоих видах (меняются только отступы) — фокус не теряется.
            ZStack(alignment: .bottom) {
                ComposerInput(text: Binding(get: { model.composerText }, set: { model.composerText = $0 }),
                              focused: $focused, placeholder: placeholder,
                              maximumLines: expanded ? 8 : 1, onPaste: model.editing == nil ? { model.draftPastes.append($0) } : nil)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(placeholder)
                                .font(.system(size: TextSize.reading))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                // Новая подсказка (правка сообщения, открытая сессия) въезжает сверху.
                                .id(placeholder)
                                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -16)),
                                                        removal: .opacity))
                        }
                    }
                    // UIKit уже показывает первый символ — подсказка не должна таять поверх него.
                    .animation(nil, value: text.isEmpty)
                    // Палец ведёт курсор или край выделения, а не шторку. Из пустого поля свайп её по-прежнему открывает.
                    // Имя поля — до метки: иначе его получает и она.
                    .accessibilityIdentifier("chat.input")
                    .background { if focused, !text.isEmpty { TouchMarker() } }
                    // Пока поле не в фокусе, текст подсказки не ловит касания: иначе палец «таскал»
                    // её вверх-вниз (внутренняя прокрутка поля). Нажатие ловит подложка карточки.
                    .allowsHitTesting(focused)
                    .padding(.leading, expanded ? 13 : (model.panel.layout.tools.contains(.attach) ? 64 : 18))
                    .padding(.trailing, expanded ? 13 : (model.panel.layout.tools.contains(.mic) ? 96 : 54))
                    .padding(.top, expanded ? 16 : 18)
                    .padding(.bottom, expanded ? 65 : 18)
                controls(live: live, expanded: expanded)
            }
        }
        // Подложка ставит фокус. Она под кнопками, поэтому нажатие «Отправить» не возвращает клавиатуру.
        .background {
            shape.fill(expanded ? Theme.capsuleOpen : Theme.capsule)
                .onTapGesture { focused = true }
        }
        .overlay(shape.strokeBorder(Theme.capsuleLine).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
    }

    /// Место в ряду кнопок. У «+» и микрофона оно одно и в строке, и в карточке: при раскрытии они едут, а не двоятся.
    private enum Slot: Hashable {
        case tool(PanelTool), gap
    }

    private func slots(_ tools: [PanelTool], expanded: Bool) -> [Slot] {
        if expanded { return tools.map { .tool($0) } }
        var row: [Slot] = [.gap]
        if tools.contains(.attach) { row.insert(.tool(.attach), at: 0) }
        if tools.contains(.mic) { row.append(.tool(.mic)) }
        return row
    }

    /// На узкой капсуле оставляем место для остановки и отправки даже с шестью инструментами.
    private func controls(live: AppModel.LiveState?, expanded: Bool) -> some View {
        var tools = model.panel.layout.tools
        // Если панель изменили во время диктовки, кнопка остановки нужна до её завершения.
        if dictation.active && !tools.contains(.mic) { tools.append(.mic) }
        let dense = tools.count > 4 || (live != nil && hasText)
        // В строке круглая кнопка включает диктовку, в карточке отправляет: это один вид, меняется только значок.
        let voice = live == nil && !expanded && tools.contains(.mic)
        return HStack(spacing: expanded && dense ? 4 : 8) {
            ForEach(slots(tools, expanded: expanded), id: \.self) { slot in
                switch slot {
                case .gap: Spacer(minLength: 4)
                case .tool(let tool): toolButton(tool, dense: dense)
                }
            }
            if live != nil {
                roundAction(symbol: "stop.fill", label: "Остановить ответ", style: .stop,
                            active: live?.stopping != true) {
                    Task { await model.stop() }
                }
                if model.editing == nil && (hasText || !model.draftAttachments.isEmpty) {
                    roundAction(symbol: "arrow.up", label: "Добавить в очередь", style: .send,
                                active: canSend, action: submit)
                        .transition(.scale.combined(with: .opacity))
                }
            } else {
                mainAction(voice: voice)
            }
        }
        .padding(.horizontal, expanded ? 8 : 10)
        .padding(.bottom, expanded ? 8 : 10)
    }

    private func mainAction(voice: Bool) -> some View {
        let edit = model.editing != nil
        let symbol: String = voice ? "waveform" : edit ? "checkmark" : "arrow.up"
        let label: String = voice ? "Надиктовать сообщение" : edit ? "Сохранить правку" : "Отправить"
        let ready: Bool = voice || canSend
        return roundAction(symbol: symbol, label: label, style: ready ? .send : .idle, active: ready) {
            if voice { toggleDictation() } else { submit() }
        }
    }

    @ViewBuilder
    private func toolButton(_ tool: PanelTool, dense: Bool) -> some View {
        switch tool {
        case .model:
            modelButton
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        case .attach:
            if model.editing == nil { attachButton }
        case .mic:
            if model.editing == nil { micButton }
        case .context:
            ComposerContext(compact: dense, open: openContext)
        case .search:
            searchMenu
        case .reasoning:
            if !model.panelLevels(model.activeModelID).isEmpty { levelMenu }
        }
    }

    private var searchMenu: some View {
        Menu {
            Picker("Веб-поиск", selection: Binding(get: { model.activeSearchMode }, set: { value in
                Haptics.tap()
                Task { await model.setSearchMode(value) }
            })) {
                ForEach(ChatParameters.searchModes) { Text($0.label).tag($0.value) }
            }
        } label: {
            toolIcon("globe", active: model.activeSearchMode == "forced")
                .opacity(model.activeSearchMode == "disabled" ? 0.55 : 1)
        }
        .disabled(model.activeChatID != nil && model.activeChatID.flatMap { model.chatMeta[$0] } == nil)
        .modifier(DrawerLock())
        .accessibilityIdentifier("composer.search")
    }

    private var levelMenu: some View {
        let id = model.activeModelID
        return Menu {
            Picker("Рассуждения", selection: Binding(get: { model.panelLevel }, set: { value in
                Haptics.selection()
                Task { await model.setPanelLevel(value, modelID: id) }
            })) {
                ForEach(model.panelLevels(id)) { Text($0.label).tag($0.value) }
            }
            if model.panelChoice != nil {
                Button("По настройкам модели") { model.panelChoices[model.activeChatID ?? ""] = nil }
            }
        } label: {
            toolIcon("lightbulb", active: !["off", "none"].contains(model.panelLevel))
        }
        .modifier(DrawerLock())
        .accessibilityIdentifier("composer.reasoning")
    }

    private func toolIcon(_ name: String, active: Bool) -> some View {
        LineIcon(name, size: IconSize.action).foregroundStyle(active ? Theme.accent : Theme.ink)
            .frame(width: 36, height: 36)
            .background(active ? Theme.accent.opacity(0.16) : Theme.capsuleControl, in: Circle())
            .modifier(ControlHit(size: 36))
    }

    /// «Повторить» в плашке — когда в поле снова то же неушедшее сообщение и его можно отправить.
    private func canRetry(_ error: String) -> Bool {
        model.drafts.unsent == error && canSend && model.activeLive == nil && model.editing == nil
    }

    /// Плашка ошибки: касание по ней или крестик прячут её; у неушедшего сообщения есть «Повторить».
    private func errorBanner(_ error: String, onRetry: (() -> Void)? = nil,
                             onClose: (() -> Void)? = nil) -> some View {
        let close = {
            if let onClose { onClose() } else { model.sendError = nil }
        }
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return HStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LineIcon("exclamationmark.circle", size: TextSize.note)
                Text(error)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.danger)
            .padding(.vertical, 12)
            if let onRetry {
                Button(action: onRetry) {
                    Text("Повторить")
                        .font(.system(size: TextSize.note, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Theme.fill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("composer.retry")
            }
            Button(action: close) {
                LineIcon("xmark", size: IconSize.badge, weight: .semibold)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Скрыть сообщение")
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .background(Theme.surface, in: shape)
        .contentShape(shape)
        .onTapGesture(perform: close)
        .transition(.opacity)
    }

    private var editBanner: some View {
        HStack(spacing: 8) {
            LineIcon("pencil", size: IconSize.inline)
            Text("Правка сообщения")
                .font(.system(size: TextSize.caption, weight: .medium))
            Spacer(minLength: 8)
            Button {
                model.editing = nil
            } label: {
                LineIcon("xmark", size: IconSize.badge, weight: .semibold)
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel("Отменить правку")
        }
        .foregroundStyle(Theme.muted)
        .padding(.leading, 6)
    }

    private var attachButton: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            // Карточка ввода держится, пока открыто меню, а после него возвращается клавиатура.
            returnFocus = true
            Keyboard.hide()
            Haptics.tap()
            showTools = true
        } label: {
            LineIcon("plus", size: IconSize.row)
                .foregroundStyle(Theme.ink.opacity(0.9))
                .frame(width: 36, height: 36)
                .background(Theme.capsuleControl, in: Circle())
                .modifier(ControlHit(size: 36))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Вложения и инструменты")
        .accessibilityIdentifier("composer.tools")
    }

    /// Окно ушло совсем. Фокус ставится ещё в начале его ухода, но поле ждёт лишь ~1,2 с (`ComposerInput.retryFocus`):
    /// если окно закрывалось дольше, клавиатура возвращается здесь.
    private func confirmFocus() {
        // Уже открыли следующее окно — клавиатуру вернёт оно.
        guard !showModels, !showTools, !showContext else { return }
        if returnFocus { focused = true }
        returnFocus = false
    }

    /// Открытый из меню «+» выбор фото, камера или файлы закрылись: клавиатура обратно.
    private func finishTools() {
        guard returnFocus else { return }
        returnFocus = false
        focused = true
    }

    private func openPending() {
        guard let source = pendingSource else {
            // Меню закрыли без камеры/фото/файлов.
            confirmFocus()
            return
        }
        pendingSource = nil
        switch source {
        case .camera: showCamera = true
        case .photo: showPhotos = true
        case .file: showFiles = true
        case .settings:
            returnFocus = false
            showModelSettings = true
        }
    }

    /// Вопрос в очереди над полем ввода: отменить или (если не ушёл) повторить.
    private func queuedRow(_ item: QueuedMessage) -> some View {
        let title = item.text.isEmpty ? item.attachments.first?.name ?? "Вложение" : SelectedText.title(item.text)
        let sameBranch = model.activeBranchID == item.branch
        let label = !sameBranch ? "В другой ветке" : item.failed ? "Не ушло" : "В очереди"
        return HStack(spacing: 8) {
            LineIcon(item.failed ? "exclamationmark.circle" : "clock", size: IconSize.inline)
            Text("\(label): «\(title)»")
                .font(.system(size: TextSize.caption))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.failed {
                Button {
                    guard text.isEmpty, model.draftAttachments.isEmpty, model.draftPastes.isEmpty, model.editing == nil else { return }
                    model.cancelQueued(item)
                    model.sendError = nil
                    text = item.text
                    model.draftAttachments = item.attachments
                    focused = true
                } label: {
                    LineIcon("pencil", size: IconSize.inline).frame(width: 38, height: 40).contentShape(Rectangle())
                }
                .disabled(!text.isEmpty || !model.draftAttachments.isEmpty || !model.draftPastes.isEmpty || model.editing != nil || model.attachmentsBusy)
                Button {
                    model.retryQueued(item)
                } label: {
                    LineIcon("arrow.clockwise", size: IconSize.inline, weight: .semibold)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(!sameBranch)
                .accessibilityLabel("Повторить")
            }
            Button {
                model.cancelQueued(item)
            } label: {
                LineIcon("xmark", size: IconSize.badge, weight: .semibold)
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Убрать из очереди")
        }
        .foregroundStyle(item.failed ? Theme.danger : Theme.muted)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 40)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .accessibilityIdentifier("composer.queued")
        .transition(.opacity)
    }

    /// Подсказка в пустом поле. Без имени модели: «Ответьте Gemini 4 Hydrogen» читалось криво
    /// (замечание пользователя 13.11.2026); модель и так видна на чипе.
    private var placeholder: String {
        if model.editing != nil { return "Исправьте сообщение" }
        guard model.activeChatID == nil else { return "Напишите сообщение" }
        return "Спросите Selene"
    }

    /// Рассуждения рядом с названием модели: уровень словом («Средний») или «вкл/выкл» — лампочкой.
    private var reasoning: (text: String?, toggle: Bool) {
        let id = model.activeModelID
        if let choice = model.panelChoice {
            return (model.panelLevelName(choice), false)
        }
        let config = model.activeConfig
        if PhoneModelID.isPhone(id) {
            return (config["thinking"] as? Bool) == true ? ("Рассуждения", true) : (nil, false)
        }
        switch model.settings.reasoning(id) {
        case .toggle:
            return (config["thinking"] as? Bool) ?? true ? ("Рассуждения", true) : (nil, false)
        case .levels(let levels):
            let value = ChatParameters.level(id, config: config)
            return (levels.first { $0.value == value }?.label, false)
        case nil:
            return (nil, false)
        }
    }

    private var modelButton: some View {
        let live = liveChip
        var shown = heldChip ?? live
        // Точка и ход загрузки — всегда настоящие: замораживаются только название и уровень.
        shown.memory = live.memory
        return Button {
            guard !DrawerSwipe.blocksTaps else { return }
            // Состояние читается текущее (не снятое при отрисовке): капсула уже свернулась —
            // значит, это касание по тающему чипу, и оно должно открыть клавиатуру.
            guard self.expanded else { focused = true; return }
            returnFocus = focused
            heldChip = live
            Keyboard.hide()
            Haptics.tap()
            showModels = true
        } label: {
            // Сначала убираем квантование. Если места всё ещё мало, переносим уровень
            // под название в пределах тех же 36 pt: с аватаром от «Qwen4» оставалось «Qw…».
            ViewThatFits(in: .horizontal) {
                ModelChip(label: shown, name: shown.name).fixedSize()
                if shown.short != shown.name {
                    ModelChip(label: shown, name: shown.short).fixedSize()
                }
                ModelChip(label: shown, name: shown.short, compact: true)
            }
            // Смена не из окна выбора — без анимации: подпись и ширина чипа встают сразу.
            // Из окна выбора подпись отпускает `releaseChip`, когда `chipText` уже не меняется.
            .animation(nil, value: chipText)
            .animation(Theme.appear, value: shown.memory)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .padding(.vertical, -7)
        }
        .buttonStyle(PressScaleStyle())
        .contentShape(.contextMenuPreview, Capsule())
        // Если блок параметров скрыт, к ним всё равно можно перейти из капсулы.
        .contextMenu {
            chipMenu(live.memory)
        }
        .layoutPriority(1)
        .accessibilityLabel("Модель: \(live.name)" + (live.level.map { ", \($0)" } ?? ""))
        .accessibilityHint("Выбрать модель")
    }

    @ViewBuilder
    private func chipMenu(_ memory: ChipLabel.Memory) -> some View {
        let file = PhoneModelID.file(of: model.activeModelID)
        switch memory {
        case .ready:
            Button("Выгрузить из памяти", icon: "power") {
                Haptics.tap()
                Task { await model.phone.unload() }
            }
            .disabled(model.phone.generating)
        case .loading:
            Button("Отменить загрузку", icon: "xmark") {
                Haptics.tap()
                model.phone.cancelLoad()
            }
        case .none: EmptyView()
        case .away:
            Button("Загрузить в память", icon: "power") {
                Haptics.tap()
                Task { await model.loadPhone(file) }
            }
            .disabled(model.phone.generating)
        }
        Button("Настройки модели", icon: "slider.horizontal.3") {
            Keyboard.hide()
            showModelSettings = true
        }
    }

    private func openContext() {
        guard !DrawerSwipe.blocksTaps else { return }
        guard self.expanded else { focused = true; return }
        returnFocus = focused
        Keyboard.hide()
        Haptics.tap()
        showContext = true
    }

    /// Микрофон: диктовка в поле ввода (речь распознаёт iOS).
    private var micButton: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            toggleDictation()
        } label: {
            Group {
                if dictation.active {
                    // Живые столбики голоса — эффект системного символа, у рисунков набора его нет.
                    Image(systemName: "waveform")
                        .font(.system(size: IconSize.action))
                        .symbolEffect(.variableColor.iterative)
                } else {
                    LineIcon("mic", size: IconSize.action)
                }
            }
            .foregroundStyle(dictation.active ? Theme.accent : Theme.ink.opacity(0.75))
            .frame(width: 36, height: 36)
            .background(dictation.active ? Theme.accent.opacity(0.16) : Theme.capsuleControl, in: Circle())
            .modifier(ControlHit(size: 36))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(dictation.active ? "Остановить диктовку" : "Диктовка")
        .accessibilityIdentifier("composer.mic")
    }

    private func toggleDictation() {
        // Замыкания записи держат только модель: с самой капсулой в них диктовка пережила бы уход с экрана.
        let model = model
        // Продиктованное идёт туда, где начали говорить: в черновик этой сессии или в эту правку.
        let place = model.draftKey, edited = model.editing?.id
        Task {
            await dictation.toggle(read: { model.draftKey == place && model.editing?.id == edited ? model.composerText : nil },
                                   write: { model.composerText = $0 })
        }
    }

    private enum ActionStyle {
        case send, idle, stop
    }

    private func roundAction(symbol: String, label: String, style: ActionStyle, active: Bool,
                             action: @escaping () -> Void) -> some View {
        let ink: Color = style == .stop ? Theme.ink : Theme.buttonPrimaryText.opacity(style == .idle ? 0.4 : 1)
        let face: Color = style == .stop ? Theme.capsuleControl : Theme.buttonPrimary
        return Button {
            guard !DrawerSwipe.blocksTaps else { return }
            action()
        } label: {
            ZStack {
                LineIcon(symbol, size: style == .stop ? IconSize.badge : IconSize.large, weight: style == .stop ? .bold : .medium)
                    .id(symbol)
                    .transition(.opacity)
            }
                .foregroundStyle(ink)
                .frame(width: 36, height: 36)
                .background(face, in: Circle())
                .opacity(active || style == .idle ? 1 : 0.5)
                .modifier(ControlHit(size: 36))
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!active)
        .accessibilityLabel(label)
    }

    private var commands: [SlashCommand] {
        guard model.editing == nil, model.draftPastes.isEmpty, model.draftAttachments.isEmpty else { return [] }
        return SlashCommand.chat.filter {
            if $0.name == "agent" { return !model.agent.denied }
            if ["context", "compact"].contains($0.name) { return model.activeChatID != nil }
            return true
        }
    }

    private func perform(_ action: SlashCommand) {
        dictation.cancel()
        text = ""
        returnFocus = false
        focused = false
        Keyboard.hide()
        switch action.name {
        case "new": model.activeChatID = nil
        case "tools": showTools = true
        case "model": showModels = true
        case "studio": model.screen = .studio
        case "agent": model.screen = .agent
        case "compact": compactRequested = true; showContext = true
        default: showContext = true
        }
    }

    private func submit() {
        guard canSend else { return }
        if text.first == "/", let command = SlashCommand.parse(text, from: commands) {
            perform(command)
            return
        }
        dictation.cancel()
        // Как у Claude: после отправки клавиатура уходит, капсула сворачивается в строку.
        returnFocus = false
        focused = false
        Keyboard.hide()
        let typed = text, pastes = model.editing == nil ? model.draftPastes : []
        let message = LongText.compose(typed, pastes: pastes)
        let session = model.activeChatID
        let branch = model.activeBranchID
        let selectedModel = model.activeModelID
        if model.activeLive != nil || model.activeSettling != nil, model.editing == nil {
            // Модель ещё отвечает: вопрос уйдёт сразу после ответа.
            model.enqueue(message, attachments: model.draftAttachments)
            text = ""
            model.draftPastes = []
            model.draftAttachments = []
            return
        }
        if let editing = model.editing {
            // Сначала закрываем правку (в поле вернётся отложенный черновик), потом отправляем.
            model.editing = nil
            Task {
                let ready = model.activeChatID == session && model.activeBranchID == branch && model.activeModelID == selectedModel
                let sent = ready ? await model.edit(editing, text: SelectedText.edited(editing.text, message)) : false
                if !sent { model.returnEdit(editing, text: message, to: session) }
            }
            return
        }
        let files = model.draftAttachments
        // Не ушедший вопрос возвращается в черновик своей сессии, даже если тем временем открыли другую.
        let start = model.draftKey
        let incognito = model.incognitoMode
        Task {
            guard model.activeChatID == session, model.activeBranchID == branch, model.activeModelID == selectedModel,
                  model.incognitoMode == incognito, text == typed, model.draftPastes == pastes, model.draftAttachments == files else { return }
            text = ""
            model.draftPastes = []
            model.draftAttachments = []
            model.drafts.unsent = nil
            // Не ушло — текст и вложения возвращаются в поле, вместе с тем, что успели написать.
            let sent = await model.send(message, attachments: files)
            if !sent {
                // Пока вопрос уходил, сессия могла разойтись с ПК и сменить имя.
                let home = model.actualDraft(start)
                let rest = model.orphans
                model.orphans = []
                // Сессию «Инкогнито» уже закрыли — вопрос уходит вместе с ней.
                guard home != ComposerDrafts.temporary || model.incognitoMode else { return }
                let since = model.drafts.text(home), added = model.drafts.attachments(home)
                let whole = since.isEmpty && added.isEmpty && rest.isEmpty
                model.drafts.setPastes(pastes + model.drafts.pastes(home), for: home)
                model.drafts.setText(([typed] + rest.map(\.text) + [since]).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                     for: home)
                model.drafts.setAttachments(files + rest.flatMap(\.attachments) + added, for: home)
                // «Повторить» отправит то, что в поле, — поэтому только если там одно это сообщение.
                model.drafts.unsent = whole && home == model.draftKey ? model.sendError : nil
            }
        }
    }
}

/// Перемены капсулы, у которых нет своей кривой. Одним значением: `body` длинный, и ещё пять модификаторов Xcode мог бы не вывести.
private struct CapsuleParts: Equatable {
    var busy, answering, dictating: Bool
    var pastes: Int
    var editing: String?
    var problem: String?
}

/// Кружок контекста с процентами: нажатие открывает окно «Контекст». Занятость читает сам — она растёт с каждым куском
/// ответа, и вместе с кружком пересчитывалась бы вся капсула.
private struct ComposerContext: View {
    @Environment(AppModel.self) private var model
    let compact: Bool
    let open: () -> Void

    var body: some View {
        if let fraction = model.activeContext?.fraction {
            // Целыми процентами: от тысячных долей анимация кольца начиналась бы заново на каждом куске.
            button((fraction * 100).rounded() / 100)
        }
    }

    private func button(_ share: Double) -> some View {
        Button(action: open) {
            HStack(spacing: 5) {
                ContextRing(share: share, spinning: model.activeChatID.flatMap { model.compacting[$0] } != nil)
                    .frame(width: 20, height: 20)
                    // Модель предложила заметку и ждёт решения.
                    .overlay(alignment: .topTrailing) {
                        if model.activeChatID.flatMap({ model.contextInfos[$0]?.pending.isEmpty }) == false {
                            Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: 2, y: -2)
                        }
                    }
                if !compact {
                    Text(ContextSheet.percent(share))
                        .font(.system(size: TextSize.caption).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.3), value: share)
                }
            }
            .fixedSize()
            // Зона нажатия — кружок вместе с процентами, 44 pt по высоте; место в ряду прежнее.
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .padding(.horizontal, -4)
            .padding(.vertical, -4)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Контекст: \(ContextSheet.percent(share))")
        .accessibilityIdentifier("composer.context")
    }
}

/// Круглая кнопка капсулы: видимый размер `size`, зона нажатия шире и 44 по высоте.
private struct ControlHit: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(width: size + 10, height: 44)
            .contentShape(Rectangle())
            .padding(.horizontal, -5)
            .padding(.vertical, -(44 - size) / 2)
    }
}

/// Подпись чипа модели в капсуле: название, рассуждения и — у модели телефона — готова ли она.
private struct ChipLabel: Equatable {
    /// Модель телефона: не в памяти, грузится, готова. У остальных точки нет.
    enum Memory: Equatable {
        case none, away, loading, ready
    }

    let modelID: String
    var name: String
    /// Название без квантования — когда полное не помещается.
    var short: String
    var level: String?
    /// Рассуждения «вкл/выкл» — лампочкой: слово рядом с кружком контекста не помещается.
    var bulb = false
    var memory = Memory.none
}

/// Чип модели. Ход загрузки читает сам: иначе каждый её процент перерисовывал бы всю капсулу.
private struct ModelChip: View {
    @Environment(AppModel.self) private var model
    let label: ChipLabel
    let name: String
    var compact = false

    private var title: some View {
        Text(name)
            .fontWeight(.medium)
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(.interpolate)
    }

    var body: some View {
        let loading = label.memory == .loading
        // У загруженной полоса остаётся полной и гаснет на месте, а не убегает назад.
        let progress: Double = loading ? model.phone.loadProgress : label.memory == .ready ? 1 : 0
        HStack(spacing: 7) {
            ModelPortrait(modelID: label.modelID, size: 20)
                .overlay(alignment: .bottomTrailing) {
                    if label.memory != .none { dot }
                }
            if compact, let level = label.level, !label.bulb, !loading {
                VStack(alignment: .leading, spacing: 0) {
                    title.font(.system(size: TextSize.caption))
                    Text(level)
                        .font(.system(size: TextSize.micro))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
            } else {
                title
            }
            if HostedService.of(label.modelID)?.byKey == true { ApiTag() }
            if loading {
                Text(ContextSheet.percent(progress))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
                    .fixedSize()
                    .layoutPriority(1)
            } else if label.bulb {
                LineIcon("lightbulb", size: IconSize.inline)
                    .foregroundStyle(Theme.muted)
                    .layoutPriority(1)
            } else if !compact, let level = label.level {
                Text(level)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
                    .contentTransition(.numericText())
            }
        }
        .font(.system(size: TextSize.caption))
        .padding(.horizontal, compact ? 10 : (label.memory == .none ? 16 : 14))
        .frame(height: 36)
        .background {
            GeometryReader { proxy in
                Theme.accent.opacity(0.38)
                    .frame(width: proxy.size.width * progress)
            }
            .opacity(loading ? 1 : 0)
            .background(Theme.capsuleControl)
            .clipShape(Capsule())
            .animation(.linear(duration: 0.15), value: progress)
            .animation(.easeOut(duration: 0.2), value: loading)
        }
    }

    /// Пустая — не загружена, синяя — грузится, зелёная — в памяти.
    private var dot: some View {
        ZStack {
            if label.memory == .ready {
                Circle().fill(Theme.ready)
            } else {
                Circle().strokeBorder(label.memory == .loading ? Theme.accent : Theme.subtle, lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
    }
}
