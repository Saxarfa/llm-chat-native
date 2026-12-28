import SwiftUI

struct StudioHistoryPanel: View {
    @Environment(AppModel.self) private var model
    let onOpenArt: (String) -> Void
    let done: () -> Void
    @State private var confirmClear = false
    @State private var page: StudioHistoryPage?
    @State private var received: Request?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var picking = false
    @State private var picked: Set<String> = []
    /// Сохранение или подготовка отмеченных артов.
    @State private var work: Task<Void, Never>?

    private struct Request: Equatable {
        let filter: StudioHistoryFilter
        let revision: Int
        let attempt: Int
    }

    private var studio: StudioModel { model.studio }
    private var filter: StudioHistoryFilter { studio.historyFilter }
    private var request: Request { Request(filter: filter, revision: studio.historyVersion, attempt: attempt) }

    private func binding<T>(_ key: WritableKeyPath<StudioHistoryFilter, T>) -> Binding<T> {
        Binding(get: { filter[keyPath: key] }, set: { value in
            studio.historyFilter[keyPath: key] = value
            studio.historyFilter.page = 0
        })
    }

    var body: some View {
        let key = request
        // Сетка гаснет, только когда просят другую выдачу. Звезда, удаление и новый арт обновляют ту же молча.
        let current = received?.filter == key.filter && received?.attempt == key.attempt
        let invalid = filter.invalidDates()
        VStack(spacing: 10) {
            header(current: current, invalid: invalid)
                .padding(.horizontal, -16)
            filters
            if filter.isCustom { dates.transition(.opacity) }
            if picking { batch(current: current).transition(.opacity) }
            if invalid {
                SettingsNote(text: "Дата начала должна быть не позже даты окончания.", symbol: "exclamationmark.circle")
            } else if let failure {
                SettingsNote(text: failure, symbol: "exclamationmark.circle")
                Button("Повторить") { attempt += 1 }
            } else if let flash = studio.flash {
                SettingsNote(text: flash, symbol: "checkmark.circle")
            } else if let error = studio.error {
                SettingsNote(text: error, symbol: "exclamationmark.circle")
            }
            ScrollView {
                if let page, !invalid {
                    // Удалили всю страницу — следующая ещё в пути, «не найдено» мелькнуло бы зря.
                    if received == key && page.jobs.isEmpty {
                        SettingsNote(text: "Артов не найдено.")
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(page.jobs) { job in cell(job) }
                        }
                        .disabled(!current || blocked)
                        .allowsHitTesting(current && !blocked)
                        .opacity(current ? 1 : 0.55)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            // Другая страница начинается сверху вместе со своими артами, а не раньше их.
            .id(received?.filter.page)
            if let undo = studio.undo { StudioUndoBar(undo: undo).transition(.opacity) }
            if let page, page.lastPage > 0 {
                HStack {
                    Button("Назад") { studio.historyFilter.page -= 1 }.disabled(filter.page == 0)
                    Spacer()
                    Text("\(filter.page + 1) / \(page.lastPage + 1)").monospacedDigit()
                    Spacer()
                    Button("Далее") { studio.historyFilter.page += 1 }.disabled(filter.page >= page.lastPage)
                }
                .disabled(!current)
                .frame(minHeight: 44)
            }
        }
        .animation(Theme.appear, value: picking)
        .animation(Theme.appear, value: filter.isCustom)
        .animation(Theme.appear, value: studio.undo)
        .animation(Theme.appear, value: studio.flash)
        .animation(Theme.appear, value: current)
        .animation(Theme.appear, value: studio.export == nil)
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 16)
        .task(id: key) { await load(key) }
        .onChange(of: filter) { _, _ in picked = [] }
        // Вместе с окном уходят ход работы и «Отменить», поэтому работа останавливается.
        .onDisappear { work?.cancel() }
        .confirmationDialog("Очистить всю историю артов?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить историю", role: .destructive) {
                Task { await studio.clearHistory() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут удалены все завершённые задания, кроме избранного, независимо от фильтров.")
        }
    }

    private var blocked: Bool { studio.deleting || studio.export != nil }
    private var chosen: [StudioJob] { (page?.jobs ?? []).filter { picked.contains($0.id) } }

    private func header(current: Bool, invalid: Bool) -> some View {
        SheetDismissBar(title: "История артов", subtitle: invalid || failure != nil ? nil : page.map { "Найдено: \($0.total)" }) {
            if !current && failure == nil && !invalid {
                ProgressView().controlSize(.small).tint(Theme.muted)
                    .frame(width: Theme.headerButton, height: Theme.headerButton)
            } else if picking || page?.jobs.isEmpty == false {
                Button(picking ? "Готово" : "Выбрать") {
                    Haptics.tap()
                    picking.toggle()
                    picked = []
                }
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(minHeight: Theme.headerButton)
                .disabled(blocked || invalid)
                .accessibilityIdentifier("studio.history.pick")
            }
        }
    }

    private var dates: some View {
        HStack(spacing: 8) {
            Text("С")
            DatePicker("С даты", selection: day(\.from), displayedComponents: .date).labelsHidden()
            Spacer(minLength: 0)
            Text("По")
            DatePicker("По дату", selection: day(\.to), displayedComponents: .date).labelsHidden()
        }
        .font(.system(size: TextSize.note))
        .foregroundStyle(Theme.muted)
        .environment(\.locale, Locale(identifier: "ru_RU"))
    }

    private func day(_ key: WritableKeyPath<StudioHistoryFilter, Date?>) -> Binding<Date> {
        Binding(get: { filter[keyPath: key] ?? Date() }, set: { value in
            studio.historyFilter[keyPath: key] = value
            studio.historyFilter.page = 0
        })
    }

    /// Действия с отмеченными артами.
    @ViewBuilder
    private func batch(current: Bool) -> some View {
        let all = page?.jobs ?? []
        let whole = !all.isEmpty && picked.count == all.count
        if let export = studio.export {
            HStack(spacing: 8) {
                MoonIndicator(size: 16)
                WaveText(text: export.text, size: 14)
                Spacer(minLength: 8)
                Button("Отменить") { work?.cancel() }
            }
            .frame(minHeight: 44)
        } else {
            HStack(spacing: 8) {
                Text("Выбрано: \(picked.count)")
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                Button(whole ? "Снять выбор" : "Все на странице") {
                    Haptics.tap()
                    picked = whole ? [] : Set(all.map(\.id))
                }
                .font(.system(size: TextSize.note, weight: .medium))
            }
            .disabled(!current || blocked)
            HStack(spacing: 8) {
                Menu {
                    Button("Сохранить в «Фото»", icon: "square.and.arrow.down") {
                        start { arts in await studio.saveToPhotos(arts) }
                    }
                    Button("Поделиться", icon: "square.and.arrow.up") {
                        start { arts in await studio.share(arts) }
                    }
                } label: {
                    pill("Скачать", symbol: "square.and.arrow.down")
                }
                .menuOrder(.fixed)
                Button {
                    let arts = chosen
                    Task {
                        if await studio.delete(arts) {
                            page?.drop(Set(arts.map(\.id)))
                            picked = []
                            picking = false
                        }
                    }
                } label: {
                    pill("Удалить выбранные", symbol: "trash")
                }
                .buttonStyle(PressScaleStyle())
                Spacer(minLength: 0)
            }
            .disabled(!current || blocked || picked.isEmpty)
            .opacity(picked.isEmpty ? 0.4 : 1)
        }
    }

    private func pill(_ title: String, symbol: String) -> some View {
        Label(title, line: symbol, size: IconSize.action)
            .font(.system(size: TextSize.note, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 38)
            .background(Theme.fill, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    /// Готовое снимается с выбора; не вышедшее остаётся отмеченным, чтобы повторить.
    private func start(_ action: @escaping ([StudioJob]) async -> Set<String>) {
        let arts = chosen
        work = Task {
            let left = await action(arts)
            picked.formIntersection(left)
            if left.isEmpty { picking = false }
        }
    }

    private func toggle(_ job: StudioJob) {
        Haptics.selection()
        if picked.remove(job.id) == nil { picked.insert(job.id) }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                LineIcon("magnifyingglass", size: IconSize.action).foregroundStyle(Theme.muted)
                TextField("Поиск по промпту", text: Binding(get: { filter.query }, set: {
                    studio.historyFilter.query = String($0.prefix(300))
                    studio.historyFilter.page = 0
                }))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
            Button {
                studio.historyFilter.favorites.toggle()
                studio.historyFilter.page = 0
            } label: {
                IconSwap(filter.favorites ? "star.fill" : "star", size: IconSize.row).frame(width: 42, height: 44)
            }
            Menu {
                Picker("Модель", selection: binding(\.model)) {
                    Text("Все модели").tag("")
                    ForEach(page?.models ?? [], id: \.self) { name in Text(StudioModels.name(name)).tag(name) }
                }
                Picker("Тип", selection: binding(\.kind)) {
                    Text("Все типы").tag("all")
                    Text("Генерации").tag("generation")
                    Text("Апскейлы").tag("upscale")
                }
                Picker("Период", selection: Binding(get: { filter.days }, set: { studio.historyFilter.pick(days: $0) })) {
                    Text("За всё время").tag(0)
                    Text("Сегодня").tag(1)
                    Text("Последние 7 дней").tag(7)
                    Text("Последние 30 дней").tag(30)
                    Text("Выбрать даты").tag(StudioHistoryFilter.customDays)
                }
                Picker("Порядок", selection: binding(\.oldest)) {
                    Text("Сначала новые").tag(false)
                    Text("Сначала старые").tag(true)
                }
                Button("Сбросить фильтры") { studio.historyFilter = StudioHistoryFilter() }
                Button("Очистить всю историю", icon: "trash", role: .destructive) { confirmClear = true }
                    .disabled(studio.deleting || received != request)
            } label: {
                LineIcon(filter == StudioHistoryFilter() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill",
                         size: IconSize.row)
                    .frame(width: 42, height: 44)
            }
        }
    }

    private func load(_ key: Request) async {
        failure = nil
        guard !key.filter.invalidDates() else { return }
        do {
            // Пауза — для набора запроса (и пока выезжает само окно). Страница, фильтр и новая ревизия её не ждут.
            if model.preview == nil, received?.filter.query != key.filter.query { try await Task.sleep(for: .milliseconds(250)) }
            let result = try await studio.history(key.filter)
            guard !Task.isCancelled, request == key else { return }
            if key.filter.page > result.lastPage {
                studio.historyFilter.page = result.lastPage
                return
            }
            page = result
            received = key
            picked.formIntersection(result.jobs.map(\.id))
        } catch {
            guard !Task.isCancelled, request == key else { return }
            failure = (error as? APIError)?.message ?? "Не удалось загрузить историю."
        }
    }

    private func cell(_ job: StudioJob) -> some View {
        let studio = model.studio
        let checked = picked.contains(job.id)
        return Button {
            if picking {
                toggle(job)
                return
            }
            studio.select(job, from: page?.jobs)
            done()
        } label: {
            StudioThumb(id: job.id)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if job.favorite {
                        LineIcon("star.fill", size: IconSize.badge)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if picking {
                        LineIcon(checked ? "checkmark.circle.fill" : "circle", size: IconSize.large)
                            .foregroundStyle(checked ? Theme.accent : .white)
                            // Галочка в значке — вырез: белой её делает подложка.
                            .background { if checked { Circle().fill(.white).padding(3) } }
                            .shadow(color: .black.opacity(0.45), radius: 3)
                            .padding(6)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                        .strokeBorder((picking ? checked : job.id == studio.selected?.id) ? Theme.ink : Color.clear, lineWidth: 2)
                )
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Арт: \(job.prompt.prefix(60))")
        .accessibilityIdentifier("studio.history.cell")
        .accessibilityAddTraits(checked ? .isSelected : [])
        .contextMenu {
            Button("На весь экран", icon: "arrow.up.left.and.arrow.down.right") {
                studio.select(job, from: page?.jobs)
                onOpenArt(job.id)
            }
            Button(job.favorite ? "Убрать из избранного" : "В избранное", icon: job.favorite ? "star.slash" : "star") {
                Task { await studio.toggleFavorite(job) }
            }
            Button("Повторить настройки", icon: "repeat") {
                studio.reuse(job)
                done()
            }
            .disabled(!studio.canReuse)
            if studio.klein {
                Button("Добавить в референсы", icon: "photo.badge.plus") {
                    studio.addReference(job)
                    done()
                }
                .disabled(!studio.canReuse)
            }
            Button("Удалить", icon: "trash", role: .destructive) {
                Task { if await studio.delete(job) { page?.drop([job.id]) } }
            }
        }
    }
}
