import Photos
import SwiftUI

/// Меню «+» у поля ввода, как «Добавление в сессию» в приложении Claude: лента последних фото,
/// карточка «Камера» и «Добавить файлы», затем поиск, базы знаний и переключатели ответа.
/// Поиск и базы знаний — для сессии, память — для модели. Рассуждения учитывают пресет панели.
struct ComposerToolsSheet: View {
    enum Source {
        case camera, photo, file, settings
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onPick: (Source) -> Void
    @State private var knowledge = false
    /// Отмеченные в ленте снимки, по порядку нажатия; в капсулу — по «Добавить».
    @State private var chosen: [PHAsset] = []

    var body: some View {
        let id = model.activeModelID
        let onPhone = PhoneModelID.isPhone(id)
        let detents: Set<PresentationDetent> = onPhone ? [.height(600), .large] : [.fraction(0.72), .large]

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PhotoStrip(enabled: true, chosen: $chosen,
                               onLibrary: { pick(.photo) })
                    // Первая группа, как у Claude: «Камера» и «Добавить файлы» одной карточкой.
                    SettingsCard {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) || model.preview != nil {
                            ToolRow(title: "Камера", symbol: "camera") { pick(.camera) }
                                .accessibilityIdentifier("tools.camera")
                            CardDivider(inset: RowMetrics.textInset)
                        }
                        ToolRow(title: "Добавить файлы", symbol: "doc.badge.plus") { pick(.file) }
                            .accessibilityIdentifier("tools.file")
                        CardDivider(inset: RowMetrics.textInset)
                        ToolRow(title: "Настройки модели", symbol: "slider.horizontal.3") { pick(.settings) }
                            .accessibilityIdentifier("chat.parameters")
                    }
                    if onPhone {
                        SettingsCard {
                            searchRow
                            CardDivider(inset: RowMetrics.textInset)
                            knowledgeRow
                        }
                        PhoneReasoning(modelID: id)
                        SettingsCard { memoryRow(id) }
                    } else {
                        SettingsCard {
                            searchRow
                            CardDivider(inset: RowMetrics.textInset)
                            knowledgeRow
                        }
                        SettingsCard {
                            if let reasoning = model.settings.reasoning(id) {
                                ReasoningRow(modelID: id, reasoning: reasoning)
                                CardDivider(inset: RowMetrics.textInset)
                            }
                            memoryRow(id)
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Theme.sheet)
            .sheetTopBar { header }
            .safeAreaInset(edge: .bottom, spacing: 0) { confirmBar }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: chosen.isEmpty)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $knowledge) {
                KnowledgeChoice()
            }
        }
        .accessibilityIdentifier("tools.sheet")
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .settingsNotice()
    }

    private func memoryRow(_ id: String) -> some View {
        ToggleRow(title: "Память", symbol: "brain", isOn: model.memoryEnabled(id)) { value in
            Task { await model.setModelValue("memoryEnabled", value, model: id) }
        }
    }

    private var header: some View {
        SheetBar(title: "Добавление в сессию", symbol: "xmark", label: "Закрыть", action: { dismiss() }) {
            Button("Фото") { pick(.photo) }
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("tools.photo")
        }
    }

    /// Подтверждение снизу окна, пока в ленте отмечены снимки: «Добавить N фото».
    @ViewBuilder
    private var confirmBar: some View {
        if !chosen.isEmpty {
            HStack(spacing: 12) {
                Button {
                    Haptics.tap()
                    chosen = []
                } label: {
                    Text("Сбросить")
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.muted)
                        .frame(minWidth: 44, minHeight: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                Button(action: confirmPhotos) {
                    Text("Добавить \(chosen.count) фото")
                        .font(.system(size: TextSize.body, weight: .semibold))
                        .foregroundStyle(Theme.buttonPrimaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Theme.buttonPrimary, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("tools.addPhotos")
            }
            .padding(.horizontal, RowMetrics.cardInset + 4)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(Theme.sheet)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// «Добавить»: отмеченные снимки уходят в капсулу, меню закрывается.
    private func confirmPhotos() {
        let assets = chosen
        Haptics.tap()
        Task { await model.addLibraryPhotos(assets) }
        dismiss()
    }

    private func pick(_ source: Source) {
        Haptics.tap()
        onPick(source)
        dismiss()
    }

    /// «Веб-поиск» — значение справа, выбор из меню.
    private var searchRow: some View {
        let current = ChatParameters.searchModes.first { $0.value == model.activeSearchMode }?.label ?? "Авто"
        return Menu {
            Picker("Веб-поиск", selection: Binding(get: { model.activeSearchMode }, set: { value in
                Haptics.tap()
                Task { await model.setSearchMode(value) }
            })) {
                ForEach(ChatParameters.searchModes) { choice in
                    Text(choice.label).tag(choice.value)
                }
            }
        } label: {
            ToolRowLabel(title: "Веб-поиск", symbol: "globe", value: current, chevron: "chevron.up.chevron.down")
        }
        .accessibilityIdentifier("tools.search")
    }

    private var knowledgeRow: some View {
        let selection = model.activeKnowledge
        let value = selection.enabled && !selection.collections.isEmpty
            ? Plural.knowledge(selection.collections.count, .library) : "Выкл"
        return Button {
            Haptics.tap()
            knowledge = true
        } label: {
            ToolRowLabel(title: "Базы знаний", symbol: "books.vertical", value: value)
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier("tools.knowledge")
    }
}

/// Строка меню: значок, название, справа значение и стрелка.
struct ToolRowLabel: View {
    let title: String
    let symbol: String
    var value: String?
    var chevron: String? = "chevron.right"
    var enabled = true
    /// Высота строки: в меню «+» у Claude ~54 pt, в настройках ~52.
    var height: CGFloat = RowMetrics.toolHeight

    var body: some View {
        HStack(spacing: RowMetrics.iconGap) {
            RowIcon(symbol: symbol, enabled: enabled)
            Text(title)
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(enabled ? Theme.ink : Theme.subtle)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if let value {
                    Text(value)
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                if let chevron {
                    LineIcon(chevron, size: chevron == "chevron.right" ? RowMetrics.chevron : IconSize.badge, weight: .semibold)
                        .foregroundStyle(Theme.subtle)
                }
            }
        }
        .padding(.leading, RowMetrics.leading)
        .padding(.trailing, RowMetrics.trailing)
        .frame(minHeight: height)
        .contentShape(Rectangle())
    }
}

/// Строка-действие без значения справа.
struct ToolRow: View {
    let title: String
    let symbol: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ToolRowLabel(title: title, symbol: symbol, chevron: nil, enabled: enabled)
        }
        .buttonStyle(RowPressStyle())
        .disabled(!enabled)
    }
}

/// Лента последних снимков из «Фото»: нажатие отмечает снимок номером по порядку (повторное —
/// снимает отметку), в капсулу отмеченные уходят по «Добавить N фото» внизу окна
/// (просьба пользователя 18.11.2026: раньше снимок прикреплялся сразу). Без доступа к «Фото» — плитка системного выбора.
private struct PhotoStrip: View {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    @Binding var chosen: [PHAsset]
    let onLibrary: () -> Void
    @State private var assets: [PHAsset] = []
    /// Готовые картинки режима снимков.
    @State private var thumbs: [String: UIImage] = [:]
    @State private var allowed = true
    /// Снимки уже выбраны из «Фото»: до этого вместо них стоят пустые плитки.
    @State private var loaded = false

    /// Плитки ленты, как у Claude: ~102×105 pt почти без зазора (3 pt), скруглены только края ленты.
    fileprivate static let width: CGFloat = 102
    fileprivate static let height: CGFloat = 105

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 3) {
                if !allowed || (loaded && assets.isEmpty && thumbs.isEmpty) {
                    tile("Фото", symbol: "photo.on.rectangle", action: onLibrary)
                } else if !loaded {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous)
                            .fill(Theme.card)
                            .frame(width: Self.width, height: Self.height)
                    }
                }
                if model.preview != nil {
                    ForEach(Array(thumbs.keys.sorted()), id: \.self) { key in
                        StripTile(image: thumbs[key], number: nil) {}
                    }
                } else {
                    ForEach(assets, id: \.localIdentifier) { asset in
                        let number = chosen.firstIndex { $0.localIdentifier == asset.localIdentifier }.map { $0 + 1 }
                        StripPhoto(asset: asset, number: number) { toggle(asset) }
                    }
                }
            }
            .frame(height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .padding(.horizontal, RowMetrics.cardInset)
        }
        .padding(.horizontal, -RowMetrics.cardInset)
        .modifier(DrawerFreeZone())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .task { await fetch() }
        .accessibilityIdentifier("tools.strip")
    }

    private func tile(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                LineIcon(symbol, size: IconSize.row)
                Text(title)
                    .font(.system(size: TextSize.caption))
            }
            .foregroundStyle(Theme.ink)
            .frame(width: Self.width, height: Self.height)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }

    /// Отметить снимок или снять отметку (номера остальных сдвигаются).
    private func toggle(_ asset: PHAsset) {
        Haptics.selection()
        if let index = chosen.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
            chosen.remove(at: index)
        } else {
            chosen.append(asset)
        }
    }

    private func fetch() async {
        if model.preview != nil {
            thumbs = PreviewScene.stripThumbs
            loaded = true
            return
        }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        allowed = status == .authorized || status == .limited
        guard allowed else { return }
        assets = await Task.detached(priority: .userInitiated) { Self.latest() }.value
        loaded = true
    }

    /// Запрос к базе «Фото» синхронный: на главном потоке он приходился на выезд окна.
    nonisolated private static func latest() -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 24
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var list: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in list.append(asset) }
        return list
    }
}

/// Снимок из «Фото» в ленте. Картинку держит сам: с приходом каждой не перестраивается вся лента.
private struct StripPhoto: View {
    let asset: PHAsset
    let number: Int?
    let action: () -> Void
    @State private var image: UIImage?
    private static let manager = PHCachingImageManager()

    var body: some View {
        StripTile(image: image, number: number, action: action)
            .task(id: asset.localIdentifier) { load() }
    }

    private func load() {
        guard image == nil else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: PhotoStrip.width * 3, height: PhotoStrip.height * 3)
        Self.manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { picture, _ in
            guard let picture else { return }
            DispatchQueue.main.async { image = picture }
        }
    }
}

/// Плитка снимка: справа сверху пустой кружок, у отмеченной — номер на синем; отмеченная чуть притемнена.
private struct StripTile: View {
    let image: UIImage?
    let number: Int?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Theme.card
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: image == nil)
                .frame(width: PhotoStrip.width, height: PhotoStrip.height)
                .overlay(Color.black.opacity(number == nil ? 0 : 0.22))
                .clipShape(RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous))
                ZStack {
                    if let number {
                        Circle().fill(Theme.accent)
                        Text("\(number)")
                            .font(.system(size: TextSize.caption, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Circle().fill(Color.black.opacity(0.18))
                    }
                    Circle().strokeBorder(.white, lineWidth: 1.5)
                }
                .frame(width: 24, height: 24)
                .padding(7)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: number)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(number == nil ? "Отметить фото" : "Фото \(number ?? 0), снять отметку")
    }
}

/// Рассуждения модели ПК: выключатель или уровень.
private struct ReasoningRow: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    let reasoning: ChatParameters.Reasoning

    var body: some View {
        switch reasoning {
        case .toggle:
            ToggleRow(title: "Рассуждения", symbol: "lightbulb",
                      isOn: model.panelLevel == "on") { value in
                Task { await model.setPanelLevel(value ? "on" : "off", modelID: modelID) }
            }
        case .levels(let levels):
            ChoiceRow(title: "Рассуждения", symbol: "lightbulb", choices: levels,
                      selected: model.panelLevel) { value in
                Task { await model.setPanelLevel(value, modelID: modelID) }
            }
        }
    }
}

/// Рассуждения модели телефона — если её шаблон умеет их выключать.
private struct PhoneReasoning: View {
    @Environment(AppModel.self) private var model
    let modelID: String

    var body: some View {
        let file = PhoneModelID.file(of: modelID)
        let kind = model.phone.infos[file]?.thinking
        SettingsCard {
            if kind?.canToggle == true {
                ToggleRow(title: "Рассуждения", symbol: "lightbulb",
                          isOn: model.panelLevel == "on") { value in
                    Task { await model.setPanelLevel(value ? "on" : "off", modelID: modelID) }
                }
            } else {
                Text(kind == .always ? "Эта модель рассуждает всегда." : (kind == nil ? "Читаю сведения о модели…" : "Эта модель не умеет рассуждать перед ответом."))
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.muted)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await model.phone.loadInfo(file) }
    }
}

/// Экран «Базы знаний» внутри меню «+».
private struct KnowledgeChoice: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Базы знаний", symbol: "chevron.left", label: "Назад", action: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    KnowledgePicker()
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.sheet)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Базы знаний чата — как `KnowledgePicker` в `KnowledgeSettings.tsx`.
struct KnowledgePicker: View {
    @Environment(AppModel.self) private var model
    @State private var loaded = false
    @State private var manage = false

    var body: some View {
        let selection = model.activeKnowledge
        let libraries = model.knowledgeLibraries

        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                ToggleRow(title: "Использовать базу знаний",
                          isOn: selection.enabled) { value in
                    var next = selection
                    next.enabled = value
                    save(next)
                }
                if selection.enabled {
                    choices(selection, libraries: libraries).transition(.opacity)
                }
            }
            if selection.enabled {
                notes(selection, libraries: libraries).transition(.opacity)
            }
            WideButton(title: "Управлять базами", symbol: "books.vertical") { manage = true }
                .task(id: model.knowledgeRevision) {
                    loaded = await model.loadLibraries() || loaded
                }
                .sheet(isPresented: $manage) { KnowledgeSheet() }
        }
        .animation(Theme.appear, value: selection.enabled)
    }

    @ViewBuilder
    private func choices(_ selection: KnowledgeSelection, libraries: [KnowledgeLibrary]) -> some View {
        ForEach(libraries) { library in
            CardDivider()
            let chosen = selection.collections.contains(library.id)
            Button {
                Haptics.tap()
                var next = selection
                if chosen {
                    next.collections.removeAll { $0 == library.id }
                } else {
                    next.collections.append(library.id)
                }
                save(next)
            } label: {
                HStack(spacing: 12) {
                    LineIcon(chosen ? "checkmark.circle.fill" : "circle", size: IconSize.large)
                        .foregroundStyle(chosen ? Theme.buttonPrimary : Theme.subtle)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(library.name)
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text(Plural.knowledge(library.documents, .document))
                            .font(.system(size: TextSize.caption))
                            .foregroundStyle(Theme.subtle)
                    }
                    Spacer()
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
        CardDivider()
        ToggleRow(title: "Отвечать только по базе",
                  isOn: selection.strict) { value in
            var next = selection
            next.strict = value
            save(next)
        }
    }

    @ViewBuilder
    private func notes(_ selection: KnowledgeSelection, libraries: [KnowledgeLibrary]) -> some View {
        let missing = selection.collections.filter { id in !libraries.contains { $0.id == id } }
        if loaded && libraries.isEmpty {
            SettingsNote(text: "Баз пока нет.")
        } else if selection.collections.isEmpty {
            SettingsNote(text: "Выберите хотя бы одну базу.", symbol: "exclamationmark.circle")
        }
        if loaded && !missing.isEmpty {
            Button {
                var next = selection
                next.collections.removeAll { missing.contains($0) }
                save(next)
            } label: {
                SettingsNote(text: "Одна из выбранных баз недоступна. Убрать из выбора",
                             symbol: "exclamationmark.triangle")
            }
            .buttonStyle(.plain)
        }
    }

    private func save(_ selection: KnowledgeSelection) {
        Task { await model.saveKnowledge(selection) }
    }
}
