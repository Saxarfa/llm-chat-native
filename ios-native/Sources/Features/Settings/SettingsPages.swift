import PhotosUI
import SwiftUI

// Разделы настроек. Всё сохраняется сразу (имя — когда закончили печатать), без кнопки «Сохранить».

/// «Профиль»: фото, имя, логин.
struct ProfilePage: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var picked: PhotosPickerItem?
    @State private var choosing = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 12) {
                    AvatarView(image: model.user?.avatar, name: model.user?.shownName ?? "?", size: 96)
                    HStack(spacing: 10) {
                        Button("Изменить фото") { choosing = true }
                            .buttonStyle(PillButtonStyle())
                        if AvatarCache.image(model.user?.avatar) != nil {
                            Button("Удалить") {
                                Task { _ = await model.updateProfile(avatar: "") }
                            }
                            .buttonStyle(PillButtonStyle())
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

                SectionCaption(text: "Имя")
                SettingsCard {
                    TextField("", text: $name, prompt: Text(model.user?.username ?? "Имя").foregroundStyle(Theme.subtle))
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.ink)
                        .textContentType(.nickname)
                        .submitLabel(.done)
                        .focused($typing)
                        .onSubmit(saveName)
                        .padding(.horizontal, RowMetrics.plainLeading)
                        .frame(minHeight: RowMetrics.height)
                        .accessibilityIdentifier("profile.name")
                }

                SectionCaption(text: "Аккаунт")
                SettingsCard {
                    ValueRow(title: "Логин", value: model.user?.username ?? "")
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .images)
        .onAppear { name = model.user?.displayName ?? "" }
        .onChange(of: typing) { _, focused in
            if !focused { saveName() }
        }
        .onDisappear(perform: saveName)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                      let avatar = AvatarCache.encode(image) else {
                    model.settingsNotice = "Не удалось открыть фото."
                    return
                }
                _ = await model.updateProfile(avatar: avatar)
            }
        }
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (model.user?.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        Task { _ = await model.updateProfile(name: String(trimmed.prefix(80))) }
    }
}

/// Небольшая кнопка-капсула (действия под аватаром).
struct PillButtonStyle: ButtonStyle {
    /// На карточке того же цвета кнопке нужна своя подложка.
    var fill: Color = Theme.card
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: TextSize.note, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 38)
            .background(fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.4)
    }
}

/// «Компьютер»: адрес, сервисы, нагрузка и задачи с остановкой — как «Система и задачи» на сайте.
struct ComputerPage: View {
    @Environment(AppModel.self) private var model
    let onChangeServer: () -> Void
    @State private var overview: SystemOverview?
    @State private var failure: String?
    @State private var stopping: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SettingsCard {
                    ValueRow(title: "Адрес", value: model.serverLabel)
                    CardDivider()
                    Button(action: onChangeServer) {
                        ToolRowLabel(title: "Сменить адрес компьютера", symbol: "arrow.left.arrow.right")
                    }
                    .buttonStyle(RowPressStyle())
                }

                if let overview {
                    content(overview)
                } else if let failure {
                    SettingsNote(text: failure, symbol: "exclamationmark.circle")
                } else {
                    ProgressView().tint(Theme.muted).frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
        .refreshable { await load() }
        .task {
            // Как на сайте: состояние обновляется раз в 5 секунд, пока раздел открыт.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    @ViewBuilder
    private func content(_ overview: SystemOverview) -> some View {
        SectionCaption(text: "Сервисы")
        SettingsCard {
            ForEach(Array(overview.services.enumerated()), id: \.element.id) { index, service in
                if index > 0 { CardDivider() }
                HStack(spacing: 12) {
                    Circle()
                        .fill(service.online ? Color(hex: 0x4CAF6A) : Theme.danger)
                        .frame(width: 8, height: 8)
                        .frame(width: 24)
                    Text(service.name)
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(service.online ? "Доступен" : "Нет связи")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.subtle)
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: RowMetrics.height)
            }
        }

        SectionCaption(text: "Нагрузка")
        SettingsCard {
            meter("Процессор", value: "\(Int(overview.cpuPercent.rounded()))%", fraction: overview.cpuPercent / 100)
            CardDivider()
            meter("Оперативная память", value: "\(Self.gb(overview.ramUsedMB)) из \(Self.gb(overview.ramTotalMB))",
                  fraction: overview.ramTotalMB > 0 ? overview.ramUsedMB / overview.ramTotalMB : 0)
            ForEach(overview.gpus) { gpu in
                CardDivider()
                meter(gpu.name, value: "\(Self.gb(gpu.usedMB)) из \(Self.gb(gpu.totalMB)) · \(gpu.utilization)%",
                      fraction: gpu.totalMB > 0 ? gpu.usedMB / gpu.totalMB : 0)
            }
            CardDivider()
            ValueRow(title: "Загружены", value: overview.loadedModels.isEmpty ? "нет моделей"
                     : overview.loadedModels.map { model.settings.modelName($0) }.joined(separator: ", "))
        }

        let tasks = overview.tasks + model.queuedTasks
        SectionCaption(text: "Задачи · \(tasks.count)" + (overview.gpuBusy ? " · видеокарта занята" : ""))
        SettingsCard {
            if tasks.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark")
                    Text("Нет активных задач")
                }
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: RowMetrics.height)
            }
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                if index > 0 { CardDivider() }
                taskRow(task)
            }
        }
    }

    private func meter(_ title: String, value: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: TextSize.caption).monospacedDigit())
                    .foregroundStyle(Theme.subtle)
                    .lineLimit(1)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fillActive)
                    Capsule().fill(fraction >= 0.9 ? Theme.danger : Theme.accent)
                        .frame(width: max(3, geometry.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 12)
    }

    private func taskRow(_ task: SystemTask) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(task.kindTitle) · \(task.title)")
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text(task.phase + (task.progress.map { " · \($0)%" } ?? ""))
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.subtle)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if task.stoppable {
                Button {
                    Task { await stop(task) }
                } label: {
                    Group {
                        if stopping == task.id {
                            ProgressView().controlSize(.small).tint(Theme.muted)
                        } else {
                            Image(systemName: "stop.fill")
                                .font(.system(size: IconSize.badge, weight: .semibold))
                        }
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36)
                    .background(Theme.fillActive, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(stopping != nil)
                .accessibilityLabel("Остановить задачу")
                .accessibilityIdentifier("computer.stop")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
    }

    private func load() async {
        // Режим снимков: пример загружается один раз, иначе опрос раз в 5 с возвращал остановленную задачу.
        if model.preview != nil, overview != nil { return }
        do {
            overview = try await model.systemOverview()
            failure = nil
        } catch is CancellationError {
        } catch {
            if overview == nil { failure = (error as? APIError)?.message ?? "Не удалось получить состояние компьютера." }
        }
    }

    private func stop(_ task: SystemTask) async {
        Haptics.tap()
        stopping = task.id
        do {
            try await model.stopTask(task)
            if model.preview != nil { overview?.tasks.removeAll { $0.id == task.id && $0.kind == task.kind } }
        } catch {
            model.settingsNotice = (error as? APIError)?.message ?? "Не удалось остановить задачу."
        }
        stopping = nil
        if model.preview == nil { await load() }
    }

    nonisolated static func gb(_ megabytes: Double) -> String {
        String(format: "%.1f ГБ", megabytes / 1024).replacingOccurrences(of: ".", with: ",")
    }
}

/// «Модели»: поиск и список; у модели — свой профиль.
struct ModelsPage: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let ids = model.profileModels.filter { id in
            query.isEmpty || "\(id) \(name(id))".localizedCaseInsensitiveContains(query)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.subtle)
                    TextField("", text: $query, prompt: Text("Название модели").foregroundStyle(Theme.subtle))
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: RowMetrics.height)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

                if query.isEmpty, !model.models.isEmpty {
                    SettingsCard {
                        NavigationLink(value: SettingsPage.order) {
                            ToolRowLabel(title: "Порядок и видимость", symbol: "arrow.up.arrow.down", height: RowMetrics.height)
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("models.arrange")
                    }
                }

                SettingsCard {
                    if ids.isEmpty {
                        Text("Модели не найдены")
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.muted)
                            .padding(16)
                    }
                    ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                        if index > 0 { CardDivider() }
                        NavigationLink(value: SettingsPage.model(id)) {
                            HStack(spacing: 12) {
                                ModelPortrait(modelID: id, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(name(id))
                                            .font(.system(size: RowMetrics.text))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        if id == ChatConfig.text(model.settings.shared["model"]) {
                                            Text("По умолчанию")
                                                .font(.system(size: TextSize.micro, weight: .medium))
                                                .foregroundStyle(Theme.subtle)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Theme.fillActive, in: Capsule())
                                        }
                                    }
                                    Text(id)
                                        .font(.system(size: TextSize.caption))
                                        .foregroundStyle(Theme.subtle)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: IconSize.badge, weight: .semibold))
                                    .foregroundStyle(Theme.subtle)
                            }
                            .padding(.horizontal, RowMetrics.plainLeading)
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("models.row")
                    }
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func name(_ id: String) -> String {
        model.settings.modelName(id)
    }
}

/// Страница модели: сразу всё — фото, название и описание, системный промпт и все параметры
/// ответа (раньше параметры открывались ещё одним окном: «слишком много нажимать» — 13.11.2026).
/// Та же страница открывается из «Моделей на телефоне» — там же имя и фото скачанной модели.
struct ModelProfilePage: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    @State private var alias = ""
    @State private var tagline = ""
    @State private var editingPortrait = false
    @State private var picked: PhotosPickerItem?
    @State private var choosing = false
    @FocusState private var focus: Field?

    private enum Field { case alias, tagline }

    private var profile: [String: Any] { ChatConfig.dict(model.settings.modelProfiles[modelID]) }
    private var defaultName: String { model.settings.chatGPT[modelID]?.name ?? ChatConfig.modelName(modelID, profiles: [:]) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 12) {
                    Button { editingPortrait = true } label: {
                        ModelPortrait(modelID: modelID, size: 84)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "pencil").font(.system(size: IconSize.inline, weight: .medium))
                                    .frame(width: 26, height: 26).background(Theme.card, in: Circle())
                            }
                    }
                    .buttonStyle(PressScaleStyle())
                    HStack(spacing: 10) {
                        Button("Изменить фото") { choosing = true }
                            .buttonStyle(PillButtonStyle())
                        if AvatarCache.image(ChatConfig.text(profile["avatar"])) != nil {
                            Button("Удалить") {
                                Task { await model.saveModelProfile(modelID, ["avatar": ""]) }
                            }
                            .buttonStyle(PillButtonStyle())
                        }
                    }
                    // Модель новых сессий — общая с сайтом, поэтому моделью телефона она не бывает.
                    if !PhoneModelID.isPhone(modelID) {
                        let usual = modelID == ChatConfig.text(model.settings.shared["model"])
                        Button(usual ? "По умолчанию" : "Сделать по умолчанию") {
                            Task { _ = await model.saveShared(["model": modelID]) }
                        }
                        .buttonStyle(PillButtonStyle())
                        .disabled(usual)
                        .accessibilityIdentifier("model.default")
                    }
                    Text(PhoneModelID.isPhone(modelID) ? PhoneModelID.file(of: modelID) : modelID)
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

                SectionCaption(text: "Оформление")
                SettingsCard {
                    field("Название", text: $alias, prompt: defaultName, which: .alias)
                    CardDivider()
                    field("Описание", text: $tagline, prompt: "", which: .tagline)
                }

                // У моделей картинок своя инструкция — она среди их параметров ниже.
                if !ChatParameters.isNano(modelID) {
                    SectionCaption(text: "Системный промпт")
                    PromptPresetBar(current: ChatConfig.text(model.modelConfig(modelID)["systemPrompt"]) ?? "") { text in
                        await model.saveModelInstruction(text, model: modelID)
                    }
                    SettingsCard {
                        InstructionEditor(placeholder: "Системный промпт",
                                          saved: ChatConfig.text(model.modelConfig(modelID)["systemPrompt"])
                                              ?? ChatConfig.text(profile["systemPrompt"]) ?? "") { text in
                            await model.saveModelInstruction(text, model: modelID)
                        }
                    }
                }

                ModelParameters(modelID: modelID, showsInstruction: false)
                    .id(modelID)
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("model.page")
        .sheet(isPresented: $editingPortrait) {
            let active = modelID == model.activeModelID
            PortraitEditor(modelID: modelID, profile: profile, level: ContextLevel(fraction: active ? model.activeContext?.fraction : nil))
        }
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .images)
        .onAppear {
            alias = ChatConfig.text(profile["alias"]) ?? ""
            tagline = ChatConfig.text(profile["tagline"]) ?? ""
        }
        .onChange(of: focus) { old, _ in
            if let old { save(old) }
        }
        .onDisappear {
            save(.alias)
            save(.tagline)
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                      let avatar = AvatarCache.encode(image) else {
                    model.settingsNotice = "Не удалось открыть фото."
                    return
                }
                await model.saveModelProfile(modelID, ["avatar": avatar, "avatarMode": "photo"])
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, which: Field) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.ink)
                .frame(width: 96, alignment: .leading)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.subtle))
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.ink)
                .focused($focus, equals: which)
                .submitLabel(.done)
                .onSubmit { save(which) }
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .frame(minHeight: RowMetrics.height)
    }

    private func save(_ which: Field) {
        let key = which == .alias ? "alias" : "tagline"
        let value = (which == .alias ? alias : tagline).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != (ChatConfig.text(profile[key]) ?? "") else { return }
        Task { await model.saveModelProfile(modelID, [key: value]) }
    }
}

/// Страница модели отдельным окном — из «Моделей на телефоне».
struct ModelProfileSheet: View {
    let modelID: String

    var body: some View {
        NavigationStack {
            ModelProfilePage(modelID: modelID)
                .settingsPage("Настройки модели", symbol: "xmark", label: "Закрыть")
        }
        .tint(Theme.ink)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .settingsNotice()
    }
}

/// «Веб-поиск»: режим для новых чатов, источник, число результатов и исключённые сайты. Ключ Tavily — только на сайте.
struct SearchPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shared = model.settings.shared
        let mode = ChatConfig.text(shared["searchMode"]) ?? "auto"
        let count = Int(ChatParameters.number(shared["searchMaxResults"]) ?? 5)
        let provider = ChatConfig.text(shared["searchProvider"]) ?? "searxng"
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SectionCaption(text: "Режим для новых сессий")
                SettingsCard {
                    ForEach(Array(ChatParameters.searchModes.enumerated()), id: \.element.id) { index, choice in
                        if index > 0 { CardDivider() }
                        Button {
                            Haptics.tap()
                            Task { _ = await model.saveShared(["searchMode": choice.value]) }
                        } label: {
                            HStack(spacing: 12) {
                                Text(choice.label)
                                    .font(.system(size: RowMetrics.text))
                                    .foregroundStyle(Theme.ink)
                                Spacer()
                                if choice.value == mode {
                                    SelectedMark()
                                }
                            }
                            .padding(.horizontal, RowMetrics.plainLeading)
                            .frame(minHeight: RowMetrics.height)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityAddTraits(choice.value == mode ? .isSelected : [])
                    }
                }

                SectionCaption(text: "Источник")
                SettingsCard {
                    ChoiceRow(title: "Провайдер", choices: [Choice("searxng", "SearXNG"), Choice("tavily", "Tavily")],
                              selected: provider) { value in
                        Task { _ = await model.saveShared(["searchProvider": value]) }
                    }
                    if provider == "searxng" {
                        CardDivider()
                        SettingsTextRow(title: "Адрес SearXNG", saved: ChatConfig.text(shared["searxngUrl"]) ?? "") { value in
                            guard value.isEmpty || FeedSource.web(value) != nil else {
                                model.settingsNotice = "Введите адрес, начиная с http:// или https://."
                                return
                            }
                            Task { _ = await model.saveShared(["searxngUrl": value]) }
                        }
                    }
                    CardDivider()
                    SettingsTextRow(title: "Исключённые домены", saved: (shared["searchBlacklist"] as? String) ?? "") { value in
                        Task { _ = await model.saveShared(["searchBlacklist": value]) }
                    }
                }

                SectionCaption(text: "Результаты")
                SettingsCard {
                    Stepper(value: Binding(get: { count }, set: { value in
                        Haptics.selection()
                        Task { _ = await model.saveShared(["searchMaxResults": value]) }
                    }), in: 1...20) {
                        HStack {
                            Text("Количество результатов")
                                .font(.system(size: RowMetrics.text))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            Text("\(count)")
                                .font(.system(size: TextSize.body).monospacedDigit())
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.horizontal, RowMetrics.plainLeading)
                    .frame(minHeight: RowMetrics.height)
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
    }
}
