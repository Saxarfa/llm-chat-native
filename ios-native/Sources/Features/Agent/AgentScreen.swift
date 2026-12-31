import PhotosUI
import UniformTypeIdentifiers
import SwiftUI

/// «Агент» ПК на телефоне: общая история проектов, свой выбор сессии.
struct AgentScreen: View {
    enum Panel: String, Identifiable {
        case sessions, model, folders, context, tree, preferences
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    let onMenu: DrawerAction
    @State private var focused = false
    @State private var panel: Panel?
    /// Вопрос о папке показывается, когда закрылось окно, из которого её выбрали: два окна разом iOS не откроет.
    @State private var asked: AgentQuestion?
    @State private var renaming = false
    @State private var name = ""
    @State private var clearSession: String?
    @State private var requestedSkill: SlashCommand?
    @State private var skillSession = ""
    @State private var browsing = false

    private var screen: some View {
        let agent = model.agent
        let feed = agent.folder != nil && (agent.started || agent.loading)
        return Group {
            if feed, agent.loading {
                DelayedSpinner().transition(.identity)
            } else if feed {
                AgentFeedView()
                    .id((agent.session ?? "") + (agent.detailed ? "|+" : ""))
                    .contentShape(Rectangle())
                    .onTapGesture { Keyboard.hide() }
                    .transition(.identity)
            } else {
                start
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { Keyboard.hide() }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: feed)
        .softEdgeBar(edge: .top, tint: Theme.canvas, hasScrollContent: feed) { header }
        .softEdgeBar(edge: .bottom, tint: Theme.canvas, hasScrollContent: feed) {
            inputArea
                .modifier(KeyboardClearance(active: focused))
        }
        // Схема из ответа — на весь экран, как в чате.
        .overlay { ViewerLayer() }
        // Сам поток держит `AgentLink`: он живёт и после ухода с раздела.
        .onAppear { agent.show() }
        .onDisappear { agent.hide() }
    }

    @ViewBuilder
    private var inputArea: some View {
        let agent = model.agent
        if agent.folder != nil, !agent.denied {
            VStack(spacing: 0) {
                AgentComposer(focused: $focused, onModel: { open(.model) }, onCommand: command)
                if !focused { SectionBar().transition(.opacity) }
            }
            .animation(Theme.keyboardMorph, value: focused)
        } else {
            VStack(spacing: 0) {
                if let problem = agent.problem {
                    AgentProblem(text: problem).padding(.horizontal, 16)
                }
                SectionBar()
            }
        }
    }

    private func panelContent(_ panel: Panel) -> some View {
        Group {
            switch panel {
            case .sessions: AgentSessionsSheet(onFolders: { self.panel = .folders })
            case .model: AgentModelSheet()
            case .context: AgentContextSheet().id(model.agent.session)
            case .tree: AgentTreeSheet()
            case .preferences: AgentPreferencesSheet()
            case .folders: AgentFoldersSheet()
            }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
    }

    private var panels: some View {
        let agent = model.agent
        return screen
        .sheet(item: $panel, onDismiss: { asked = agent.question }) { panel in
            panelContent(panel)
        }
        .onChange(of: agent.showFolders, initial: true) { _, show in
            if show { agent.showFolders = false; panel = .folders }
        }
        // Вопрос мог прийти, пока раздел был закрыт.
        .onChange(of: agent.question, initial: true) { _, question in
            if question == nil { asked = nil } else if panel == nil { asked = question } else { panel = nil }
        }
        .sheet(item: $asked, onDismiss: { agent.question = nil }) { question in
            AgentTrustSheet(question: question)
        }
        .task(id: agent.ready ? agent.session : nil) { await agent.loadSkills() }
    }

    private var commandDialogs: some View {
        let agent = model.agent
        return panels
        .confirmationDialog("Очистить контекст? Правила проекта сохранятся.",
                            isPresented: Binding(get: { clearSession != nil }, set: { if !$0 { clearSession = nil } }),
                            titleVisibility: .visible, presenting: clearSession) { session in
            Button("Очистить", role: .destructive) {
                if agent.session == session { Task { await agent.clearContext() } }
            }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Запустить навык проекта?", isPresented: Binding(get: { requestedSkill != nil },
               set: { if !$0 { requestedSkill = nil } }), presenting: requestedSkill) { skill in
            Button("Запустить") { Task { await agent.skill(skill, session: skillSession) } }
            Button("Отмена", role: .cancel) {}
        } message: { skill in Text(skill.id + "\n" + skill.label) }
    }

    var body: some View {
        let agent = model.agent
        commandDialogs
        .alert("Название сессии", isPresented: $renaming) {
            TextField("", text: $name)
            Button("Сохранить") { rename() }
            Button("Отмена", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $browsing) { AgentBrowserScreen() }
        .onAppear {
            if model.preview == .agentBrowser { browsing = true }
            if model.preview == .agentSessions { panel = .sessions }
            if model.preview == .agentModel { panel = .model }
            if model.preview == .agentTrust { asked = agent.question }
        }
    }

    private func open(_ next: Panel) {
        Keyboard.hide()
        Haptics.tap()
        panel = next
    }

    // MARK: - Шапка

    private var header: some View {
        let agent = model.agent
        return HStack(spacing: 8) {
            CircleIconButton(symbol: "line.3.horizontal", label: "Меню", action: { onMenu() })
            if agent.folder != nil, agent.started || agent.loading {
                Button { if !DrawerSwipe.blocksTaps { onMenu() } } label: {
                    Text(agent.title)
                        .font(.system(size: TextSize.body, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .id(agent.title)
                        .transition(.opacity)
                        .lineLimit(1)
                        .animation(AgentMotion.appear, value: agent.title)
                        .frame(minHeight: Theme.headerButton)
                        .padding(.leading, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("agent.sessions")
            }
            Spacer(minLength: 0)
            if agent.folder != nil, agent.started || agent.loading {
                AgentSpeed()
                capsule
            } else if !agent.denied {
                Menu {
                    Button("Указания и память", icon: "doc.text") { open(.preferences) }
                    Button("Все сессии", icon: "text.bubble") { open(.sessions) }
                    Button("Открыть папку", icon: "folder") { open(.folders) }
                } label: {
                    LineIcon("ellipsis", size: Theme.headerGlyph)
                        .foregroundStyle(Theme.ink)
                        .frame(width: Theme.headerButton, height: Theme.headerButton)
                        .glassChrome(Circle())
                }
                .accessibilityLabel("Действия агента")
                .disabled(model.offline || agent.opening)
                .modifier(DrawerLock())
            }
        }
        .padding(.horizontal, Theme.headerInset)
        .frame(height: Theme.headerButton)
    }

    private var capsule: some View {
        let agent = model.agent
        let locked = !agent.ready || agent.busy
        return HStack(spacing: 0) {
            AgentContextButton { open(.context) }
            Menu {
                AgentPlace()
                Button("Указания и память", icon: "doc.text") { open(.preferences) }
                Button("Дерево сессии", icon: "arrow.triangle.branch") { open(.tree) }
                Button("Браузер", icon: "globe") {
                    Keyboard.hide()
                    Haptics.tap()
                    browsing = true
                }
                .disabled(!agent.ready)
                .accessibilityIdentifier("agent.browser.open")
                Button("Новая сессия", icon: "square.and.pencil") {
                    Haptics.tap()
                    Task { await agent.renew() }
                }
                .disabled(!agent.ready || !agent.started)
                .accessibilityIdentifier("agent.new")
                Button(agent.detailed ? "Краткая лента" : "Подробная лента", icon: agent.detailed ? "eye.slash" : "eye") {
                    Haptics.tap()
                    agent.toggleDetailed()
                }
                .accessibilityIdentifier("agent.detailed")
                Divider()
                Button("Скопировать последний ответ", icon: "doc.on.doc") {
                    UIPasteboard.general.string = agent.lastAnswer
                    Haptics.success()
                }
                .disabled(agent.lastAnswer.isEmpty)
                Button("Новая ветка", icon: "arrow.triangle.branch") { Task { await agent.fork() } }
                    .disabled(locked || !agent.started)
                Divider()
                Button("Переименовать", icon: "pencil") {
                    name = agent.title
                    renaming = true
                }
                .disabled(!agent.ready || !agent.started)
                Button("Удалить сессию", icon: "trash", role: .destructive) {
                    guard let folder = agent.folder, let session = agent.session else { return }
                    Task { await agent.remove([AgentSessionRef(folder: folder, session: session)]) }
                }
                    .disabled(locked || !agent.started)
            } label: {
                LineIcon("ellipsis", size: Theme.headerGlyph)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .frame(width: 48, height: Theme.headerButton)
                    .contentShape(Rectangle())
            }
            .modifier(DrawerLock())
            .accessibilityLabel("Ещё")
            .accessibilityIdentifier("agent.more")
        }
        .glassChrome(Capsule())
    }

    private func command(_ action: SlashCommand) {
        let agent = model.agent
        guard let session = agent.session, let folder = agent.folder, agent.ready else { return }
        agent.problem = nil
        let argument = action.argument
        let input = agent.draft
        if action.skill {
            if !input.hasPrefix("/" + action.name) { agent.draft = action.id + " "; return }
            focused = false
            Keyboard.hide()
            skillSession = session
            requestedSkill = action
            return
        }
        if agent.busy && ["clear", "fork", "compact"].contains(action.name) {
            agent.problem = "Дождитесь конца ответа или остановите работу."
            return
        }
        if ["model", "thinking"].contains(action.name), !argument.isEmpty {
            let list = action.name == "model" ? agent.status?.models : agent.status?.efforts
            guard list?.contains(argument) == true, !agent.busy, !agent.tuning else {
                agent.problem = "Этот вариант сейчас недоступен."
                return
            }
        }
        if action.name == "copy" && agent.lastAnswer.isEmpty {
            agent.problem = "Пока нет готового ответа."
            return
        }
        focused = false
        Keyboard.hide()
        agent.draft = ""
        switch action.name {
        case "new": Task { await agent.renew() }
        case "clear": clearSession = session
        case "fork": Task { await agent.fork() }
        case "tree": open(.tree)
        case "context": open(.context)
        case "name":
            if argument.isEmpty { name = agent.title; renaming = true }
            else { Task { await agent.rename(session, in: folder, to: argument) } }
        case "copy": UIPasteboard.general.string = agent.lastAnswer; Haptics.success()
        case "export": agent.exportConversation()
        case "compact":
            Task {
                guard agent.session == session else { return }
                if !(await agent.compact(focus: argument)), agent.session == session, agent.draft.isEmpty {
                    agent.draft = input
                }
            }
        case "model", "thinking":
            if argument.isEmpty { open(.model) }
            else if action.name == "model" { Task { await agent.choose(model: argument) } }
            else { Task { await agent.choose(effort: argument) } }
        default: break
        }
    }

    private func rename() {
        let agent = model.agent
        guard let folder = agent.folder, let session = agent.session else { return }
        let title = name
        Task { await agent.rename(session, in: folder, to: title) }
    }

    // MARK: - Начало

    @ViewBuilder
    private var start: some View {
        let agent = model.agent
        if agent.denied {
            notice("Агент доступен только владельцу сайта.")
        } else if model.offline {
            notice("Нет связи с компьютером.")
        } else if !agent.known, model.preview == nil {
            if agent.problem == nil { DelayedSpinner() } else { Color.clear }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Агент")
                        .font(.system(size: TextSize.screen, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    sectionHeading("Рабочая папка")
                    Button { if !DrawerSwipe.blocksTaps { open(.sessions) } } label: {
                        HStack(spacing: 14) {
                            LineIcon("folder", size: IconSize.tab).foregroundStyle(Theme.muted)
                            Text(agent.folder.map(AgentText.folderName) ?? "Выбрать папку").lineLimit(1)
                            Spacer(minLength: 0)
                            LineIcon("chevron.down", size: IconSize.inline)
                        }
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("agent.start.sessions")
                    if let place = agent.noFolder, !AgentText.sameFolder(place, agent.folder) {
                        Button {
                            guard !DrawerSwipe.blocksTaps else { return }
                            Haptics.tap()
                            Task { await agent.renew(in: place) }
                        } label: {
                            HStack(spacing: 14) {
                                LineIcon("text.bubble", size: IconSize.tab).foregroundStyle(Theme.muted)
                                Text("Без папки").lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: TextSize.body))
                            .foregroundStyle(Theme.ink)
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(agent.opening)
                        .accessibilityIdentifier("agent.start.none")
                    }
                    let rows = recent
                    if !rows.isEmpty {
                        sectionHeading("Недавние сессии")
                        ForEach(rows) { item in
                            recentSession(item)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .task { if agent.folder == nil { await agent.loadProjects() } }
            .refreshable { await agent.loadProjects() }
        }
    }

    private struct Recent: Identifiable {
        let folder: String
        let session: AgentSession
        var id: String { folder + "\0" + session.id }
    }

    private var recent: [Recent] {
        let agent = model.agent
        let rows = agent.projects.flatMap { project in
            project.sessions.compactMap { session -> Recent? in
                if session.id == agent.session, AgentText.sameFolder(project.folder, agent.folder) { return nil }
                return Recent(folder: project.folder, session: session)
            }
        }
        return Array(rows.sorted { $0.session.changed > $1.session.changed }.prefix(8))
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .padding(.top, 32)
            .padding(.bottom, 6)
    }

    private func recentSession(_ item: Recent) -> some View {
        let agent = model.agent
        return Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            Task { await agent.open(item.folder, session: item.session.id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.session.title)
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                    Text(AgentText.folderName(item.folder))
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if agent.running.contains(item.session.id) { MoonIndicator(size: 16) }
            }
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(agent.opening)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
    }
}

/// Кружок контекста в шапке. Отдельный вид: `status` меняется с каждым шагом, и читай его сам экран — он
/// пересчитывался бы целиком.
private struct AgentContextButton: View {
    @Environment(AppModel.self) private var model
    let action: () -> Void

    var body: some View {
        let status = model.agent.status
        ZStack {
            if let status {
                Button(action: action) {
                    HeaderContextRing(share: status.share ?? 0, spinning: status.compacting)
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel("Контекст")
                .accessibilityIdentifier("agent.context")
                .transition(.opacity)
            }
        }
        .animation(Theme.spring, value: status?.share == nil)
    }
}

/// Скорость модели на ПК. Отдельный вид: меняется несколько раз в секунду.
private struct AgentSpeed: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let speed = model.agent.live.speed {
            Text(speed)
                .font(.system(size: TextSize.caption).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .fixedSize()
        }
    }
}

/// Папка и ветка git первой строкой меню.
private struct AgentPlace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let folder = model.agent.folder {
            Text(AgentText.folderName(folder) + (model.agent.status?.branch.map { " · " + $0 } ?? ""))
        }
    }
}

/// Фоновые команды и очередь над полем: читают `status`, поэтому живут отдельно от самого поля.
private struct AgentWaiting: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        let jobs = agent.status?.jobs ?? [], queued = agent.status?.queued ?? []
        if !jobs.isEmpty || !queued.isEmpty {
            VStack(spacing: 8) {
                ForEach(jobs) { job in
                    line(AgentText.shortCommand(job.command), symbol: "terminal", mono: true, action: "Остановить", icon: "stop.fill") {
                        Task { await agent.stopJob(job) }
                    }
                }
                ForEach(queued) { item in
                    line("В очереди: «\(AgentText.userWords(item.text))»", symbol: "clock", mono: false, action: "Вернуть в поле", icon: "pencil") {
                        Task { await agent.withdraw(item) }
                    }
                }
            }
            .animation(AgentMotion.appear, value: queued.count)
            .animation(AgentMotion.appear, value: jobs.count)
            .transition(.opacity)
        }
    }

    private func line(_ text: String, symbol: String, mono: Bool, action: String, icon: String, run: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            LineIcon(symbol, size: IconSize.inline)
            Text(text)
                .font(.system(size: TextSize.caption, design: mono ? .monospaced : .default))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: run) {
                LineIcon(icon, size: IconSize.inline, weight: .semibold)
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(action)
        }
        .foregroundStyle(Theme.muted)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 40)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .transition(.opacity)
    }
}

/// Модель и усилие в карточке ввода.
private struct AgentModelChip: View {
    @Environment(AppModel.self) private var model
    let action: () -> Void

    var body: some View {
        let agent = model.agent
        let status = agent.status
        Button(action: action) {
            HStack(spacing: 5) {
                Text(model.agentModelName(status?.model ?? "")).foregroundStyle(Theme.ink)
                if status?.byKey == true { ApiTag() }
                if let effort = status?.effort, !effort.isEmpty {
                    Text(AgentText.efforts[effort] ?? effort).foregroundStyle(Theme.muted)
                }
            }
            .font(.system(size: TextSize.note))
            .lineLimit(1)
            .contentTransition(.interpolate)
            .animation(Theme.spring, value: status?.model)
            .animation(Theme.spring, value: status?.effort)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .padding(.vertical, -4)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!agent.ready || agent.busy || agent.tuning)
        .accessibilityIdentifier("agent.model")
    }
}

/// Ошибка действия: нажатие скрывает её.
struct AgentProblem: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        Button { model.agent.problem = nil } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LineIcon("exclamationmark.circle", size: TextSize.note)
                Text(text)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LineIcon("xmark", size: IconSize.badge, weight: .semibold).foregroundStyle(Theme.muted)
            }
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("agent.problem")
    }
}

/// Поле «Агента»: очередь и фоновые команды над ним. Без клавиатуры — строка-капсула, как в чате; с клавиатурой,
/// текстом или картинками — карточка с моделью.
private struct AgentComposer: View {
    @Environment(AppModel.self) private var model
    @Binding var focused: Bool
    let onModel: () -> Void
    let onCommand: (SlashCommand) -> Void
    @State private var pickingFiles = false
    private var commands: [SlashCommand] {
        let agent = model.agent
        return SlashCommand.agent(agent.status, skills: agent.skills)
    }
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var dictation = Dictation()
    @State private var caret = ComposerCaret()

    private var expanded: Bool {
        focused || dictation.active || !model.agent.draft.isEmpty || !model.agent.pictures.isEmpty || !model.agent.documents.isEmpty
    }

    private var composer: some View {
        let agent = model.agent
        let expanded = self.expanded
        let choices = agent.draft.first == "/" && focused ? SlashCommand.suggestions(agent.draft, from: commands) : []
        return VStack(spacing: 8) {
            if let problem = agent.problem { AgentProblem(text: problem) }
            if let problem = dictation.problem {
                Button { dictation.problem = nil } label: {
                    Text(problem)
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.danger)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(PressScaleStyle())
            }
            if !agent.connected, agent.known, model.preview == nil { AgentLost() }
            AgentLimitLine()
            AgentUndoBar()
            AgentWaiting()
            if !choices.isEmpty { CommandMenu(commands: choices, choose: onCommand) }
            if focused { AgentMentionMenu(caret: caret) }
            card(expanded: expanded)
        }
        .padding(.horizontal, expanded ? 7 : 16)
        .padding(.top, 6)
        .padding(.bottom, focused ? 8 : 0)
        .animation(.easeOut(duration: 0.18), value: agent.problem)
        .animation(AgentMotion.appear, value: agent.pictures)
        .animation(AgentMotion.appear, value: agent.removed)
        .animation(Theme.appear, value: choices.isEmpty)
        .background { AgentLimitsWatch() }
    }

    var body: some View {
        let agent = model.agent
        composer
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                guard agent.documents.count < 20 else { agent.problem = "До 20 файлов за раз."; break }
                if !url.hasDirectoryPath { agent.documents.append(.init(name: url.lastPathComponent, file: url)) }
            }
        }
        .animation(Theme.keyboardMorph, value: self.expanded)
        .animation(Theme.keyboardMorph, value: focused)
        .onChange(of: agent.session) { _, _ in dictation.stop() }
        .onDisappear { dictation.cancel() }
        .photosPicker(isPresented: $choosing, selection: $picked, maxSelectionCount: max(1, AgentModel.pictureLimit - agent.pictures.count),
                      matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await add(items) }
        }
    }

    private func card(expanded: Bool) -> some View {
        let agent = model.agent
        let shape = RoundedRectangle(cornerRadius: expanded ? Radius.panel : Radius.composer, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if !agent.documents.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(agent.documents) { file in
                            Button {
                                agent.documents.removeAll { $0.id == file.id }
                            } label: {
                                HStack {
                                    Text(file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                                    LineIcon("xmark", size: IconSize.inline)
                                }
                                .font(.system(size: TextSize.note)).foregroundStyle(Theme.ink)
                                .padding(10).background(Theme.fill, in: Capsule())
                            }
                        }
                    }.noScrollToTop()
                }
                .padding(.horizontal, 12).padding(.top, 10)
                .modifier(DrawerFreeZone())
            }
            if !agent.pictures.isEmpty { pictures }
            // Одно и то же поле в обоих видах (меняются только отступы) — фокус не теряется.
            ZStack(alignment: .bottom) {
                ComposerInput(text: Binding(get: { agent.draft }, set: { agent.draft = $0 }), focused: $focused,
                              placeholder: "Задача для агента", maximumLines: expanded ? 8 : 1, caret: caret)
                    .overlay(alignment: .topLeading) {
                        if agent.draft.isEmpty {
                            Text("Задача для агента")
                                .font(.system(size: TextSize.reading))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                        }
                    }
                    .allowsHitTesting(focused)
                    // Палец в тексте ведёт курсор, а не шторку.
                    // Имя поля — до метки: иначе его получает и она.
                    .accessibilityIdentifier("agent.input")
                    .background { if focused, !agent.draft.isEmpty { TouchMarker() } }
                    .padding(.leading, expanded ? 13 : 58)
                    .padding(.trailing, expanded ? 13 : 96)
                    .padding(.top, expanded ? 16 : 17.5)
                    .padding(.bottom, expanded ? 61 : 17.5)
                controls(expanded: expanded)
            }
        }
        .background { shape.fill(expanded ? Theme.capsuleOpen : Theme.capsule).onTapGesture { focused = true } }
        .overlay(shape.strokeBorder(Theme.capsuleLine).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
    }

    private func controls(expanded: Bool) -> some View {
        let agent = model.agent
        return HStack(spacing: 8) {
            Menu {
                Button("Фото", icon: "photo") { choosing = true }
                    .disabled(agent.pictures.count >= AgentModel.pictureLimit)
                Button("Файлы", icon: "doc.text") { pickingFiles = true }.disabled(agent.documents.count >= 20)
                Button("Команды", icon: "terminal") { agent.draft = "/"; focused = true }
                    .disabled(!agent.draft.isEmpty)
            } label: {
                LineIcon("plus", size: IconSize.action).foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36).background(Theme.capsuleControl, in: Circle())
            }
            .modifier(DrawerLock())
            .accessibilityLabel("Добавить")
            if expanded { AgentModelChip(action: onModel).transition(.opacity) }
            Spacer(minLength: 0)
            round(dictation.active ? "waveform" : "mic", label: dictation.active ? "Остановить диктовку" : "Диктовка",
                  ink: dictation.active ? Theme.accent : Theme.ink.opacity(0.75),
                  face: dictation.active ? Theme.accent.opacity(0.16) : Theme.capsuleControl) { dictate() }
                .accessibilityIdentifier("agent.mic")
            if agent.busy, agent.card == nil {
                round("stop.fill", label: "Остановить", ink: Theme.ink, face: Theme.capsuleControl, size: IconSize.badge) {
                    Task { await agent.stop() }
                }
                .accessibilityIdentifier("agent.stop")
                .transition(AgentMotion.button)
            }
            if !agent.busy || agent.canSend {
                round("arrow.up", label: agent.busy ? "Добавить в очередь" : "Отправить",
                      ink: agent.canSend ? Theme.buttonPrimaryText : Theme.muted,
                      face: agent.canSend ? Theme.buttonPrimary : Theme.capsuleControl) { submit() }
                    .disabled(!agent.canSend)
                    .accessibilityIdentifier("agent.send")
                    .transition(AgentMotion.button)
            }
        }
        .animation(.easeOut(duration: 0.18), value: agent.busy)
        .animation(.easeOut(duration: 0.18), value: agent.canSend)
        .padding(.horizontal, expanded ? 8 : 10)
        .padding(.bottom, expanded ? 7 : 10)
    }

    private func dictate() {
        let agent = model.agent
        // Продиктованное остаётся в той сессии, где начали говорить.
        let place = agent.session
        Task {
            await dictation.toggle(read: { agent.session == place ? agent.draft : nil }, write: { agent.draft = $0 })
        }
    }

    private var pictures: some View {
        let agent = model.agent
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(agent.pictures) { item in
                    AgentDraftPicture(data: item.data) { agent.pictures.removeAll { $0.id == item.id } }
                }
            }
            .padding(.horizontal, 12)
            .noScrollToTop()
        }
        .padding(.top, 12)
    }

    private func round(_ symbol: String, label: String, ink: Color, face: Color, size: CGFloat = IconSize.action, action: @escaping () -> Void) -> some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            action()
        } label: {
            LineIcon(symbol, size: size)
                .foregroundStyle(ink)
                .frame(width: 36, height: 36)
                .background(face, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .padding(-4)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(label)
    }

    private func submit() {
        // Поздний итог диктовки вернул бы отправленное в поле.
        dictation.cancel()
        let input = model.agent.draft
        if input.first == "/" {
            if let action = SlashCommand.parse(input, from: commands) { onCommand(action); return }
            if input == "/" || !SlashCommand.suggestions(input, from: commands).isEmpty { return }
        }
        focused = false
        Keyboard.hide()
        Task { await model.agent.send() }
    }

    /// Что тяжелее 4 МБ или шире 3000 px, сервер всё равно уменьшает до 2576 px (`agent.rs`): по сети едет сразу уменьшенное.
    nonisolated private static func prepared(_ raw: Data) throws -> Data {
        let data = try StudioFile.picture(raw).data
        let heavy = 4 << 20
        guard let size = UIImage(data: data)?.size, data.count > heavy || max(size.width, size.height) > 3000,
              let small = ImageStore.downsample(data, maxPixel: 2576) else { return data }
        // Снимок экрана остаётся PNG: текст на нём чёткий.
        if ImageStore.fileExtension(data) != "jpg", let png = small.pngData(), png.count <= heavy { return png }
        return small.jpegData(compressionQuality: 0.9) ?? data
    }

    private func add(_ items: [PhotosPickerItem]) async {
        let agent = model.agent
        let session = agent.session
        for item in items {
            do {
                guard let raw = try await item.loadTransferable(type: Data.self) else { continue }
                let data = try await Task.detached(priority: .userInitiated) { try Self.prepared(raw) }.value
                guard agent.session == session, agent.pictures.count < AgentModel.pictureLimit else { return }
                agent.pictures.append(AgentModel.AgentPicture(data: data))
            } catch {
                agent.problem = (error as? APIError)?.message ?? "Не удалось загрузить фото из галереи."
            }
        }
    }
}

/// Файлы проекта над полем, пока набирают слово с «@». Отдельный вид: он читает место курсора.
private struct AgentMentionMenu: View {
    @Environment(AppModel.self) private var model
    let caret: ComposerCaret
    @State private var files: [String] = []

    var body: some View {
        let agent = model.agent
        if let spot = AgentMention.at(agent.draft, caret.position) {
            VStack(spacing: 0) {
                if !files.isEmpty { list }
            }
            .frame(maxWidth: .infinity)
            // Пустой список не раздвигает строки над полем.
            .padding(.bottom, files.isEmpty ? -8 : 0)
            .animation(Theme.appear, value: files)
            .task(id: spot.query) {
                if !spot.query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                let found = await agent.files(spot.query)
                if !Task.isCancelled { files = found }
            }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(files, id: \.self) { path in
                    let words = AgentMention.name(path)
                    Button { put(path) } label: {
                        HStack(spacing: 10) {
                            LineIcon(path.hasSuffix("/") ? "folder" : "doc.text", size: IconSize.inline).foregroundStyle(Theme.muted)
                            Text(words.name).font(.system(size: TextSize.note, weight: .medium)).foregroundStyle(Theme.ink).layoutPriority(1)
                            Text(words.place).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted).truncationMode(.head)
                            Spacer(minLength: 0)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("agent.mention")
                }
            }
            .noScrollToTop()
        }
        .scrollDismissesKeyboard(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 44 * CGFloat(min(4, files.count)))
        .padding(.vertical, 5)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large).strokeBorder(Theme.line).allowsHitTesting(false))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func put(_ path: String) {
        Haptics.tap()
        let agent = model.agent
        let next = AgentMention.put(agent.draft, caret.position, path)
        files = []
        caret.wanted = next.caret
        agent.draft = next.text
    }
}

/// Связь потерялась надолго: короткий обрыв не показывается.
private struct AgentLost: View {
    @State private var late = false

    var body: some View {
        Group {
            if late {
                Text("Восстанавливаю связь с агентом…")
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.muted)
                    .transition(.opacity)
            }
        }
        .animation(AgentMotion.appear, value: late)
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { late = true }
        }
    }
}

private struct AgentDraftPicture: View {
    let data: Data
    let onRemove: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Theme.fill
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    LineIcon("xmark", size: IconSize.badge, weight: .bold)
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(.black.opacity(0.6), in: Circle())
                        .padding(3)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Убрать картинку")
            }
            .task {
                let data = data
                image = await Task.detached(priority: .userInitiated) { ImageStore.downsample(data, maxPixel: 200) }.value
            }
    }
}
