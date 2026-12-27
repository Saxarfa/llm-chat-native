import SwiftUI

/// Общий каталог для шторки и окна сессий. Выбор сессии на ПК независим.
struct AgentSessionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onFolders: () -> Void
    var onClose: DrawerAction? = nil
    var visible = true
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var found: [String: String] = [:]
    @State private var searching = false
    @State private var failed = false
    @State private var folded = Set<String>()

    private var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filtered: [AgentProject] {
        guard !needle.isEmpty else { return model.agent.projects }
        return model.agent.projects.compactMap { project in
            if project.folder.localizedCaseInsensitiveContains(needle) { return project }
            var result = project
            result.sessions = project.sessions.filter {
                $0.title.localizedCaseInsensitiveContains(needle) || found[project.folder + "|" + $0.id] != nil
            }
            return result.sessions.isEmpty ? nil : result
        }
    }

    private func finish() {
        Keyboard.hide()
        if let onClose { onClose() } else { dismiss() }
    }

    private var search: some View {
        HStack(spacing: 10) {
            LineIcon("magnifyingglass", size: IconSize.inline).foregroundStyle(Theme.muted)
            TextField("Поиск по сессиям", text: $query)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("agent.search")
            if searching { MoonIndicator(size: 16) }
            if !query.isEmpty {
                Button { query = "" } label: {
                    LineIcon("xmark.circle.fill", size: IconSize.inline).foregroundStyle(Theme.subtle)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Theme.fill, in: Capsule())
        .padding(.horizontal, RowMetrics.cardInset)
        .task(id: needle) {
            let word = needle
            found = [:]
            failed = false
            searching = !word.isEmpty
            guard !word.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(260))
                let matches = try await model.agent.find(word)
                guard !Task.isCancelled, word == needle else { return }
                found = matches
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            searching = false
        }
    }
    @State private var expanded: Set<String> = []
    @State private var renaming: AgentSession?
    @State private var folder = ""
    @State private var name = ""
    @State private var deleting: AgentSession?

    private static let limit = 5

    var body: some View {
        let agent = model.agent
        VStack(spacing: 0) {
            if onClose != nil {
                HStack {
                    Text("Агент").font(Theme.display(27)).foregroundStyle(Theme.ink)
                    Spacer()
                    if agent.opening { MoonIndicator(size: 20) }
                    CircleIconButton(symbol: "folder", label: "Открыть папку", action: onFolders)
                    CircleIconButton(symbol: "xmark", label: "Закрыть", action: finish)
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .accessibilityIdentifier("agent.drawer")
            } else {
                SheetHeader(title: "Сессии агента", busy: agent.opening)
            }
            search
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if failed {
                        Text("Поиск по сообщениям недоступен. Показаны совпадения по названию.").foregroundStyle(Theme.muted)
                    }
                    if filtered.isEmpty, !searching {
                        Text(needle.isEmpty ? "Откройте папку проекта" : "Ничего не найдено")
                            .foregroundStyle(Theme.muted).padding(.top, 18)
                    }
                    if let problem = agent.problem, onClose != nil { AgentProblem(text: problem) }
                    ForEach(filtered) { project in
                        section(project)
                    }
                    SettingsCard {
                        ToolRow(title: "Открыть папку…", symbol: "folder", action: onFolders)
                            .accessibilityIdentifier("agent.folders")
                    }
                    .padding(.top, 8)
                }
                .animation(Theme.appear, value: agent.projects)
                .animation(Theme.appear, value: expanded)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 24)
            }
            .background(ScrollsToTop(enabled: visible))
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await agent.loadProjects() }
        }
        .animation(AgentMotion.appear, value: folded)
        .onChange(of: visible) { _, active in if !active { query = "" } }
        .task(id: visible && phase == .active) {
            guard visible, phase == .active, model.preview == nil else { return }
            // Список уже на экране: он сверяется, когда шторка доедет.
            if !agent.projects.isEmpty { try? await Task.sleep(for: .milliseconds(450)) }
            while !Task.isCancelled {
                await agent.loadProjects()
                try? await Task.sleep(for: .seconds(6))
            }
        }
        .alert("Название сессии", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("", text: $name)
            Button("Сохранить") {
                if let session = renaming {
                    let title = name, place = folder
                    Task { await agent.rename(session.id, in: place, to: title) }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить сессию?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let id = deleting?.id { Task { await agent.forget(id) } }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func section(_ project: AgentProject) -> some View {
        let agent = model.agent
        let all = !needle.isEmpty || expanded.contains(project.id) || project.sessions.count <= Self.limit
        HStack(spacing: 8) {
            Button {
                if !folded.insert(project.id).inserted { folded.remove(project.id) }
            } label: {
                HStack(spacing: 8) {
                    LineIcon("folder", size: IconSize.inline)
                    Text(project.name)
                    LineIcon("chevron.right", size: IconSize.badge)
                        .rotationEffect(.degrees(folded.contains(project.id) ? 0 : 90))
                }
                .frame(minHeight: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .padding(.leading, RowMetrics.plainLeading)
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                Task {
                    await agent.renew(in: project.folder)
                    if agent.problem == nil { finish() }
                }
            } label: {
                LineIcon("square.and.pencil", size: IconSize.action)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(agent.opening)
            .accessibilityLabel("Новая сессия в \(project.name)")
        }
        .padding(.top, 6)
        .padding(.bottom, -6)
        if !project.sessions.isEmpty, !folded.contains(project.id) || !needle.isEmpty {
            SettingsCard {
                ForEach(Array((all ? project.sessions : Array(project.sessions.prefix(Self.limit))).enumerated()), id: \.element.id) { index, session in
                    if index > 0 { CardDivider() }
                    row(session, project)
                }
                if !all {
                    CardDivider()
                    Button { expanded.insert(project.id) } label: {
                        Text("Показать все")
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                }
            }
        }
    }

    private func row(_ session: AgentSession, _ project: AgentProject) -> some View {
        let agent = model.agent
        let current = session.id == agent.session && AgentText.sameFolder(project.folder, agent.folder)
        let working = agent.running.contains(session.id) || (current && agent.busy)
        let own = AgentText.sameFolder(project.folder, agent.folder)
        return Button {
            Haptics.tap()
            Task { await agent.open(project.folder, session: session.id) }
            // Лента выбранной сессии встаёт до того, как шторка тронется, а не посреди её хода.
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                finish()
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if session.pinned { LineIcon("pin.fill", size: IconSize.badge).foregroundStyle(Theme.subtle) }
                        if session.parent != nil { LineIcon("arrow.triangle.branch", size: IconSize.badge).foregroundStyle(Theme.subtle) }
                        Text(session.title)
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                    }
                    Text(found[project.folder + "|" + session.id] ?? RelativeTime.text(session.changed))
                        .lineLimit(2)
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if working { MoonIndicator(size: 16) }
                if current { SelectedMark() }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(agent.opening)
        .accessibilityIdentifier("agent.session")
        .contextMenu {
            Button("Переименовать", icon: "pencil") {
                name = session.title
                folder = project.folder
                renaming = session
            }
            Button(session.pinned ? "Открепить" : "Закрепить", icon: session.pinned ? "pin.slash" : "pin") {
                Task { await agent.togglePin(session, in: project.folder) }
            }
            // Удалять сервер умеет только сессии открытой папки.
            if own {
                Button("Удалить", icon: "trash", role: .destructive) { deleting = session }
                    .disabled(working)
            }
        }
    }
}

/// Модель и усилие открытой сессии.
struct AgentModelSheet: View {
    @Environment(AppModel.self) private var model
    @State private var showAll = false
    @State private var showShelf = false

    private var groups: [(title: String, models: [String])] { model.agent.status?.groups(model.pickerPreferences.agentModels) ?? [] }

    var body: some View {
        let agent = model.agent
        let status = agent.status
        let groups = self.groups
        let all = groups.flatMap(\.models)
        let mine = model.agentShelf.list(available: all, recent: model.agentRecent, current: status?.model ?? "")
        // Когда моделей немного и список не собирали, он и есть весь каталог.
        let short = !showAll && (mine.count < all.count || model.agentShelf.picked != nil)
        VStack(spacing: 0) {
            SheetHeader(title: "Модель", busy: agent.tuning)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let status, !status.efforts.isEmpty {
                        SettingsCard {
                            ChoiceRow(title: "Рассуждения", choices: status.efforts.map { Choice($0, AgentText.efforts[$0] ?? $0) },
                                      selected: status.effort) { value in
                                Task { await agent.choose(effort: value) }
                            }
                        }
                    }
                    if let status, !status.model.isEmpty {
                        let current = AgentModel.Preferred(model: status.model, effort: status.effort)
                        DefaultModelCard(chosen: agent.preferred == current, name: agent.preferred.map(defaultName)) {
                            model.saveAgentDefault(agent.preferred == current ? nil : current)
                        }
                    }
                    HStack(alignment: .firstTextBaseline) {
                        SectionCaption(text: short ? "Мои модели" : "Все модели")
                        Spacer()
                        Button("Изменить") {
                            Haptics.tap()
                            showShelf = true
                        }
                        .buttonStyle(PressScaleStyle())
                        .font(.system(size: TextSize.note, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.trailing, 20)
                        .accessibilityIdentifier("agent.models.edit")
                    }
                    if short {
                        SettingsCard {
                            ForEach(Array(mine.enumerated()), id: \.element) { index, id in
                                if index > 0 { CardDivider() }
                                row(id, chosen: id == status?.model, source: groups.first { $0.models.contains(id) }?.title)
                            }
                        }
                        SettingsCard {
                            Button { showAll = true } label: {
                                HStack {
                                    Text("Все модели").foregroundStyle(Theme.ink)
                                    Spacer()
                                    Text(String(all.count)).foregroundStyle(Theme.muted)
                                    LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold).foregroundStyle(Theme.subtle)
                                }
                                .font(.system(size: RowMetrics.text))
                                .padding(.horizontal, RowMetrics.plainLeading)
                                .frame(minHeight: RowMetrics.height)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                            .accessibilityIdentifier("agent.models.all")
                        }
                    } else {
                        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                            if !group.title.isEmpty { SectionCaption(text: group.title) }
                            SettingsCard {
                                ForEach(Array(group.models.enumerated()), id: \.element) { index, id in
                                    if index > 0 { CardDivider() }
                                    row(id, chosen: id == status?.model)
                                }
                            }
                        }
                    }
                }
                .animation(Theme.appear, value: showAll)
                .disabled(agent.tuning || agent.busy || !agent.ready)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 24)
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $showShelf) {
            ModelShelfEditor(groups: groups.map { group in
                ModelGroup(title: group.title.isEmpty ? "Модели" : group.title,
                           items: group.models.map { ModelGroup.Item(id: $0, name: model.agentModelName($0)) })
            }, shown: mine, own: model.agentShelf.picked != nil, portraits: false) { model.saveShelf($0, agent: true) }
        }
    }

    private func defaultName(_ choice: AgentModel.Preferred) -> String {
        [model.agentModelName(choice.model), AgentText.efforts[choice.effort] ?? choice.effort].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func row(_ id: String, chosen: Bool, source: String? = nil) -> some View {
        Button {
            guard !chosen else { return }
            Haptics.selection()
            Task { await model.agent.choose(model: id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.agentModelName(id))
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.ink)
                    if let source, !source.isEmpty {
                        Text(source).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if chosen { SelectedMark() }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: RowMetrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

/// Папки ПК: проект выбирается без ввода пути.
struct AgentFoldersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path: String?
    @State private var parent: String?
    @State private var folders: [String] = []
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        let agent = model.agent
        VStack(spacing: 0) {
            SheetHeader(title: path.map(AgentText.folderName) ?? "Папки компьютера", subtitle: path, busy: loading || agent.opening)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let problem = problem ?? agent.problem { SettingsNote(text: problem, symbol: "exclamationmark.triangle") }
                    SettingsCard {
                        if path != nil {
                            ToolRow(title: "Наверх", symbol: "arrow.up") { Task { await go(parent) } }
                            CardDivider(inset: RowMetrics.textInset)
                        }
                        if folders.isEmpty, !loading {
                            SettingsNote(text: "Папок нет")
                        }
                        ForEach(Array(folders.enumerated()), id: \.element) { index, name in
                            if index > 0 { CardDivider(inset: RowMetrics.textInset) }
                            ToolRow(title: name, symbol: "folder") {
                                Task { await go(path.map { AgentText.inside($0, name) } ?? name) }
                            }
                        }
                    }
                    .disabled(loading)
                    .id(path)
                    .transition(.opacity)
                }
                .animation(Theme.appear, value: path)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 12)
            }
            if let path {
                WideButton(title: "Открыть эту папку", symbol: "folder.badge.gearshape") {
                    Task { if await agent.open(path) || agent.question != nil { dismiss() } }
                }
                .disabled(agent.opening)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 12)
                .accessibilityIdentifier("agent.folder.open")
            }
        }
        .task { await go(nil) }
    }

    private func go(_ next: String?) async {
        loading = true
        problem = nil
        do {
            let place = try await model.agent.browse(next)
            path = place.path
            parent = place.parent
            folders = place.folders
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось открыть папку."
        }
        loading = false
    }
}

/// Доверять ли папке и передавать ли её AGENTS.md модели.
struct AgentTrustSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let question: AgentQuestion
    @State private var instructions = true
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: question.trusted ? "AGENTS.md изменился" : "Доверять папке?", subtitle: question.folder, busy: busy)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let text = question.instructions {
                        SettingsCard {
                            ToggleRow(title: "Передавать AGENTS.md", isOn: instructions) { instructions = $0 }
                        }
                        Text(text)
                            .font(.system(size: TextSize.caption, design: .monospaced))
                            .foregroundStyle(Theme.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    }
                    if let problem = model.agent.problem { SettingsNote(text: problem, symbol: "exclamationmark.triangle") }
                }
                .padding(.horizontal, RowMetrics.cardInset)
            }
            VStack(spacing: 8) {
                Button(question.trusted ? "Продолжить" : "Доверять") { answer(true) }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("agent.trust")
                if !question.trusted {
                    Button("Открыть без доверия") { answer(false) }
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .disabled(busy)
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.vertical, 12)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
    }

    private func answer(_ trusted: Bool) {
        busy = true
        Task {
            await model.agent.trust(question, trusted: trusted, instructions: trusted && instructions)
            busy = false
        }
    }
}
