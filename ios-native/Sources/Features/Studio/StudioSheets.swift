import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Окно студии снизу: чекпоинт, формат, настройки, LoRA, история, сведения об арте.
struct StudioPanelSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: StudioPanel
    let onOpenArt: (String) -> Void
    let onOpenWindow: (StudioWindow) -> Void

    private var detents: Set<PresentationDetent> {
        switch kind {
        case .model, .format, .recipeCreate, .recipeUpdate, .recipeRename: return [.medium, .large]
        default: return [.large]
        }
    }

    var body: some View {
        Group {
            switch kind {
            case .model: StudioModelPanel(done: { dismiss() })
            case .format: StudioFormatPanel(done: { dismiss() })
            case .settings: StudioSettingsPanel()
            case .translation: StudioTranslationPanel()
            case .loras: StudioLoraPanel()
            case .history: StudioHistoryPanel(onOpenArt: onOpenArt, done: { dismiss() })
            case .details: StudioDetailsPanel(onOpenArt: onOpenArt, onCompare: { onOpenWindow(.comparison) },
                                                   onUpscale: { onOpenWindow(.upscale($0)) }, done: { dismiss() })
            case .references: StudioReferencesPanel(done: { dismiss() })
            case .recipeCreate: recipe(.create)
            case .recipeUpdate: recipe(.update)
            case .recipeRename: recipe(.rename)
            }
        }
        .presentationDetents(detents)
        .presentationCornerRadius(Radius.sheet)
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.canvas)
    }

    private func recipe(_ mode: StudioRecipeEditor.Mode) -> some View {
        StudioRecipePanel(editor: StudioRecipeEditor(mode: mode, draft: model.studio.draft, recipe: model.studio.recipe))
    }
}

// MARK: - Чекпоинт

private struct StudioModelPanel: View {
    @Environment(AppModel.self) private var model
    let done: () -> Void

    var body: some View {
        let studio = model.studio
        let names = studio.config?.models.isEmpty == false ? studio.config!.models : [studio.draft.model]
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: "Чекпоинт", subtitle: studio.available ? nil : "ComfyUI не запущен — выбор недоступен",
                            busy: studio.switching)
                ForEach(StudioModels.groups(names)) { group in
                    SectionCaption(text: group.title)
                    SettingsCard {
                        ForEach(Array(group.models.enumerated()), id: \.element) { index, name in
                            if index > 0 { CardDivider() }
                            Button {
                                Task {
                                    await studio.switchModel(name)
                                    done()
                                }
                            } label: {
                                HStack {
                                    Text(StudioModels.name(name))
                                        .font(.system(size: TextSize.body))
                                        .foregroundStyle(Theme.ink)
                                    Spacer()
                                    if name == studio.draft.model {
                                        SelectedMark()
                                    }
                                }
                                .padding(.horizontal, RowMetrics.plainLeading)
                                .frame(minHeight: 52)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                            .disabled(!studio.available || studio.switching)
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
            }
            .padding(.bottom, 24)
        }
    }
}

// MARK: - Формат

private struct StudioFormatPanel: View {
    @Environment(AppModel.self) private var model
    let done: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            formats
                // Поля «Своего размера» стоят ниже края окна.
                .onChange(of: model.studio.draft.size) { _, size in
                    guard size == "custom" else { return }
                    DispatchQueue.main.async { withAnimation(Theme.appear) { proxy.scrollTo("custom", anchor: .bottom) } }
                }
        }
    }

    private var formats: some View {
        let studio = model.studio
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(title: "Формат изображения")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    if studio.klein, let first = studio.draft.references.first {
                        let size = StudioModels.referenceSize(first.width, first.height)
                        tile(name: "По референсу", detail: "\(size.0) × \(size.1)",
                             ratio: CGFloat(size.0) / CGFloat(size.1), active: studio.draft.size == "ref") {
                            studio.edit { $0.size = "ref" }
                            done()
                        }
                    }
                    ForEach(StudioFormat.all) { format in
                        tile(name: format.name, detail: "\(format.width) × \(format.height)",
                             ratio: CGFloat(format.width) / CGFloat(format.height),
                             active: studio.draft.size == format.value) {
                            studio.edit { $0.size = format.value }
                            done()
                        }
                    }
                    tile(name: "Свой размер", detail: "Ширина и высота", ratio: nil, active: studio.draft.size == "custom") {
                        studio.edit { $0.size = "custom" }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                if studio.draft.size == "custom" {
                    CustomSize()
                        .padding(.horizontal, RowMetrics.cardInset)
                    Button("Готово", action: done)
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.horizontal, RowMetrics.cardInset)
                        .id("custom")
                }
            }
            .padding(.bottom, 24)
        }
    }

    private func tile(name: String, detail: String, ratio: CGFloat?, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 8) {
                Group {
                    if let ratio {
                        RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous)
                            .strokeBorder(Theme.ink.opacity(0.7), lineWidth: 1.5)
                            .frame(width: ratio >= 1 ? 34 : 34 * ratio, height: ratio >= 1 ? 34 / ratio : 34)
                    } else {
                        LineIcon("slider.horizontal.3", size: IconSize.large)
                    }
                }
                .frame(height: 38)
                Text(name).font(.system(size: TextSize.note, weight: .semibold))
                Text(detail).font(.system(size: TextSize.caption).monospacedDigit()).foregroundStyle(Theme.muted)
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 120)
            .background(active ? Theme.accent.opacity(0.10) : Theme.card, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(active ? Theme.accent : Color.clear, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                if active { SelectedMark().padding(12) }
            }
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Ширина и высота своего размера.
private struct CustomSize: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let studio = model.studio
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                field("Ширина", text: Binding(get: { studio.draft.width }, set: { value in studio.edit { $0.width = value } }))
                field("Высота", text: Binding(get: { studio.draft.height }, set: { value in studio.edit { $0.height = value } }))
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(Theme.muted)
            TextField("1024", text: text)
                .keyboardType(.numberPad)
                .font(.system(size: TextSize.body).monospacedDigit())
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .accessibilityLabel(title)
        }
    }
}

// MARK: - Настройки генерации

private struct StudioSettingsPanel: View {
    @Environment(AppModel.self) private var model
    /// Пользователь сам открыл «Свои».
    @State private var custom = false
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var photo: PhotosPickerItem?

    private static let steps = ParameterSpec(key: "steps", label: "Шаги", min: 1, max: 80, step: 1)
    private static let cfg = ParameterSpec(key: "cfg", label: "CFG", min: 0, max: 20, step: 0.1)
    private static let denoise = ParameterSpec(key: "denoise", label: "Denoise", min: 0, max: 1, step: 0.01)

    var body: some View {
        let studio = model.studio
        let config = studio.config
        let klein = StudioModels.isKlein(studio.draft.model)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                Group {
                    notices
                    SettingsCard {
                        ChoiceRow(title: "Разрешение",
                                  choices: sizes(studio.draft),
                                  selected: studio.draft.size) { value in studio.edit { $0.size = value } }
                        if studio.draft.size == "custom" {
                            CardDivider()
                            CustomSize().padding(16)
                        }
                    }
                    if klein {
                        SettingsCard {
                            ToggleRow(title: "Расширять промпт", isOn: studio.upsamplerOn) { _ in studio.toggleUpsampler() }
                                .disabled(studio.upsamplerBlock != nil)
                            CardDivider()
                            ValueRow(title: "Референсы", value: String(studio.draft.references.count))
                            CardDivider()
                            ValueRow(title: "Рамки", value: String(studio.draft.boxes.count))
                        }
                        if let reason = studio.upsamplerBlock { SettingsNote(text: reason) }
                    }
                    SectionCaption(text: "Качество")
                    PresetPicker(custom: $custom)
                    if StudioModels.hasFastMode(studio.draft.model) {
                        SettingsCard {
                            ToggleRow(title: "Быстрый режим", isOn: studio.draft.fast) { on in studio.edit { $0.fast = on } }
                                .accessibilityIdentifier("studio.fast")
                        }
                    }
                    if showsCustom {
                        SettingsCard {
                            ParameterRow(spec: Self.steps, value: Double(studio.draft.steps)) { value in
                                // Число совпало с пресетом — ползунки не сворачиваются из-под пальца.
                                custom = true
                                studio.edit { $0.steps = Int(value.rounded()) }
                            }
                            CardDivider()
                            ParameterRow(spec: Self.cfg, value: studio.draft.cfg) { value in
                                studio.edit { $0.cfg = (value * 10).rounded() / 10 }
                            }
                            CardDivider()
                            ParameterRow(spec: Self.denoise, value: studio.draft.denoise) { value in
                                studio.edit { $0.denoise = (value * 100).rounded() / 100 }
                            }
                        }
                        .transition(.opacity)
                        SettingsCard {
                            ChoiceRow(title: "Семплер", choices: options(config?.samplers, current: studio.draft.sampler),
                                      selected: studio.draft.sampler) { value in studio.edit { $0.sampler = value } }
                            CardDivider()
                            ChoiceRow(title: "Scheduler", choices: options(config?.schedulers, current: studio.draft.scheduler),
                                      selected: studio.draft.scheduler) { value in studio.edit { $0.scheduler = value } }
                        }
                        .disabled(!studio.available)
                        .transition(.opacity)
                    }
                    SectionCaption(text: "Seed")
                    SeedCard()
                    SectionCaption(text: "Негативный промпт")
                    TextEditorCard(text: Binding(get: { studio.draft.negative },
                                                 set: { value in studio.edit { $0.negative = value } }),
                                   placeholder: "Негатив")
                    if let problem = studio.problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .animation(Theme.spring, value: showsCustom)
                .animation(Theme.appear, value: rows)
            }
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        // `.current` — файл как он лежит в «Фото»: перекодированный в JPEG арт теряет настройки.
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.png, .webP, .jpeg]) { result in
            if case .success(let url) = result { Task { await studio.importSettings(StudioFile(url: url)) } }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await studio.importSettings(StudioFile(photo: item)) }
        }
        .onAppear { studio.settingsOpen = true }
        .onDisappear {
            studio.settingsOpen = false
            studio.importNotice = nil
        }
    }

    /// Строки, которые появляются и уходят сами: соседние под ними съезжают плавно.
    private var rows: [String] {
        let studio = model.studio
        return [studio.draft.size == "custom" ? "size" : "", studio.klein ? "klein" : "", studio.upsamplerBlock ?? "",
                StudioModels.hasFastMode(studio.draft.model) ? "fast" : "",
                studio.problem ?? "", studio.importNotice?.text ?? "", studio.undo == nil ? "" : "undo", studio.seedLocked ? "seed" : ""]
    }

    /// Итог импорта и возврат прежних настроек: полоса «Вернуть» самой студии закрыта этим окном.
    @ViewBuilder
    private var notices: some View {
        if let notice = model.studio.importNotice { StudioImportCard(notice: notice) }
        if let undo = model.studio.undo, case .settings = undo {
            StudioUndoBar(undo: undo).padding(.horizontal, -16)
        }
    }

    private var header: some View {
        let studio = model.studio
        return SheetDismissBar(title: "Настройки генерации", subtitle: StudioModels.name(studio.draft.model)) {
            if studio.switching || studio.importing {
                ProgressView().controlSize(.small).tint(Theme.muted)
                    .frame(width: Theme.headerButton, height: Theme.headerButton)
            } else {
                Menu {
                    Button("Из «Фото»", icon: "photo") { choosingPhoto = true }
                    Button("Из файлов", icon: "folder") { choosingFile = true }
                } label: {
                    LineIcon("square.and.arrow.down", size: Theme.headerGlyph)
                        .foregroundStyle(Theme.ink.opacity(0.92))
                        .frame(width: Theme.headerButton, height: Theme.headerButton)
                        .glassChrome(Circle(), interactive: false)
                        .contentShape(Circle())
                }
                .menuOrder(.fixed)
                .disabled(!studio.canImport)
                .accessibilityLabel("Импортировать настройки из арта")
                .accessibilityIdentifier("studio.import")
            }
        }
    }

    /// Ползунки видны, когда выбраны «Свои» или черновик не совпадает ни с одним пресетом.
    private var showsCustom: Bool { custom || StudioPreset.match(model.studio.draft) == nil }

    /// «По референсу» — только у FLUX 3 Klein с выбранным референсом (или если размер уже такой).
    private func sizes(_ draft: StudioDraft) -> [Choice] {
        var list = StudioFormat.all.map { Choice($0.value, "\($0.name) · \($0.width) × \($0.height)") }
        list.append(Choice("custom", "Свой размер"))
        if draft.size == "ref" || (StudioModels.isKlein(draft.model) && !draft.references.isEmpty) {
            list.append(Choice("ref", "По референсу"))
        }
        return list
    }

    private func options(_ list: [String]?, current: String) -> [Choice] {
        let names = (list?.isEmpty == false ? list! : []) + (list?.contains(current) == true ? [] : [current])
        return names.map { Choice($0, $0) }
    }
}

/// Шапка окна студии со своей кнопкой справа; крестик закрывает окно.
struct SheetDismissBar<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetBar(title: title, subtitle: subtitle, symbol: "xmark", label: "Закрыть", action: { dismiss() }, trailing: trailing)
    }
}

/// Итог импорта: имя файла и то, что перенести не удалось.
private struct StudioImportCard: View {
    @Environment(AppModel.self) private var model
    let notice: StudioImportNotice

    var body: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(notice.text)
                        .font(.system(size: TextSize.body, weight: .medium))
                        .foregroundStyle(notice.failed ? Theme.danger : Theme.ink)
                    if !notice.name.isEmpty {
                        Text(notice.name).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    ForEach(Array(notice.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
                Spacer(minLength: 0)
                SmallIconButton(symbol: "xmark", label: "Закрыть сообщение об импорте") { model.studio.importNotice = nil }
                    .padding(.top, 4)
            }
            .padding(.leading, RowMetrics.plainLeading)
            .padding(.trailing, 8)
        }
    }
}

/// «Быстро / Баланс / Качество / Свои» вместо трёх ползунков сразу (16.11.2026). Пресет меняет только
/// число шагов; «Свои» раскрывает ползунки, семплер и scheduler.
private struct PresetPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var custom: Bool

    var body: some View {
        let studio = model.studio
        let presets = StudioPreset.list(for: studio.draft.model)
        let current = custom ? nil : StudioPreset.match(studio.draft)
        HStack(spacing: 6) {
            ForEach(presets) { preset in
                segment(preset.title, detail: "\(preset.steps) шагов", active: current?.id == preset.id) {
                    custom = false
                    studio.edit { $0.steps = preset.steps }
                }
            }
            segment("Свои", detail: current == nil ? "\(studio.draft.steps) шагов" : "ползунки", active: current == nil) {
                custom = true
            }
        }
        .padding(4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .animation(Theme.morph, value: current?.id)
        .accessibilityIdentifier("studio.presets")
    }

    private func segment(_ title: String, detail: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: TextSize.caption, weight: .medium))
                    .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.ink)
                Text(detail)
                    .font(.system(size: TextSize.micro))
                    .foregroundStyle(active ? Theme.buttonPrimaryText.opacity(0.75) : Theme.subtle)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(active ? Theme.buttonPrimary : Color.clear,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct SeedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let studio = model.studio
        let random = studio.draft.seed == "-1"
        SettingsCard {
            ToggleRow(title: "Случайный", isOn: random) { on in
                studio.edit { $0.seed = on ? "-1" : String(Int.random(in: 0...4_294_967_295)) }
            }
            if !random {
                CardDivider()
                TextField("Seed", text: Binding(get: { studio.draft.seed },
                                                set: { value in studio.edit { $0.seed = value.replacingOccurrences(of: "−", with: "-") } }))
                    .keyboardType(.numberPad)
                    .font(.system(size: TextSize.body).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, RowMetrics.plainLeading)
                    .frame(minHeight: 52)
                    .accessibilityLabel("Seed")
            }
        }
    }
}

/// Многострочное поле на подложке.
struct TextEditorCard: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .foregroundStyle(Theme.subtle)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .foregroundStyle(Theme.ink)
                .frame(minHeight: 110, maxHeight: 220)
        }
        .font(.system(size: TextSize.reading))
        .padding(8)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
    }
}

// MARK: - LoRA

private struct StudioLoraPanel: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var notice: String?
    @State private var favorites = false
    @State private var editing: LoraEntry?

    var body: some View {
        let studio = model.studio
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: "LoRA", subtitle: "Выбрано \(studio.draft.loras.count) из 8", busy: studio.lorasLoading)
                Group {
                    if !studio.draft.loras.isEmpty {
                        SettingsCard {
                            ForEach(Array(studio.draft.loras.enumerated()), id: \.element.name) { index, lora in
                                if index > 0 { CardDivider() }
                                LoraStrengthRow(lora: lora, remove: { studio.toggleLora(lora.name) }) { changed in
                                    studio.edit { draft in
                                        guard let place = draft.loras.firstIndex(where: { $0.name == lora.name }) else { return }
                                        draft.loras[place] = changed
                                    }
                                }
                            }
                        }
                    }
                    StudioLoraSets(notice: $notice)
                    if let notice { SettingsNote(text: notice, symbol: "exclamationmark.triangle") }
                    HStack(spacing: 8) {
                        LineIcon("magnifyingglass", size: IconSize.action).foregroundStyle(Theme.muted)
                        TextField("Найти LoRA", text: $query)
                            .foregroundStyle(Theme.ink)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button {
                            Task { await studio.loadLoras() }
                        } label: {
                            LineIcon("arrow.clockwise", size: IconSize.action)
                                .foregroundStyle(Theme.muted)
                                .frame(width: 40, height: 40)
                                .hitPadding(2)
                        }
                        .accessibilityLabel("Обновить список LoRA")
                        Button {
                            Haptics.tap()
                            favorites.toggle()
                        } label: {
                            IconSwap(favorites ? "star.fill" : "star", size: IconSize.action)
                                .foregroundStyle(favorites ? Theme.ink : Theme.muted)
                                .frame(width: 40, height: 40)
                                .hitPadding(2)
                        }
                        .accessibilityLabel("Только избранные LoRA")
                    }
                    .font(.system(size: TextSize.body))
                    .padding(.leading, 14)
                    .frame(height: 48)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    catalog
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .animation(Theme.appear, value: studio.draft.loras.map(\.name))
                .animation(Theme.appear, value: studio.loraSets.count)
                .animation(Theme.appear, value: notice)
            }
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        // Карточки и наборы меняют и на сайте.
        .task { await studio.loadLoras() }
        .sheet(item: $editing) { entry in
            StudioLoraCard(note: studio.note(entry.name))
                .environment(model)
        }
    }

    @ViewBuilder
    private var catalog: some View {
        let studio = model.studio
        let rows = studio.catalog.filter { entry in
            (!favorites || entry.favorite)
                && (query.isEmpty || "\(entry.title) \(entry.name) \(entry.description)".localizedCaseInsensitiveContains(query))
        }
        if let error = studio.lorasError {
            SettingsNote(text: error, symbol: "exclamationmark.triangle")
        } else if rows.isEmpty, !studio.lorasLoading {
            SettingsNote(text: query.isEmpty && !favorites ? "В ComfyUI нет LoRA." : "LoRA не найдена.")
        }
        if !rows.isEmpty {
            SettingsCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { CardDivider() }
                    LoraCatalogRow(entry: entry) { editing = entry }
                }
            }
        }
    }
}

/// Свои наборы для движка текущего чекпоинта: сохранить выбранное, применить, удалить.
private struct StudioLoraSets: View {
    @Environment(AppModel.self) private var model
    @Binding var notice: String?
    @State private var name = ""
    @State private var deleting: LoraSet?

    var body: some View {
        let studio = model.studio
        let sets = studio.loraSets.filter { $0.architecture == StudioModels.engine(studio.draft.model) }
        let canSave = !studio.draft.loras.isEmpty
        if canSave || !sets.isEmpty {
            SectionCaption(text: "Наборы")
            SettingsCard {
                if canSave { saveRow }
                ForEach(Array(sets.enumerated()), id: \.element.id) { index, set in
                    if index > 0 || canSave { CardDivider() }
                    row(set)
                }
            }
            .confirmationDialog("Удалить набор «\(deleting?.name ?? "")»?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Удалить набор", role: .destructive) {
                    if let set = deleting { run { try await studio.deleteLoraSet(set) } }
                    deleting = nil
                }
                Button("Отмена", role: .cancel) { deleting = nil }
            }
        }
    }

    private var saveRow: some View {
        let studio = model.studio
        return HStack(spacing: 8) {
            TextField("Название набора", text: Binding(get: { name }, set: { name = StudioText.clip($0, StudioModel.setNameLimit) }))
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.ink)
                .submitLabel(.done)
            Button("Сохранить · \(studio.draft.loras.count)") {
                Haptics.tap()
                Keyboard.hide()
                run {
                    try await studio.saveLoraSet(name: name)
                    name = ""
                }
            }
            .buttonStyle(PillButtonStyle(fill: Theme.fill))
            .disabled(studio.libraryBusy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, RowMetrics.plainLeading)
        .padding(.trailing, 8)
        .frame(minHeight: RowMetrics.height)
    }

    private func row(_ set: LoraSet) -> some View {
        let studio = model.studio
        return HStack(spacing: 0) {
            Button {
                notice = studio.applySet(set) ? nil : "Некоторых LoRA из набора нет в ComfyUI."
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(set.name).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(detail(set)).font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                deleting = set
            } label: {
                LineIcon("trash", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(studio.libraryBusy)
            .accessibilityLabel("Удалить набор \(set.name)")
        }
        .padding(.leading, RowMetrics.plainLeading)
        .padding(.trailing, 4)
        .frame(minHeight: RowMetrics.height)
    }

    private func detail(_ set: LoraSet) -> String {
        set.loras.map { lora in
            String(format: "%@ %.2f / CLIP %.2f", StudioModels.loraName(lora.name), lora.strength, lora.clip)
        }.joined(separator: " · ")
    }

    private func run(_ work: @escaping () async throws -> Void) {
        notice = nil
        Task {
            do {
                try await work()
                Haptics.success()
            } catch {
                Haptics.error()
                notice = (error as? APIError)?.message ?? "Не удалось изменить набор."
            }
        }
    }
}

/// Карточка LoRA: превью, описание, слова активации и избранное.
private struct StudioLoraCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var note: LoraNote
    @State private var failure: String?
    @State private var picked: PhotosPickerItem?
    @State private var choosing = false
    @State private var preparing = false
    private let original: LoraNote

    init(note: LoraNote) {
        original = note
        _note = State(initialValue: note)
    }

    var body: some View {
        let busy = model.studio.libraryBusy || preparing
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: "Карточка LoRA", subtitle: StudioModels.loraName(note.name), busy: busy)
                Group {
                    preview
                    SectionCaption(text: "Описание")
                    TextEditorCard(text: Binding(get: { note.description },
                                                 set: { note.description = StudioText.clip($0, StudioModel.loraTextLimit) }),
                                   placeholder: "Описание")
                    SectionCaption(text: "Слова активации")
                    TextEditorCard(text: Binding(get: { note.triggers },
                                                 set: { note.triggers = StudioText.clip($0, StudioModel.triggersLimit) }),
                                   placeholder: "Слова активации")
                    SettingsCard {
                        ToggleRow(title: "Избранное", isOn: note.favorite) { note.favorite = $0 }
                    }
                    if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
                    Button("Сохранить") { save() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy || note == original)
                }
                .padding(.horizontal, RowMetrics.cardInset)
            }
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.canvas)
        .interactiveDismissDisabled(note != original)
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await setPreview(item) }
        }
    }

    private var preview: some View {
        VStack(spacing: 12) {
            if let image = AvatarCache.image(note.preview) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
                    .transition(.opacity)
            }
            HStack(spacing: 10) {
                Button(note.preview.isEmpty ? "Выбрать превью" : "Изменить превью") { choosing = true }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityIdentifier("studio.lora.preview")
                if !note.preview.isEmpty {
                    Button("Удалить") { note.preview = "" }
                        .buttonStyle(PillButtonStyle())
                }
            }
            .disabled(preparing)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .animation(Theme.appear, value: note.preview.isEmpty)
    }

    /// До 512 px, JPEG, как `LoraLibrary.tsx`: сервер принимает строку до миллиона знаков.
    private func setPreview(_ item: PhotosPickerItem) async {
        failure = nil
        preparing = true
        defer { preparing = false }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            failure = "Не удалось загрузить фото."
            return
        }
        let encoded = await Task.detached(priority: .userInitiated) { () -> String? in
            guard let image = ImageStore.downsample(data, maxPixel: 512), let jpeg = image.jpegData(compressionQuality: 0.86) else { return nil }
            return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        }.value
        if let encoded { note.preview = encoded } else { failure = "Не удалось подготовить превью. Выберите другое изображение." }
    }

    private func save() {
        Keyboard.hide()
        failure = nil
        Task {
            do {
                try await model.studio.saveLoraNote(note)
                Haptics.success()
                dismiss()
            } catch {
                Haptics.error()
                failure = (error as? APIError)?.message ?? "Не удалось сохранить карточку."
            }
        }
    }
}

/// Миниатюра карточки: строка с картинкой разбирается вне главного потока.
private struct LoraPreview: View {
    private static let side: CGFloat = 44
    let source: String
    @State private var image: UIImage?

    var body: some View {
        let key = AvatarCache.key(source, side: Self.side)
        Theme.fill
            .overlay { if let image = image ?? AvatarCache.ready(key) { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .task(id: key) {
                guard let key else { return image = nil }
                image = await AvatarCache.load(source, key: key, side: Self.side)
            }
    }
}

private struct LoraCatalogRow: View {
    @Environment(AppModel.self) private var model
    let entry: LoraEntry
    let onEdit: () -> Void

    var body: some View {
        let studio = model.studio
        let selected = studio.draft.loras.contains { $0.name == entry.name }
        HStack(spacing: 4) {
            Button {
                studio.toggleLora(entry.name)
            } label: {
                HStack(spacing: 12) {
                    IconSwap(selected ? "checkmark.circle.fill" : "plus.circle", size: IconSize.row)
                        .foregroundStyle(selected ? Theme.ink : Theme.muted)
                    if let source = studio.loraNotes[entry.name]?.preview, !source.isEmpty { LoraPreview(source: source) }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(entry.title).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink).lineLimit(1)
                            if entry.favorite {
                                LineIcon("star.fill", size: IconSize.badge).foregroundStyle(Theme.muted)
                            }
                        }
                        if !entry.description.isEmpty {
                            Text(entry.description).font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!selected && studio.draft.loras.count >= 8)
            .accessibilityLabel("\(selected ? "Убрать" : "Добавить") LoRA \(entry.title)")
            if !entry.triggers.isEmpty {
                Button {
                    Haptics.tap()
                    studio.addTriggers(entry.triggers)
                } label: {
                    LineIcon("text.badge.plus", size: IconSize.action)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 40, height: 40)
                        .hitPadding(2)
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel("Добавить слова активации \(entry.title) в промпт")
            }
            Menu {
                Button(entry.favorite ? "Убрать из избранного" : "В избранное", icon: entry.favorite ? "star.slash" : "star") {
                    Task { await studio.toggleLoraFavorite(entry.name) }
                }
                Button("Настроить карточку", icon: "pencil", action: onEdit)
            } label: {
                LineIcon("ellipsis", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 40, height: 40)
                    .hitPadding(2)
            }
            .disabled(studio.libraryBusy || !studio.libraryReady)
            .accessibilityLabel("Действия с LoRA \(entry.title)")
        }
        .padding(.leading, RowMetrics.plainLeading)
        // Значок «…» стоит в середине рамки 40 pt: его край — на том же отступе, что у прочих строк.
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }
}

/// Сила выбранной LoRA для модели и для CLIP.
struct LoraStrengthRow: View {
    let lora: StudioLora
    let remove: () -> Void
    let change: (StudioLora) -> Void
    @State private var strength: Double = 1
    @State private var clip: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(StudioModels.loraName(lora.name))
                    .font(.system(size: TextSize.body, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer()
                Button(action: remove) {
                    LineIcon("xmark", size: IconSize.inline, weight: .semibold)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 36, height: 36)
                        .hitPadding(4)
                }
                .accessibilityLabel("Убрать LoRA \(StudioModels.loraName(lora.name))")
            }
            slider("Модель", value: $strength) { value in
                change(StudioLora(name: lora.name, strength: value, strengthClip: lora.clip))
            }
            slider("CLIP", value: $clip) { value in
                change(StudioLora(name: lora.name, strength: lora.strength, strengthClip: value))
            }
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 10)
        .onAppear { sync() }
        .onChange(of: lora) { _, _ in sync() }
    }

    private func sync() {
        strength = lora.strength
        clip = lora.clip
    }

    private func slider(_ title: String, value: Binding<Double>, commit: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted).frame(width: 58, alignment: .leading)
            Slider(value: value, in: 0...2, step: 0.05, onEditingChanged: { editing in
                if !editing { commit((value.wrappedValue * 100).rounded() / 100) }
            })
            .tint(Theme.buttonPrimary)
            .accessibilityLabel("\(title) LoRA \(StudioModels.loraName(lora.name))")
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(2))))
                .font(.system(size: TextSize.caption).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

// MARK: - История

// MARK: - Об арте

private struct StudioDetailsPanel: View {
    @Environment(AppModel.self) private var model
    let onOpenArt: (String) -> Void
    let onCompare: () -> Void
    let onUpscale: (StudioJob) -> Void
    let done: () -> Void
    @State private var copied = false
    /// Арт, о котором окно: готовый новый встаёт на сцену, но не сюда — «Удалить арт» относится к тому, что открыли.
    @State private var opened: StudioJob?

    var body: some View {
        let studio = model.studio
        ScrollView {
            if let job = opened ?? studio.selected {
                VStack(alignment: .leading, spacing: 12) {
                    SheetHeader(title: "Об этом арте", subtitle: job.model.isEmpty ? nil : StudioModels.name(job.model))
                    Group {
                        SettingsCard {
                            ValueRow(title: "Размер", value: "\(job.width) × \(job.height)")
                            if let steps = job.steps {
                                CardDivider()
                                ValueRow(title: "Шаги", value: String(steps))
                            }
                            if job.fast {
                                CardDivider()
                                ValueRow(title: "Режим", value: "Быстрый")
                            }
                            if let cfg = job.cfg {
                                CardDivider()
                                ValueRow(title: "CFG", value: cfg.formatted(.number.precision(.fractionLength(0...1))))
                            }
                            if let seed = job.seed {
                                CardDivider()
                                Button {
                                    UIPasteboard.general.string = String(seed)
                                    Haptics.success()
                                    copied = true
                                } label: {
                                    HStack {
                                        Text("Seed").foregroundStyle(Theme.ink)
                                        Spacer()
                                        Text(String(seed)).foregroundStyle(Theme.muted).monospacedDigit()
                                        IconSwap(copied ? "checkmark" : "doc.on.doc", size: IconSize.inline)
                                            .foregroundStyle(Theme.muted)
                                    }
                                    .font(.system(size: RowMetrics.text))
                                    .padding(.horizontal, RowMetrics.plainLeading)
                                    .frame(minHeight: RowMetrics.height)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RowPressStyle())
                                .accessibilityLabel(copied ? "Seed скопирован" : "Скопировать seed \(seed)")
                            }
                            if let loras = job.loras, !loras.isEmpty {
                                CardDivider()
                                ValueRow(title: "LoRA", value: loras.map { StudioModels.loraName($0.name) }.joined(separator: ", "))
                            }
                            if !job.references.isEmpty {
                                CardDivider()
                                ValueRow(title: "Референсы", value: String(job.references.count))
                            }
                            if !job.boxes.isEmpty {
                                CardDivider()
                                ValueRow(title: "Рамки", value: String(job.boxes.count))
                            }
                        }
                        SectionCaption(text: "Промпт")
                        Text(job.prompt)
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
                        WideButton(title: "На весь экран", symbol: "arrow.up.left.and.arrow.down.right") {
                            onOpenArt(job.id)
                        }
                        if job.isDone {
                            WideButton(title: "Увеличить арт", symbol: "plus.circle") { onUpscale(job) }
                        }
                        if studio.sceneJobs.count > 1 {
                            WideButton(title: "Сравнить арты", symbol: "rectangle.split.2x1", action: onCompare)
                        }
                        if studio.klein {
                            WideButton(title: "В референс", symbol: "photo.badge.plus") {
                                studio.addReference(job)
                                done()
                            }
                            .disabled(!studio.canReuse)
                        }
                        WideButton(title: "Повторить настройки", symbol: "repeat") {
                            studio.reuse(job)
                            done()
                        }
                        .disabled(!studio.canReuse)
                        Button(role: .destructive) {
                            Task {
                                await studio.delete(job)
                                done()
                            }
                        } label: {
                            Label("Удалить арт", line: "trash", size: IconSize.row)
                                .font(.system(size: TextSize.body, weight: .medium))
                                .foregroundStyle(Theme.danger)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .disabled(studio.deleting)
                    }
                    .padding(.horizontal, RowMetrics.cardInset)
                }
                .padding(.bottom, 32)
            } else {
                SheetHeader(title: "Об этом арте")
                SettingsNote(text: "Арт не выбран.").padding(.horizontal, 16)
            }
        }
        .onAppear { if opened == nil { opened = studio.selected } }
    }
}
