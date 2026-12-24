import PhotosUI
import SwiftUI

/// «Агент» ПК на телефоне: та же сессия, что открыта на компьютере.
struct AgentScreen: View {
    enum Panel: String, Identifiable {
        case sessions, model, folders
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let onMenu: DrawerAction
    @State private var focused = false
    @State private var panel: Panel?
    /// Вопрос о папке показывается, когда закрылось окно, из которого её выбрали: два окна разом iOS не откроет.
    @State private var asked: AgentQuestion?
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false

    /// Поток идёт, только пока экран открыт и приложение впереди; открытая отсюда папка начинает его заново.
    private var streamKey: String { "\(scenePhase == .active)-\(model.agent.epoch)" }

    var body: some View {
        let agent = model.agent
        let feed = agent.folder != nil && agent.started
        Group {
            if feed {
                AgentFeedView()
                    .id(agent.session)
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
            if agent.folder != nil, !agent.denied {
                AgentComposer(focused: $focused) { open(.model) }
            } else if let problem = agent.problem {
                AgentProblem(text: problem).padding(.horizontal, 15).padding(.bottom, 8)
            }
        }
        .task(id: streamKey) {
            guard scenePhase == .active else { return }
            await agent.follow()
        }
        .sheet(item: $panel, onDismiss: { asked = agent.question }) { panel in
            Group {
                switch panel {
                case .sessions: AgentSessionsSheet { self.panel = .folders }
                case .model: AgentModelSheet()
                case .folders: AgentFoldersSheet()
                }
            }
            .presentationDragIndicator(.visible)
            .presentationBackground(Theme.sheet)
            .presentationCornerRadius(Radius.panel)
        }
        .onChange(of: agent.question) { _, question in
            if question == nil { asked = nil } else if panel == nil { asked = question } else { panel = nil }
        }
        .sheet(item: $asked, onDismiss: { agent.question = nil }) { question in
            AgentTrustSheet(question: question)
        }
        .alert("Название сессии", isPresented: $renaming) {
            TextField("", text: $name)
            Button("Сохранить") { rename() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить сессию?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let id = agent.session { Task { await agent.forget(id) } }
            }
            Button("Отмена", role: .cancel) {}
        }
        .onAppear {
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
            Spacer(minLength: 0)
            if agent.folder != nil {
                Button { open(.sessions) } label: {
                    VStack(spacing: 1) {
                        Text(agent.title)
                            .font(.system(size: TextSize.body, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .id(agent.title)
                            .transition(.opacity)
                        Text(AgentText.folderName(agent.folder ?? "") + (agent.status?.branch.map { " · " + $0 } ?? ""))
                            .font(.system(size: TextSize.caption))
                            .foregroundStyle(Theme.muted)
                    }
                    .lineLimit(1)
                    .animation(AgentMotion.appear, value: agent.title)
                    .frame(minHeight: Theme.headerButton)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("agent.sessions")
                Spacer(minLength: 0)
                capsule
            }
        }
        .padding(.horizontal, Theme.headerInset)
        .frame(height: Theme.headerButton)
    }

    private var capsule: some View {
        let agent = model.agent
        let locked = !agent.ready || agent.busy
        return HStack(spacing: 0) {
            Button {
                Haptics.tap()
                Task { await agent.renew() }
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: Theme.headerGlyph))
                    .offset(x: 1.5, y: -1)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .frame(width: 48, height: Theme.headerButton)
                    .contentShape(Rectangle())
            }
            .glassPressStyle()
            .disabled(!agent.ready || !agent.started)
            .accessibilityLabel("Новая сессия")
            .accessibilityIdentifier("agent.new")
            Menu {
                if let share = agent.status?.share {
                    Section("Контекст: \(Int((share * 100).rounded())) %") {
                        Button("Сжать контекст", systemImage: "arrow.down.right.and.arrow.up.left") { Task { await agent.compact() } }
                            .disabled(locked)
                        Button("Очистить контекст", systemImage: "eraser") { Task { await agent.clearContext() } }
                            .disabled(locked || !agent.started)
                    }
                }
                Button("Скопировать последний ответ", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = agent.lastAnswer
                    Haptics.success()
                }
                .disabled(agent.lastAnswer.isEmpty)
                Button("Новая ветка", systemImage: "arrow.triangle.branch") { Task { await agent.fork() } }
                    .disabled(locked || !agent.started)
                Divider()
                Button("Переименовать", systemImage: "pencil") {
                    name = agent.title
                    renaming = true
                }
                .disabled(!agent.ready || !agent.started)
                Button("Удалить сессию", systemImage: "trash", role: .destructive) { deleting = true }
                    .disabled(locked || !agent.started)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: Theme.headerGlyph, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .frame(width: 48, height: Theme.headerButton)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Ещё")
            .accessibilityIdentifier("agent.more")
        }
        .glassChrome(Capsule())
    }

    private func rename() {
        let agent = model.agent
        guard let folder = agent.folder,
              let session = agent.projects.first(where: { AgentText.sameFolder($0.folder, folder) })?.sessions.first(where: { $0.id == agent.session })
        else { return }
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
            VStack(spacing: 18) {
                Text(agent.folder == nil ? "С какой папкой работаем?" : "Чем займёмся?")
                    .font(Theme.display(21))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                Button { open(.sessions) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "folder")
                        Text(agent.folder.map(AgentText.folderName) ?? "Выбрать папку").lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: IconSize.badge, weight: .semibold)).foregroundStyle(Theme.muted)
                    }
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityIdentifier("agent.start.sessions")
            }
            .padding(.horizontal, 24)
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
    }
}

/// Ошибка действия: нажатие скрывает её.
struct AgentProblem: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        Button { model.agent.problem = nil } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.circle")
                Text(text)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "xmark").font(.system(size: IconSize.badge, weight: .semibold)).foregroundStyle(Theme.muted)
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

/// Поле «Агента»: очередь и фоновые команды над ним, картинки, модель, «Стоп» и «Отправить».
private struct AgentComposer: View {
    @Environment(AppModel.self) private var model
    @Binding var focused: Bool
    let onModel: () -> Void
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        let agent = model.agent
        VStack(spacing: 8) {
            if let problem = agent.problem { AgentProblem(text: problem) }
            if !agent.connected, agent.known, model.preview == nil { AgentLost() }
            ForEach(agent.status?.jobs ?? []) { job in
                line(AgentText.shortCommand(job.command), symbol: "terminal", mono: true, action: "Остановить", icon: "stop.fill") {
                    Task { await agent.stopJob(job) }
                }
            }
            ForEach(agent.status?.queued ?? []) { item in
                line("В очереди: «\(AgentText.userWords(item.text))»", symbol: "clock", mono: false, action: "Вернуть в поле", icon: "pencil") {
                    Task { await agent.withdraw(item) }
                }
            }
            card
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, focused ? 8 : 2)
        .animation(.easeOut(duration: 0.18), value: agent.problem)
        .animation(AgentMotion.appear, value: agent.status?.queued.count)
        .animation(AgentMotion.appear, value: agent.status?.jobs.count)
        .animation(AgentMotion.appear, value: agent.pictures)
        .animation(Theme.keyboardMorph, value: focused)
        .photosPicker(isPresented: $choosing, selection: $picked, maxSelectionCount: max(1, AgentModel.pictureLimit - agent.pictures.count),
                      matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await add(items) }
        }
    }

    private var card: some View {
        let agent = model.agent
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if !agent.pictures.isEmpty { pictures }
            ComposerInput(text: Binding(get: { agent.draft }, set: { agent.draft = $0 }), focused: $focused,
                          placeholder: "Задача для агента", maximumLines: 8)
                .overlay(alignment: .topLeading) {
                    if agent.draft.isEmpty {
                        Text("Задача для агента")
                            .font(.system(size: TextSize.reading))
                            .foregroundStyle(Theme.muted)
                            .allowsHitTesting(false)
                    }
                }
                .allowsHitTesting(focused)
                .padding(.horizontal, 15)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .accessibilityIdentifier("agent.input")
            HStack(spacing: 8) {
                round("plus", label: "Добавить картинки", ink: Theme.ink, face: Theme.capsuleControl) { choosing = true }
                    .disabled(agent.pictures.count >= AgentModel.pictureLimit)
                modelButton
                Spacer(minLength: 0)
                if agent.busy, agent.card == nil {
                    round("stop.fill", label: "Остановить", ink: Theme.ink, face: Theme.capsuleControl, size: IconSize.badge) {
                        Task { await agent.stop() }
                    }
                    .accessibilityIdentifier("agent.stop")
                    .transition(AgentMotion.button)
                }
                if !agent.busy || agent.canSend {
                    round("arrow.up", label: agent.busy ? "Добавить в очередь" : "Отправить", ink: .white, face: Theme.send) { submit() }
                        .disabled(!agent.canSend)
                        .opacity(agent.canSend ? 1 : 0.45)
                        .accessibilityIdentifier("agent.send")
                        .transition(AgentMotion.button)
                }
            }
            .animation(.easeOut(duration: 0.18), value: agent.busy)
            .animation(.easeOut(duration: 0.18), value: agent.canSend)
            .padding(.horizontal, 8)
            .padding(.bottom, 7)
        }
        .background { shape.fill(Theme.capsuleOpen).onTapGesture { focused = true } }
        .overlay(shape.strokeBorder(Theme.capsuleLine).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
    }

    private var modelButton: some View {
        let agent = model.agent
        let status = agent.status
        return Button(action: onModel) {
            HStack(spacing: 5) {
                Text(model.agentModelName(status?.model ?? "")).foregroundStyle(Theme.ink)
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

    private func line(_ text: String, symbol: String, mono: Bool, action: String, icon: String, run: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: IconSize.inline, weight: .medium))
            Text(text)
                .font(.system(size: TextSize.caption, design: mono ? .monospaced : .default))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: run) {
                Image(systemName: icon)
                    .font(.system(size: IconSize.inline, weight: .semibold))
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

    private func round(_ symbol: String, label: String, ink: Color, face: Color, size: CGFloat = IconSize.action, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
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
        focused = false
        Keyboard.hide()
        Task { await model.agent.send() }
    }

    private func add(_ items: [PhotosPickerItem]) async {
        let agent = model.agent
        for item in items {
            do {
                guard let raw = try await item.loadTransferable(type: Data.self) else { continue }
                let data = try StudioFile.picture(raw).data
                guard agent.pictures.count < AgentModel.pictureLimit else { return }
                agent.pictures.append(AgentModel.AgentPicture(data: data))
            } catch {
                agent.problem = (error as? APIError)?.message ?? "Не удалось загрузить фото из галереи."
            }
        }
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
                    Image(systemName: "xmark")
                        .font(.system(size: IconSize.badge, weight: .bold))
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
