import SwiftUI
import UniformTypeIdentifiers

/// «Модели на телефоне»: скачанные модели, загрузки, поиск GGUF на Hugging Face, свой файл, токен.
struct PhoneModelsSheet: View {
    @Environment(AppModel.self) private var model
    /// Выбрать модель для чата и закрыть окна выбора.
    let onChoose: (String) -> Void

    /// Страницы окна: репозиторий Hugging Face и замеры памяти.
    private enum Route: Hashable {
        case repo(String), memory
    }

    @State private var path: [Route] = []
    @State private var importing = false
    @State private var editingToken = false
    @State private var tokenDraft = ""
    @State private var removing: PhoneModel?
    @State private var configuring: PhoneModel?

    private var phone: PhoneModels { model.phone }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PhoneLoadedCard()
                    installedSection
                    DownloadsSection()
                    if !phone.installed.isEmpty { memorySection }
                    searchSection
                    toolsSection
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 4)
                .padding(.bottom, 32)
                // Карточка модели, загрузки и строки появляются плавно, а не сдвигают список одним кадром.
                .animation(Theme.appear, value: (phone.loadingFile ?? phone.loadedFile) != nil)
                .animation(Theme.appear, value: phone.downloadKeys)
                .animation(Theme.appear, value: phone.installed.map(\.file))
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.sheet)
            // Шапка как у Claude: круглая ✕, заголовок по центру, под ним память и место на диске.
            .sheetTopBar {
                SheetHeader(title: "Модели на телефоне",
                            subtitle: "Память \(PhoneMemory.gigabytes(phone.limits.app)) · на диске \(PhoneMemory.gigabytes(phone.diskUsed))")
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .repo(let repo): PhoneRepoView(repo: repo)
                case .memory: PhoneMemoryView()
                }
            }
        }
        .accessibilityIdentifier("phone.sheet")
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task {
            if phone.results.isEmpty { await phone.search() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { result in
            if case .success(let url) = result { Task { await phone.importFile(url) } }
        }
        .alert("Токен Hugging Face", isPresented: $editingToken) {
            SecureField("hf_…", text: $tokenDraft)
            Button("Сохранить") { phone.setToken(tokenDraft) }
            if phone.hasToken {
                Button("Удалить токен", role: .destructive) { phone.setToken(nil) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить модель с телефона?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { item in
            Button("Удалить \(PhoneMemory.gigabytes(item.size))", role: .destructive) {
                Task { await phone.delete(item) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(item: $configuring) { item in
            ModelProfileSheet(modelID: item.chatID)
                .environment(model)
        }
        .task {
            // В режиме снимков окно настроек и страница памяти открываются сами.
            if model.preview == .phoneMemory, path.isEmpty {
                try? await Task.sleep(nanoseconds: 700_000_000)
                path = [.memory]
            }
            guard model.preview == .phoneSettings, configuring == nil, let first = phone.installed.first else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            configuring = first
        }
        .alert("Модели на телефоне", isPresented: Binding(get: { phone.notice != nil }, set: { if !$0 { phone.notice = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(phone.notice ?? "")
        }
    }

    // MARK: - Установленные

    @ViewBuilder private var installedSection: some View {
        SectionCaption(text: "На телефоне")
        if phone.installed.isEmpty {
            SettingsNote(text: "Пока нет моделей.")
        } else {
            SettingsCard {
                ForEach(Array(phone.installed.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { CardDivider() }
                    installedRow(item)
                }
            }
        }
    }

    private func installedRow(_ item: PhoneModel) -> some View {
        let loaded = phone.loadedFile == item.file
        let selected = model.activeModelID == item.chatID
        let name = model.phoneTitle(of: item)
        let info = phone.infos[item.file]
        let speed = phone.benches[item.file].map { PhoneMemoryView.rate($0.answerPerSecond) + " ток/с" }
        return HStack(spacing: 8) {
            Button {
                Haptics.selection()
                onChoose(item.chatID)
            } label: {
                HStack(spacing: 12) {
                    ModelPortrait(modelID: item.chatID, size: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                            .font(.system(size: TextSize.body, weight: selected ? .semibold : .regular))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                        // Не влезает в строку — бейдж уходит на следующую, а не рвётся вместе с размером на две
                        // («Q4_K_M · / 7,3 ГБ», «Может не / хватить» — снимок phoneModels 0.16.4).
                        let details = Text([item.quant, PhoneMemory.gigabytes(item.size), speed].compactMap { $0 }.joined(separator: " · "))
                            .lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                details
                                status(item, loaded: loaded)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                details
                                status(item, loaded: loaded)
                            }
                        }
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                        // Что модель умеет сверх текста: картинки (файл проектора скачан) и MTP.
                        if phone.visionFile(for: item.file) != nil || info?.hasMTP == true {
                            HStack(spacing: 6) {
                                if phone.visionFile(for: item.file) != nil { CapabilityBadge(text: "Зрение", symbol: "eye") }
                                if info?.hasMTP == true { CapabilityBadge(text: "MTP", symbol: "bolt") }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel("Выбрать для сессии: \(item.name)")
            .accessibilityIdentifier("phone.installed")
            if selected {
                SelectedMark()
            }
            PhonePowerButton(item: item)
            Menu {
                Button("Выбрать для сессии", icon: "bubble.left") { onChoose(item.chatID) }
                Button("Настройки модели", icon: "slider.horizontal.3") { configuring = item }
                Button("Проверить на этом iPhone", icon: "gauge.with.dots.needle.67percent") {
                    path.append(.memory)
                    Task { await phone.check(item.file) }
                }
                .disabled(phone.generating || phone.checking != nil)
                if phone.visionFile(for: item.file) == nil, item.repo != nil {
                    Button("Добавить зрение", icon: "eye") { Task { await phone.addVision(for: item) } }
                }
                Button("Удалить", icon: "trash", role: .destructive) { removing = item }
                    .disabled(loaded && phone.generating)
            } label: {
                LineIcon("ellipsis", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Действия: \(item.name)")
            .accessibilityIdentifier("phone.actions")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        // Заголовок файла нужен для честной оценки памяти под контекст.
        .task { await phone.loadInfo(item.file) }
    }

    @ViewBuilder private func status(_ item: PhoneModel, loaded: Bool) -> some View {
        if loaded {
            HStack(spacing: 5) {
                Circle().fill(Theme.ready).frame(width: 7, height: 7)
                Text("В памяти")
            }
            .lineLimit(1)
            .fixedSize()
        } else {
            FitBadge(fit: phone.outlook(item).fit)
        }
    }

    // MARK: - Память

    @ViewBuilder private var memorySection: some View {
        let settings = model.phone
        SectionCaption(text: "Память")
        SettingsCard {
            ToggleRow(title: "Загружать заранее", isOn: settings.preloadEnabled) { settings.preloadEnabled = $0 }
            CardDivider()
            ChoiceRow(title: "Держать в памяти", choices: PhoneKeep.allCases.map { Choice($0.rawValue, $0.title) },
                      selected: settings.keep.rawValue) { value in
                settings.keep = PhoneKeep(rawValue: value) ?? .auto
            }
            CardDivider()
            Button {
                Haptics.tap()
                path.append(.memory)
            } label: {
                HStack {
                    Text("Память iPhone")
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold)
                        .foregroundStyle(Theme.subtle)
                }
                .font(.system(size: RowMetrics.text))
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: RowMetrics.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .accessibilityIdentifier("phone.memory.open")
        }
    }

    // MARK: - Поиск

    @ViewBuilder private var searchSection: some View {
        @Bindable var search = model.phone
        SectionCaption(text: "Найти на Hugging Face")
        HStack(spacing: 8) {
            LineIcon("magnifyingglass", size: IconSize.action)
                .foregroundStyle(Theme.subtle)
            TextField("Название модели", text: $search.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Theme.ink)
                .onSubmit { Task { await phone.search() } }
                .accessibilityIdentifier("phone.search")
            if phone.searching {
                ProgressView().controlSize(.small).tint(Theme.muted)
            }
        }
        .font(.system(size: RowMetrics.text))
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

        if let error = phone.searchError {
            SettingsNote(text: error, symbol: "exclamationmark.triangle")
        }
        if !phone.results.isEmpty {
            SettingsCard {
                ForEach(Array(phone.results.prefix(25).enumerated()), id: \.element.id) { index, repo in
                    if index > 0 { CardDivider() }
                    Button {
                        Haptics.tap()
                        path.append(.repo(repo.id))
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(repo.name)
                                    .font(.system(size: RowMetrics.text))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text("\(repo.author) · ↓ \(Self.compact(repo.downloads)) · ♥ \(Self.compact(repo.likes))")
                                    .font(.system(size: TextSize.caption))
                                    .foregroundStyle(Theme.subtle)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            LineIcon("chevron.right", size: IconSize.badge, weight: .semibold)
                                .foregroundStyle(Theme.subtle)
                        }
                        .padding(.horizontal, RowMetrics.plainLeading)
                        .padding(.vertical, 10)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityIdentifier("phone.repo")
                }
            }
        }
    }

    static func compact(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).locale(Locale(identifier: "ru_RU")))
    }

    // MARK: - Свой файл и токен

    @ViewBuilder private var toolsSection: some View {
        SectionCaption(text: "Ещё")
        SettingsCard {
            Button {
                Haptics.tap()
                importing = true
            } label: {
                HStack {
                    Label("Добавить файл GGUF из «Файлов»", line: "folder", size: IconSize.row)
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    if phone.importing != nil { ProgressView().controlSize(.small).tint(Theme.muted) }
                }
                .font(.system(size: RowMetrics.text))
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(phone.importing != nil)
            CardDivider()
            Button {
                tokenDraft = ""
                editingToken = true
            } label: {
                HStack {
                    Label("Токен Hugging Face", line: "key", size: IconSize.row)
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(phone.hasToken ? "Задан" : "Не задан")
                        .foregroundStyle(Theme.muted)
                }
                .font(.system(size: RowMetrics.text))
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityIdentifier("phone.token")
        }
    }
}

extension AppModel {
    /// Своё имя модели телефона, если его задали; иначе имя файла (квантование — отдельно).
    func phoneTitle(of item: PhoneModel) -> String {
        ChatConfig.text(ChatConfig.dict(settings.modelProfiles[item.chatID])["alias"]) ?? item.name
    }
}

/// Модель, которая сейчас в памяти или загружается: что занято, «Выгрузить» или «Отменить». Отдельный вид: ход загрузки
/// меняется сто раз и не должен перерисовывать всё окно.
private struct PhoneLoadedCard: View {
    @Environment(AppModel.self) private var model

    private var phone: PhoneModels { model.phone }

    var body: some View {
        let loading = phone.loadingFile != nil
        let file = phone.loadingFile ?? phone.loadedFile
        if let file, let item = phone.installed.first(where: { $0.file == file }) {
            SectionCaption(text: loading ? "Загрузка в память" : "В памяти")
            SettingsCard {
                header(item, loading: loading)
                    .padding(.leading, RowMetrics.plainLeading)
                    .padding(.trailing, 14)
                    .padding(.top, 10)
                bar(item, loading: loading)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("phone.loaded")
        }
    }

    private func header(_ item: PhoneModel, loading: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.phoneTitle(of: item))
                    .font(.system(size: TextSize.body, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(loading ? Theme.accent : Theme.ready)
                        .frame(width: 7, height: 7)
                    Text(loading ? ContextSheet.percent(phone.loadProgress) : details(item))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.system(size: TextSize.caption))
                .foregroundStyle(Theme.subtle)
            }
            Spacer(minLength: 8)
            Button(loading ? "Отменить" : "Выгрузить") {
                Haptics.tap()
                if loading {
                    phone.cancelLoad()
                } else {
                    Task { await phone.unload() }
                }
            }
            .buttonStyle(PillButtonStyle(fill: Theme.fillActive))
            .disabled(!loading && phone.generating)
            .accessibilityIdentifier("phone.unload")
        }
    }

    private func details(_ item: PhoneModel) -> String {
        [item.quant, "контекст \(phone.contextSize / 1024)K", phone.loadedCache?.title].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func bar(_ item: PhoneModel, loading: Bool) -> some View {
        let limit = phone.limits.metal
        let used = phone.measures[item.file].map { ($0.answered ?? $0.loaded).metal } ?? phone.outlook(item).need.total
        let share = loading ? phone.loadProgress : limit > 0 ? min(1, Double(used) / Double(limit)) : 0
        GeometryReader { proxy in
            Capsule()
                .fill(loading ? Theme.accent : Theme.ready)
                .frame(width: max(6, proxy.size.width * share))
        }
        .frame(height: 6)
        .background(Theme.fillActive, in: Capsule())
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.top, 10)
        .padding(.bottom, loading ? 16 : 7)
        .animation(.linear(duration: 0.15), value: share)
        if !loading {
            HStack {
                Text(PhoneMemory.gigabytes(used))
                Spacer()
                if limit > 0 { Text("из \(PhoneMemory.gigabytes(limit))") }
            }
            .font(.system(size: TextSize.caption).monospacedDigit())
            .foregroundStyle(Theme.subtle)
            .padding(.horizontal, RowMetrics.plainLeading)
            .padding(.bottom, 13)
        }
    }
}

/// Кнопка питания: загрузить, отменить загрузку, выгрузить. Другая модель при этом сменяет прежнюю — в памяти всегда одна.
private struct PhonePowerButton: View {
    @Environment(AppModel.self) private var model
    let item: PhoneModel

    private var phone: PhoneModels { model.phone }

    var body: some View {
        let loading = phone.loadingFile == item.file
        let loaded = phone.loadedFile == item.file && !loading
        if phone.checking == item.file {
            ProgressView().controlSize(.small).tint(Theme.muted)
                .frame(width: 38, height: 44)
        } else {
            Button {
                toggle(loading: loading, loaded: loaded)
            } label: {
                ZStack {
                    Circle().fill(loaded ? Theme.ready.opacity(0.2) : Theme.fill)
                    if loading {
                        ContextRing(share: phone.loadProgress, tint: Theme.accent)
                            .frame(width: 22, height: 22)
                    } else {
                        LineIcon("power", size: IconSize.action)
                            .foregroundStyle(loaded ? Theme.ready : Theme.ink)
                    }
                }
                .frame(width: 38, height: 38)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(!loading && (phone.generating || phone.checking != nil))
            .accessibilityLabel((loading ? "Отменить загрузку: " : loaded ? "Выгрузить: " : "Загрузить: ") + item.name)
            .accessibilityIdentifier("phone.power")
        }
    }

    private func toggle(loading: Bool, loaded: Bool) {
        Haptics.tap()
        if loading {
            phone.cancelLoad()
        } else if loaded {
            Task { await phone.unload() }
        } else {
            Task { await model.loadPhone(item.file) }
        }
    }
}

/// Раздел «Загрузки». Отдельный вид, и ход читает только сама строка: он меняется четыре раза в секунду и перерисовывал бы всё окно.
private struct DownloadsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let keys = model.phone.downloadKeys
        if !keys.isEmpty {
            SectionCaption(text: "Загрузки")
            SettingsCard {
                ForEach(Array(keys.enumerated()), id: \.element) { index, file in
                    if index > 0 { CardDivider() }
                    DownloadRow(file: file)
                }
            }
        }
    }
}

/// Строка загрузки: ход, отмена или повтор.
private struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let file: String

    var body: some View {
        if let item = model.phone.downloads[file] { row(item) }
    }

    private func row(_ item: PhoneModels.Download) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let projector = item.file.hasPrefix(PhoneModels.visionPrefix)
            let title = projector ? "Зрение · " + PhoneModelNames.title(String(item.file.dropFirst(PhoneModels.visionPrefix.count)))
                                  : PhoneModelNames.title(item.file)
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if !projector, let quant = PhoneModelNames.quant(item.file) {
                    Text(quant).font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle)
                }
                Spacer(minLength: 8)
                Button {
                    model.phone.cancelDownload(item.file)
                } label: {
                    LineIcon("xmark", size: IconSize.inline, weight: .semibold)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 36, height: 36)
                        .hitPadding(4)
                }
                .accessibilityLabel("Отменить загрузку")
            }
            switch item.state {
            case .preparing:
                ProgressView().progressViewStyle(.linear).tint(Theme.buttonPrimary)
                Text("Готовлю загрузку…").font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle)
            case .running:
                ProgressView(value: item.progress).tint(Theme.buttonPrimary)
                // Раз в секунду: если данные перестали приходить, вместо скорости — «нет данных».
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(item.meter.line(received: item.received, total: item.total,
                                         at: context.date.timeIntervalSince1970))
                        .font(.system(size: TextSize.caption).monospacedDigit())
                        .foregroundStyle(Theme.subtle)
                        .accessibilityIdentifier("phone.download.speed")
                }
            case .checking:
                ProgressView().progressViewStyle(.linear).tint(Theme.buttonPrimary)
                Text("Проверяю файл…").font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle)
            case .failed(let message):
                Text(message)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Повторить") {
                    Task { await model.phone.retry(item) }
                }
                .font(.system(size: TextSize.note, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(minHeight: 36)
            }
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 12)
        .accessibilityIdentifier("phone.download")
    }
}

/// Умение модели — «Зрение», «MTP».
struct CapabilityBadge: View {
    let text: String
    let symbol: String

    var body: some View {
        Label(text, line: symbol, size: IconSize.badge)
            .font(.system(size: TextSize.micro, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.fillActive, in: Capsule())
    }
}

/// Хватит ли памяти телефона на модель.
struct FitBadge: View {
    let fit: PhoneMemory.Fit

    var body: some View {
        Text(text)
            .font(.system(size: TextSize.micro, weight: .medium))
            .foregroundStyle(color)
            // Бейдж всегда в одну строку: перенос внутри капсулы ломал её («Может не / хватить»).
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var text: String {
        switch fit {
        case .fits: return "Влезет"
        case .tight: return "Впритык"
        case .tooBig: return "Может не хватить"
        }
    }

    private var color: Color {
        switch fit {
        case .fits: return Theme.ink
        case .tight: return Theme.muted
        case .tooBig: return Theme.danger
        }
    }
}

/// Файлы GGUF одного репозитория: размер, квантование, хватит ли памяти, «Скачать».
struct PhoneRepoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let repo: String

    private var phone: PhoneModels { model.phone }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let list = phone.files[repo] {
                    if !list.isEmpty {
                        SettingsCard {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, file in
                                if index > 0 { CardDivider() }
                                fileRow(file)
                            }
                        }
                    }
                    if let error = phone.filesError[repo] {
                        SettingsNote(text: error, symbol: "exclamationmark.triangle")
                    }
                } else if let error = phone.filesError[repo] {
                    SettingsNote(text: error, symbol: "exclamationmark.triangle")
                } else {
                    ProgressView().tint(Theme.muted).frame(maxWidth: .infinity).padding(.top, 30)
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
        .background(Theme.sheet)
        // Как страницы шторок Claude: круглая «‹» и название репозитория по центру, автор под ним.
        .sheetTopBar {
            SheetBar(title: HFRepo(id: repo).name, subtitle: HFRepo(id: repo).author,
                     symbol: "chevron.left", label: "Назад", action: { dismiss() })
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if phone.files[repo] == nil { await phone.loadFiles(repo) }
        }
    }

    private func fileRow(_ file: HFFile) -> some View {
        let installed = phone.installed.contains { $0.file == file.file }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(file.quant ?? file.file)
                    .font(.system(size: TextSize.body, weight: .medium))
                    .foregroundStyle(Theme.ink)
                HStack(spacing: 6) {
                    Text(PhoneMemory.gigabytes(file.size) + (file.parts.count > 1 ? " · частей: \(file.parts.count)" : ""))
                        .lineLimit(1)
                    FitBadge(fit: phone.fit(file.size))
                }
                .font(.system(size: TextSize.caption))
                .foregroundStyle(Theme.subtle)
                if file.quant != nil {
                    Text(file.path)
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if installed {
                Label("На телефоне", line: "checkmark", size: IconSize.badge)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
            } else if phone.downloadKeys.contains(file.file) {
                RepoFileProgress(repo: repo, file: file)
            } else {
                RepoDownloadButton(repo: repo, file: file, title: "Скачать")
            }
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone.file")
    }
}

/// Ход загрузки в строке файла: читает его только эта подпись, а не весь список.
private struct RepoFileProgress: View {
    @Environment(AppModel.self) private var model
    let repo: String
    let file: HFFile

    var body: some View {
        if let download = model.phone.downloads[file.file] {
            if download.isFailed {
                RepoDownloadButton(repo: repo, file: file, title: "Повторить")
            } else {
                Text("\(Int(download.progress * 100))%")
                    .font(.system(size: TextSize.caption).monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
        }
    }
}

private struct RepoDownloadButton: View {
    @Environment(AppModel.self) private var model
    let repo: String
    let file: HFFile
    let title: String

    var body: some View {
        Button {
            Task { await model.phone.download(repo: repo, file: file) }
        } label: {
            Text(title)
                .font(.system(size: TextSize.note, weight: .semibold))
                .foregroundStyle(Theme.buttonPrimaryText)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Theme.buttonPrimary, in: Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("\(title) \(file.quant ?? file.file)")
    }
}
