import PhotosUI
import SwiftUI

/// «Актёры и пресеты»: нажатие начинает новую сессию, правка и удаление — в меню строки.
struct ActorsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Из панели разделов здесь открывается та же библиотека, что из выбора модели.
    var onMenu: DrawerAction? = nil
    let onStart: () -> Void
    /// Список прошлого показа: раздел создаётся заново при каждом входе, а пресеты с обложками качаются долго.
    private static var known: (owner: String, actors: [ActorPreset])?
    @State private var loaded: [ActorPreset]?
    @State private var loading = true
    @State private var problem: String?
    @State private var editing: Draft?
    @State private var creating = false
    @State private var deleting: ActorPreset?

    private struct Draft: Identifiable {
        let id = UUID()
        let actor: ActorPreset
    }

    private var owner: String { (model.user.map { "\($0.id)" } ?? "") + "|" + (model.serverURL?.absoluteString ?? "") }
    private var actors: [ActorPreset] { loaded ?? (Self.known?.owner == owner ? Self.known?.actors : nil) ?? [] }

    var body: some View {
        let actors = actors
        VStack(spacing: 0) {
            if let onMenu {
                HStack {
                    CircleIconButton(symbol: "line.3.horizontal", label: "Меню") { onMenu() }
                    Spacer()
                    if !actors.isEmpty { newPreset }
                }
                .frame(height: Theme.headerButton)
                .padding(.horizontal, Theme.headerInset)
            } else {
                SheetBar(title: "Актёры и пресеты", symbol: "xmark", label: "Закрыть", action: { dismiss() }) {
                    newPreset
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if onMenu != nil {
                        Text("Актёры и пресеты")
                            .font(.system(size: TextSize.screen, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(.leading, 28 - RowMetrics.cardInset)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let problem { SettingsNote(text: problem, symbol: "exclamationmark.triangle") }
                    if loading, actors.isEmpty {
                        ProgressView().tint(Theme.muted).frame(maxWidth: .infinity).padding(.top, 40)
                    } else if actors.isEmpty, problem == nil, onMenu != nil {
                        firstPreset
                    } else if actors.isEmpty, problem == nil {
                        Text("Пресетов пока нет")
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    if !actors.isEmpty { list.transition(.opacity) }
                }
                .animation(Theme.appear, value: Self.versions(actors))
                .animation(Theme.appear, value: loading)
                .animation(Theme.appear, value: problem)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, onMenu == nil ? 8 : 24)
                .padding(.bottom, 32)
            }
            if onMenu != nil { SectionBar() }
        }
        .background((onMenu == nil ? Theme.sheet : Theme.canvas).ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.sheet)
        .task(id: model.presetRevision) { await load() }
        .sheet(item: $editing) { draft in
            ActorEditor(actor: draft.actor) { Task { await load() } }
        }
        .confirmationDialog("Удалить пресет?", isPresented: asking, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let deleting { Task { await remove(deleting) } }
                deleting = nil
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        } message: {
            Text("«\(deleting?.name ?? "")»")
        }
        .accessibilityIdentifier("actors.sheet")
    }

    private var cannotCreate: Bool { model.offline || PhoneModelID.isPhone(model.activeModelID) }

    private func create() {
        guard !DrawerSwipe.blocksTaps, !creating else { return }
        creating = true
        Task {
            editing = Draft(actor: await model.newActor())
            creating = false
        }
    }

    private var newPreset: some View {
        CircleIconButton(symbol: "plus", label: "Новый пресет", action: create)
            .disabled(cannotCreate)
    }

    private var firstPreset: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ForEach(["book", "text.bubble", "rectangle.on.rectangle.angled", "photo.badge.plus", "character.bubble"], id: \.self) { icon in
                    let center = icon == "rectangle.on.rectangle.angled"
                    LineIcon(icon, size: IconSize.hero)
                        .foregroundStyle(center ? Color.white : Theme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 56, maxHeight: 56)
                        .background(center ? Theme.accent : Theme.capsuleControl, in: RoundedRectangle(cornerRadius: Radius.control))
                        .opacity(icon == "book" || icon == "character.bubble" ? 0.4 : 1)
                }
            }
            .frame(height: 56)
            .padding(.bottom, 22)
            Text("Создайте первый пресет")
                .font(.system(size: TextSize.body, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text(model.offline ? "Для создания пресета нужно подключение к сайту." : cannotCreate ? "Для создания пресета выберите модель с компьютера или из облака." : "Выберите модель, задайте роль и сохраните её настройки для новых сессий.")
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
                .lineSpacing(4)
                .frame(maxWidth: 340)
                .padding(.top, 8)
            Button(action: create) {
                Text("Создать пресет")
                    .font(.system(size: TextSize.note, weight: .semibold))
                    .foregroundStyle(Theme.buttonPrimaryText)
                    .padding(.horizontal, 22)
                    .frame(height: 48)
                    .background(Theme.buttonPrimary, in: Capsule())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(cannotCreate)
            .opacity(cannotCreate ? 0.45 : 1)
            .padding(.top, 24)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { height, _ in max(280, height - 112) }
    }

    private var asking: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var list: some View {
        SettingsCard {
            ForEach(actors) { actor in
                if actor.id != actors.first?.id { CardDivider(inset: 76) }
                Button {
                    guard !DrawerSwipe.blocksTaps else { return }
                    model.start(actor)
                    if onMenu == nil { dismiss() }
                    onStart()
                } label: {
                    ActorRow(actor: actor) { menu(actor) }
                }
                .buttonStyle(RowPressStyle())
                .contextMenu { menu(actor) }
                .accessibilityIdentifier("actors.row")
            }
        }
    }

    /// Обложки сравнивать дорого: правка меняет номер версии.
    private static func versions(_ actors: [ActorPreset]) -> [String] { actors.map { $0.id + "/\($0.version)" } }

    private func show(_ next: [ActorPreset]) {
        Self.known = (owner, next)
        if loaded == nil || Self.versions(next) != Self.versions(actors) { loaded = next }
    }

    @ViewBuilder
    private func menu(_ actor: ActorPreset) -> some View {
        Button { editing = Draft(actor: actor) } label: { Label("Изменить", icon: "pencil") }
        Button { editing = Draft(actor: actor.copy) } label: { Label("Сделать копию", icon: "plus.square.on.square") }
        Button(role: .destructive) { deleting = actor } label: { Label("Удалить", icon: "trash") }
    }

    private func load() async {
        do {
            show(try await model.loadActors())
            problem = nil
        } catch {
            // Поток событий переподключился и начал загрузку заново.
            guard !Task.isCancelled else { return }
            problem = (error as? APIError)?.message ?? "Не удалось загрузить пресеты."
        }
        loading = false
    }

    private func remove(_ actor: ActorPreset) async {
        do {
            try await model.deleteActor(actor)
            show(actors.filter { $0.id != actor.id })
            problem = nil
            Haptics.success()
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось удалить пресет."
            Haptics.error()
        }
    }
}

private struct ActorRow<Items: View>: View {
    @Environment(AppModel.self) private var model
    /// Свайп шторки начат на «⋯»: меню открывает система на отрыве пальца (`TouchMark`).
    @State private var held = false
    let actor: ActorPreset
    @ViewBuilder let menu: Items

    var body: some View {
        HStack(spacing: 14) {
            AvatarView(image: actor.cover, name: actor.name, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(actor.name)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(actor.about.isEmpty ? model.settings.modelName(actor.modelID) : actor.about)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 4)
            Menu { menu } label: {
                LineIcon("ellipsis", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(held)
            .background(TouchMarker(lock: { held = $0 }))
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

/// Правка пресета.
struct ActorEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var actor: ActorPreset
    @State private var saving = false
    @State private var problem: String?
    @State private var conflict = false
    @State private var confirmClose = false
    @State private var picked: PhotosPickerItem?
    private let initial: ActorPreset
    private let onSaved: () -> Void

    init(actor: ActorPreset, onSaved: @escaping () -> Void) {
        _actor = State(initialValue: actor)
        initial = actor
        self.onSaved = onSaved
    }

    private var models: [Choice] {
        var list = model.models.map { Choice($0.id, $0.name) }
        if !actor.modelID.isEmpty, !list.contains(where: { $0.value == actor.modelID }) {
            list.insert(Choice(actor.modelID, model.settings.modelName(actor.modelID)), at: 0)
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: initial.id.isEmpty ? "Новый пресет" : "Пресет", symbol: "xmark", label: "Закрыть", action: close) {
                CircleIconButton(symbol: "checkmark", label: "Сохранить") { Task { await save(actor) } }
                    .disabled(saving || actor.problem != nil)
            }
            // Вне прокрутки: «Сохранить» доступно с любого места, и ответ должен быть виден.
            if problem != nil || conflict {
                VStack(alignment: .leading, spacing: 10) {
                    if let problem { SettingsNote(text: problem, symbol: "exclamationmark.triangle") }
                    if conflict {
                        Button("Сохранить как копию") { Task { await save(actor.copy) } }
                            .buttonStyle(PillButtonStyle())
                            .disabled(saving)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    cover
                    identity
                    SectionCaption(text: "Системный промпт")
                    ActorText(text: $actor.prompt, height: 180)
                    ActorParameters(actor: $actor)
                    ActorKnowledge(selection: $actor.knowledge)
                    ActorImagesSection(images: $actor.images)
                }
                .animation(Theme.appear, value: actor.knowledge.enabled)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .interactiveDismissDisabled(actor != initial)
        .confirmationDialog("Закрыть без сохранения?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Закрыть", role: .destructive) { dismiss() }
            Button("Продолжить правку", role: .cancel) {}
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await setCover(item) }
        }
    }

    private var cover: some View {
        VStack(spacing: 12) {
            AvatarView(image: actor.cover, name: actor.name.isEmpty ? "?" : actor.name, size: 84)
            HStack(spacing: 10) {
                PhotosPicker(selection: $picked, matching: .images) { Text("Изменить фото") }
                    .buttonStyle(PillButtonStyle())
                if !actor.cover.isEmpty {
                    Button("Удалить") { actor.cover = "" }
                        .buttonStyle(PillButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var identity: some View {
        SettingsCard {
            line("Название", text: $actor.name)
            CardDivider()
            line("Описание", text: $actor.about)
            CardDivider()
            line("Приветствие", text: $actor.greeting)
            CardDivider()
            ChoiceRow(title: "Модель", choices: models, selected: actor.modelID) { actor.modelID = $0 }
        }
    }

    private func line(_ title: String, text: Binding<String>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(Theme.ink)
                .frame(width: 116, alignment: .leading)
            TextField("", text: text, axis: .vertical)
                .foregroundStyle(Theme.ink)
                .lineLimit(1...4)
        }
        .font(.system(size: RowMetrics.text))
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 14)
    }

    private func close() {
        if actor == initial { dismiss() } else { confirmClose = true }
    }

    private func save(_ value: ActorPreset) async {
        guard !saving else { return }
        if let reason = value.problem {
            problem = reason
            return
        }
        saving = true
        defer { saving = false }
        do {
            _ = try await model.saveActor(value)
            Haptics.success()
            onSaved()
            dismiss()
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось сохранить пресет."
            conflict = (error as? APIError)?.status == 409
            Haptics.error()
        }
    }

    private func setCover(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            problem = "Не удалось загрузить фото."
            return
        }
        let encoded = await Task.detached(priority: .userInitiated) { () -> String? in
            guard let image = ImageStore.downsample(data, maxPixel: 960), let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
            return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        }.value
        if let encoded { actor.cover = encoded } else { problem = "Не удалось подготовить обложку. Выберите другое изображение." }
    }
}

struct ActorText: View {
    @Binding var text: String
    let height: CGFloat

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: TextSize.reading))
            .foregroundStyle(Theme.ink)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
    }
}

/// Параметры, которые есть у выбранной модели, рассуждения и поиск.
private struct ActorParameters: View {
    @Environment(AppModel.self) private var model
    @Binding var actor: ActorPreset

    var body: some View {
        let specs = ChatParameters.allSpecs(for: actor.modelID, onPhone: false)
        SectionCaption(text: "Модель")
        SettingsCard {
            reasoning
            ChoiceRow(title: "Веб-поиск", choices: ChatParameters.searchModes,
                      selected: actor.config["searchMode"] as? String ?? "disabled") { actor.config["searchMode"] = $0 }
            ForEach(specs) { spec in
                CardDivider()
                ParameterRow(spec: spec, value: (actor.config[spec.key] as? NSNumber)?.doubleValue ?? spec.min) { value in
                    actor.config[spec.key] = spec.isInteger ? Int(value.rounded()) as Any : value as Any
                }
            }
        }
        Button("Взять из профиля модели") { actor.use(model.settings, model: actor.modelID) }
            .buttonStyle(PillButtonStyle())
    }

    @ViewBuilder
    private var reasoning: some View {
        switch model.settings.reasoning(actor.modelID) {
        case .toggle:
            ToggleRow(title: "Рассуждения", isOn: actor.config["thinking"] as? Bool ?? true) { actor.config["thinking"] = $0 }
            CardDivider()
        case .levels(let levels):
            ChoiceRow(title: "Рассуждения", choices: levels.filter { $0.value != "max" && $0.value != "none" },
                      selected: ChatParameters.level(actor.modelID, config: actor.config)) { value in
                actor.config.merge(ChatParameters.levelPatch(actor.modelID, value: value, config: actor.config)) { _, new in new }
            }
            CardDivider()
        case nil:
            EmptyView()
        }
    }
}

private struct ActorKnowledge: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: KnowledgeSelection

    var body: some View {
        SectionCaption(text: "Базы знаний")
        SettingsCard {
            ToggleRow(title: "Использовать базу знаний", isOn: selection.enabled) { selection.enabled = $0 }
            if selection.enabled {
                Group {
                    ForEach(model.knowledgeLibraries) { library in
                        CardDivider()
                        ToggleRow(title: library.name, isOn: selection.collections.contains(library.id)) { on in
                            selection.collections.removeAll { $0 == library.id }
                            if on { selection.collections.append(library.id) }
                        }
                    }
                    CardDivider()
                    ToggleRow(title: "Отвечать только по базе", isOn: selection.strict) { selection.strict = $0 }
                }
                .transition(.opacity)
            }
        }
        .task { _ = await model.loadLibraries() }
    }
}
