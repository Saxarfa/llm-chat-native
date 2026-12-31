import SwiftUI

/// Главный экран «Агента»: проекты карточками, в каждой — её последние сессии. Поиск и удаление нескольких — в шторке.
struct AgentHome: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let onFolders: () -> Void
    let onPreferences: () -> Void
    /// Проекты, раскрытые целиком.
    @State private var whole = Set<String>()
    @State private var renaming: AgentSessionRef?
    @State private var name = ""

    private static let limit = 3

    var body: some View {
        let agent = model.agent
        Group {
            if agent.denied {
                notice("Агент доступен только владельцу сайта.")
            } else if model.offline {
                notice("Нет связи с компьютером.")
            } else if !agent.known, agent.projects.isEmpty, model.preview == nil {
                if agent.problem == nil { DelayedSpinner() } else { Color.clear }
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("Название сессии", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("", text: $name)
            Button("Сохранить") {
                guard let place = renaming else { return }
                let title = name
                Task { await agent.rename(place.session, in: place.folder, to: title) }
            }
            Button("Отмена", role: .cancel) {}
        }
        // Шторка уведомлений (`inactive`) опрос не перезапускает.
        .task(id: phase != .background) {
            guard phase != .background, model.preview == nil else { return }
            while !Task.isCancelled {
                if !agent.denied, !model.offline { await agent.loadProjects() }
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
    }

    /// Сессии без проекта, если их ещё нет среди проектов.
    private var spare: String? {
        let agent = model.agent
        guard let place = agent.noFolder, !agent.projects.contains(where: { AgentText.sameFolder($0.folder, place) }) else { return nil }
        return place
    }

    private var list: some View {
        let agent = model.agent
        return ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(agent.projects) { project in card(project) }
                if let spare {
                    SettingsCard { heading("Без папки", symbol: "text.bubble", folder: spare) }
                }
                SettingsCard {
                    if agent.projects.isEmpty {
                        ToolRow(title: "Открыть папку", symbol: "folder.badge.plus") { if !DrawerSwipe.blocksTaps { onFolders() } }
                        CardDivider(inset: RowMetrics.textInset)
                    }
                    ToolRow(title: "Указания и память", symbol: "doc.text") { if !DrawerSwipe.blocksTaps { onPreferences() } }
                        .accessibilityIdentifier("agent.preferences")
                }
            }
            .animation(Theme.appear, value: agent.projects)
            .animation(Theme.appear, value: whole)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .refreshable { await agent.loadProjects() }
    }

    private func card(_ project: AgentProject) -> some View {
        let plain = AgentText.sameFolder(project.folder, model.agent.noFolder)
        let all = whole.contains(project.id) || project.sessions.count <= Self.limit + 1
        let rows = all ? project.sessions : Array(project.sessions.prefix(Self.limit))
        return SettingsCard {
            heading(plain ? "Без папки" : project.name, symbol: plain ? "text.bubble" : "folder", folder: project.folder)
            ForEach(rows) { session in
                CardDivider()
                row(session, project)
            }
            if !all {
                CardDivider()
                Button {
                    guard !DrawerSwipe.blocksTaps else { return }
                    whole.insert(project.id)
                } label: {
                    Text("Ещё \(project.sessions.count - Self.limit)")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, RowMetrics.plainLeading)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
            }
        }
    }

    /// Имя проекта и новая сессия в нём: нажимается вся строка.
    private func heading(_ title: String, symbol: String, folder: String) -> some View {
        let agent = model.agent
        return Button {
            guard !DrawerSwipe.blocksTaps, !agent.opening else { return }
            Haptics.tap()
            Task { await agent.renew(in: folder) }
        } label: {
            HStack(spacing: 10) {
                LineIcon(symbol, size: IconSize.row).foregroundStyle(Theme.muted)
                Text(title)
                    .font(.system(size: TextSize.body, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                LineIcon("square.and.pencil", size: IconSize.row).foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("Новая сессия: \(title)")
        .accessibilityIdentifier("agent.home.new")
    }

    private func row(_ session: AgentSession, _ project: AgentProject) -> some View {
        let agent = model.agent
        let current = session.id == agent.session && AgentText.sameFolder(project.folder, agent.folder)
        return Button {
            guard !DrawerSwipe.blocksTaps, !agent.opening else { return }
            Haptics.tap()
            Task { await agent.open(project.folder, session: session.id) }
        } label: {
            HStack(spacing: 8) {
                if session.pinned { LineIcon("pin.fill", size: IconSize.badge).foregroundStyle(Theme.subtle) }
                if session.parent != nil { LineIcon("arrow.triangle.branch", size: IconSize.badge).foregroundStyle(Theme.subtle) }
                Text(session.title)
                    .font(.system(size: TextSize.reading))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AgentSessionMark(session: session.id, current: current)
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier("agent.home.session")
        .contextMenu {
            Button("Переименовать", icon: "pencil") {
                name = session.title
                renaming = AgentSessionRef(folder: project.folder, session: session.id)
            }
            Button(session.pinned ? "Открепить" : "Закрепить", icon: session.pinned ? "pin.slash" : "pin") {
                Task { await agent.togglePin(session, in: project.folder) }
            }
            AgentForgetButton(session: session.id, current: current) {
                Task { await agent.remove([AgentSessionRef(folder: project.folder, session: session.id)]) }
            }
        }
    }
}

/// Сессия ждёт ответа или работает. Отдельный вид: признаки меняются часто, а список из-за них не пересчитывается.
/// О вопросе известно только у сессии, с которой есть связь; о других сервер говорит лишь, что они идут.
struct AgentSessionMark: View {
    @Environment(AppModel.self) private var model
    let session: String
    let current: Bool

    var body: some View {
        let agent = model.agent
        if current, agent.asked != nil || agent.card != nil {
            LineIcon("questionmark.bubble", size: IconSize.row)
                .foregroundStyle(Theme.wave)
                .accessibilityLabel("Ждёт ответа")
        } else if agent.working(session, current: current) {
            MoonIndicator(size: 16)
        }
    }
}
