import SwiftUI

/// «Выбор модели»: избранное и поиск по всему каталогу, с настройками видимости с сайта.
struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page] = []
    @State private var query = ""
    @State private var catalogQuery = ""
    @State private var savingFavorite = false
    @State private var showPhone = false
    @State private var showSettings = false

    @State private var showEditor = false
    @State private var showShelf = false
    /// «Вид панели» открывается, когда ушло окно «Мои модели»: два окна разом iOS не показывает.
    @State private var layoutNext = false
    @State private var showActors = false
    @State private var toggled = Set<String>()
    @State private var detent: PresentationDetent

    enum Page: Hashable { case reasoning, catalog }

    init(height: ModelPanel.Height) {
        _detent = State(initialValue: Self.detent(height))
    }

    private static func detent(_ height: ModelPanel.Height) -> PresentationDetent {
        switch height {
        case .half: return .medium
        case .tall: return .fraction(0.75)
        case .full: return .large
        }
    }

    private var layout: ModelPanel { model.panel.layout }

    var body: some View {
        NavigationStack(path: $path) {
            main
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .reasoning: ReasoningPage(modelID: model.activeModelID)
                    case .catalog: catalogPage
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents(layout.height == .tall ? [.medium, .fraction(0.75), .large] : [.medium, .large], selection: $detent)
        .onChange(of: model.panel) { old, new in
            query = ""
            toggled = []
            if old.layout.height != new.layout.height { detent = Self.detent(new.layout.height) }
        }
        .sheet(isPresented: $showEditor) { ModelPanelEditor(initial: model.panel) }
        .sheet(isPresented: $showShelf, onDismiss: {
            if layoutNext { showEditor = true }
            layoutNext = false
        }) { shelfEditor }
        .sheet(isPresented: $showActors) { ActorsSheet(onStart: { dismiss() }) }
        .task {
            guard model.preview == .actors else { return }
            try? await Task.sleep(for: .milliseconds(700))
            showActors = true
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.sheet)
        .task {
            guard !model.offline else { return }
            // Каталог уже есть: свежий придёт, когда окно выедет.
            if !model.models.isEmpty { try? await Task.sleep(for: .milliseconds(450)) }
            if !Task.isCancelled { await model.refreshModels() }
        }
        .settingsNotice()
        .sheet(isPresented: $showSettings) {
            ModelSettingsSheet()
        }
        .sheet(isPresented: $showPhone) {
            PhoneModelsSheet { id in
                Task { await model.selectModel(id) }
                showPhone = false
                dismiss()
            }
            .environment(model)
        }
        .task {
            // Режим снимков: второе окно — после того, как первое доехало.
            guard model.preview == .phoneModels || model.preview == .phoneSettings || model.preview == .phoneMemory else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            showPhone = true
        }
    }

    private var main: some View {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let catalog = model.panelCatalog(query: query)
        let blocks = layout.blocks.filter(\.visible)
        let sections = searching ? [:] : catalog.sections(blocks, current: model.activeModelID, recent: model.recentModels,
                                                         mine: model.shelfModels(catalog))
        return VStack(spacing: 0) {
            SheetBar(title: "Модель", symbol: "xmark", label: "Закрыть", action: { dismiss() }) {
                // Без «Моих моделей» на панели список собирать негде — сразу её раскладка.
                CircleIconButton(symbol: "slider.horizontal.3", label: "Настроить список") {
                    if layout.visibleKinds.contains(.main) { showShelf = true } else { showEditor = true }
                }
                    .accessibilityIdentifier("picker.panel")
                    .overlay(alignment: .leading) {
                        if model.modelsLoading {
                            ProgressView().controlSize(.small).tint(Theme.muted).offset(x: -24)
                        }
                    }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.allModels.isEmpty { emptyState.padding(.vertical, 24) }
                    ForEach(blocks) { block in
                        if block.kind == .search {
                            searchField($query)
                            if searching { results(catalog) }
                        } else if !searching {
                            section(block, catalog: catalog, entries: sections[block.id] ?? [])
                        }
                    }
                    // Даже при пустой раскладке модели и загрузки телефона остаются доступны.
                    if !searching {
                        if layout.needsCatalog, !layout.visibleKinds.contains(.other) {
                            SettingsCard {
                                navRow(title: "Все модели", value: nil, identifier: "picker.catalog") { open(.catalog) }
                            }
                        } else if layout.visibleKinds.isDisjoint(with: [.other, .phone]) {
                            SettingsCard { PhoneManageRow { showPhone = true } }
                        }
                        if !blocks.contains(where: { $0.kind == .reasoning }) { defaultCard }
                        if !model.offline {
                            SettingsCard {
                                navRow(title: "Актёры и пресеты", value: model.activeActor?.name, identifier: "picker.actors") {
                                    showActors = true
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sheet.ignoresSafeArea())
        .task(id: layout) { await model.loadPanelInfo(layout) }
    }

    @ViewBuilder private func section(_ block: PanelBlock, catalog: PanelCatalog, entries: [PanelEntry]) -> some View {
        switch block.kind {
        case .search: EmptyView()
        case .reasoning:
            if let reasoning = model.panelLevels(model.activeModelID).first(where: { $0.value == model.panelLevel }) {
                SettingsCard {
                    navRow(title: "Усилия", value: reasoning.label, identifier: "picker.reasoning") { open(.reasoning) }
                }
            }
            defaultCard
        case .other:
            SettingsCard {
                navRow(title: "Все модели", value: String(catalog.items.count), identifier: "picker.other") { open(.catalog) }
            }
        case .main:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Мои модели").foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Изменить") {
                        Haptics.tap()
                        showShelf = true
                    }
                    .buttonStyle(PressScaleStyle())
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("picker.edit")
                }
                .font(.system(size: TextSize.note, weight: .medium))
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                cards(entries, catalog, style: block.style)
            }
        case .settings:
            SettingsCard {
                navRow(title: "Настройки модели", value: nil, identifier: "picker.settings") { showSettings = true }
            }
        default:
            let usable = model.panelEntries(entries, in: block)
            let collapsed = block.collapsed != toggled.contains(block.id)
            if !usable.isEmpty || block.kind == .phone {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if !toggled.insert(block.id).inserted { toggled.remove(block.id) }
                    } label: {
                        HStack {
                            Text(block.title).lineLimit(1)
                            Spacer()
                            LineIcon(collapsed ? "chevron.right" : "chevron.down", size: IconSize.badge, weight: .semibold)
                        }
                        .font(.system(size: TextSize.note, weight: .medium)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 14).frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("picker.block.\(block.id)")
                    if !collapsed {
                        if !usable.isEmpty { cards(usable, catalog, style: block.style) }
                        if block.kind == .phone { SettingsCard { PhoneManageRow { showPhone = true } } }
                    }
                }
            }
        }
    }

    /// Модели телефона по умолчанию не ставятся: настройка общая с сайтом, а там их нет.
    @ViewBuilder private var defaultCard: some View {
        if !model.offline, !PhoneModelID.isPhone(model.activeModelID) {
            DefaultModelCard(chosen: model.isDefaultChoice, name: model.defaultChoiceName) {
                guard !model.isDefaultChoice else { return }
                Task { await model.makeDefault() }
            }
        }
    }

    private var shelfEditor: some View {
        let catalog = model.panelCatalog()
        // Свой список — целиком: недоступные сейчас модели в нём ждут, а не пропадают после «Готово».
        return ModelShelfEditor(groups: ModelGroup.chat(catalog.items), shown: model.chatShelf.picked ?? model.shelfModels(catalog),
                                own: model.chatShelf.picked != nil,
                                onLayout: {
                                    layoutNext = true
                                    showShelf = false
                                }) { model.saveShelf($0, agent: false) }
    }

    /// Второе быстрое нажатие не кладёт вторую такую же страницу.
    private func open(_ page: Page) {
        if path.last != page { path.append(page) }
    }

    /// Весь каталог по источникам: телефон, ПК, облачные сервисы.
    private var catalogPage: some View {
        let catalog = model.panelCatalog(query: catalogQuery)
        let groups = ModelGroup.chat(catalog.items)
        return VStack(spacing: 0) {
            // Уезжающая страница принимает второе нажатие, когда путь уже пуст.
            SheetBar(title: "Все модели", symbol: "chevron.left", label: "Назад", action: { if !path.isEmpty { path.removeLast() } })
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    searchField($catalogQuery).padding(.bottom, 6)
                    SettingsCard { PhoneManageRow { showPhone = true } }
                    if groups.isEmpty { Text("Модели не найдены").foregroundStyle(Theme.muted).padding(12) }
                    ForEach(groups) { group in
                        SectionLabel(group.title).padding(.top, 10)
                        cards(group.items.map { PanelEntry(modelID: $0.id) }, catalog)
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset).padding(.bottom, 24)
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear { catalogQuery = "" }
    }

    @ViewBuilder private func results(_ catalog: PanelCatalog) -> some View {
        if catalog.items.isEmpty {
            Text("Модели не найдены").foregroundStyle(Theme.muted).padding(12)
        } else {
            cards(catalog.items.map { PanelEntry(modelID: $0.id) }, catalog)
        }
    }

    private func searchField(_ text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            LineIcon("magnifyingglass", size: IconSize.action).foregroundStyle(Theme.subtle)
            TextField("Поиск моделей", text: text)
                .foregroundStyle(Theme.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: {
                    LineIcon("xmark.circle.fill", size: IconSize.action).foregroundStyle(Theme.muted).frame(width: 44, height: 44)
                }
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }

    private func navRow(title: String, value: String?, identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold)
                    .foregroundStyle(Theme.subtle)
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: RowMetrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier(identifier)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            if model.modelsLoading {
                ProgressView().tint(Theme.muted)
            } else {
                Text("Список моделей недоступен. Проверьте, что сервер моделей на компьютере запущен.")
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                Button("Повторить") {
                    Task { await model.refreshModels() }
                }
                .font(.system(size: TextSize.note, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(Theme.fill, in: Capsule())
                .buttonStyle(PressScaleStyle())
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }

    private func cards(_ entries: [PanelEntry], _ catalog: PanelCatalog, style: PanelBlock.Style = .list) -> some View {
        PanelModels(layout: layout, catalog: catalog, entries: entries, style: style, onPick: { entry in
            Haptics.selection()
            Task { await model.selectModel(entry.modelID, level: entry.level) }
            dismiss()
        }, onFavorite: { id in
            guard !savingFavorite else { return }
            savingFavorite = true
            Task {
                let preferences = ModelPickerPreferences(model.settings.shared["modelPicker"])
                _ = await model.saveShared(["modelPicker": preferences.togglingFavorite(id)])
                savingFavorite = false
            }
        })
    }
}

/// Отдельный вид: начало и конец загрузок не пересчитывают всё окно.
private struct PhoneManageRow: View {
    @Environment(AppModel.self) private var model
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: RowMetrics.iconGap) {
                RowIcon(symbol: "iphone")
                Text(model.phone.installed.isEmpty ? "Скачать модель на телефон" : "Модели на телефоне")
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                if model.phone.hasActiveDownloads {
                    ProgressView().controlSize(.small).tint(Theme.muted)
                }
                LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold)
                    .foregroundStyle(Theme.subtle)
            }
            .padding(.leading, RowMetrics.leading)
            .padding(.trailing, RowMetrics.trailing)
            .frame(minHeight: RowMetrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier("phone.manage")
    }
}

/// «По умолчанию»: открытая модель вместе с её уровнем рассуждений становится моделью новых сессий. Одна у чата и «Агента».
struct DefaultModelCard: View {
    let chosen: Bool
    /// Что стоит по умолчанию сейчас.
    let name: String?
    let action: () -> Void

    var body: some View {
        SettingsCard {
            Button {
                Haptics.selection()
                action()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chosen ? "По умолчанию" : "Сделать по умолчанию")
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.ink)
                        if let name {
                            Text(chosen ? name : "Сейчас " + name)
                                .font(.system(size: TextSize.caption))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 8)
                    if chosen { SelectedMark() }
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("model.default")
        }
    }
}

/// Части «скользящей отметки» в списке уровней рассуждений.
enum SlidingMark {
    static let check = "check"
    static let fill = "fill"
    /// Отскок, с которым подсветка и галочка переезжают на новую строку.
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.64)
    /// Сколько окно ждёт после нажатия, чтобы переезд было видно (наносекунды).
    static let hold: UInt64 = 320_000_000

    static var highlight: some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(Theme.fillActive)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
    }
}

/// Подпись над карточкой.
private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 20)
            .padding(.top, 6)
    }
}

/// «Рассуждения» выбранной модели — как «Усилия» в Claude: уровни списком с галочкой
/// или выключатель. Если активен пресет — правим только его временное значение в этой сессии.
private struct ReasoningPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var back
    let modelID: String
    /// Только что нажатый уровень: отметка уже на нём, назад вернёмся через `SlidingMark.hold`.
    @State private var picked: String?
    @Namespace private var mark

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Усилия", symbol: "chevron.left", label: "Назад", action: { back() })
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.panelChoice != nil {
                        SettingsCard {
                            Button("По настройкам модели") {
                                model.panelChoices[model.activeChatID ?? ""] = nil
                                back()
                            }
                            .padding(.horizontal, RowMetrics.plainLeading).frame(minHeight: RowMetrics.height)
                        }
                    }
                    SettingsCard {
                        switch reasoning {
                        case .levels(let levels)?:
                            let value = picked ?? model.panelLevel
                            ForEach(Array(levels.enumerated()), id: \.element.id) { index, level in
                                if index > 0 { CardDivider() }
                                levelRow(level, selected: level.value == value)
                            }
                        case .toggle?, nil:
                            ToggleRow(title: "Рассуждения",
                                      isOn: model.panelLevel == "on") { on in
                                Task { await model.setPanelLevel(on ? "on" : "off", modelID: modelID) }
                            }
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sheet.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var reasoning: ChatParameters.Reasoning? {
        PhoneModelID.isPhone(modelID) ? .toggle : model.settings.reasoning(modelID)
    }

    private func levelRow(_ level: Choice, selected: Bool) -> some View {
        Button {
            guard picked == nil else { return }
            guard !selected else { back(); return }
            Haptics.selection()
            withAnimation(SlidingMark.spring) { picked = level.value }
            Task { await model.setPanelLevel(level.value, modelID: modelID) }
            Task {
                try? await Task.sleep(nanoseconds: SlidingMark.hold)
                back()
            }
        } label: {
            HStack(spacing: 8) {
                Text(level.label)
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if selected {
                    SelectedMark()
                        .matchedGeometryEffect(id: SlidingMark.check, in: mark)
                }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 58)
            .background {
                if selected {
                    SlidingMark.highlight
                        .opacity(picked == nil ? 0 : 1)
                        .matchedGeometryEffect(id: SlidingMark.fill, in: mark)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
