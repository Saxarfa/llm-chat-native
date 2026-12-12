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
        let current = received == key
        VStack(spacing: 10) {
            SheetHeader(title: "История артов", subtitle: current ? page.map { "Найдено: \($0.total)" } : nil,
                        busy: !current && failure == nil)
            filters
            if let failure {
                SettingsNote(text: failure, symbol: "exclamationmark.circle")
                Button("Повторить") { attempt += 1 }
            } else if let error = studio.error {
                SettingsNote(text: error, symbol: "exclamationmark.circle")
            }
            ScrollView {
                if let page {
                    if current && page.jobs.isEmpty {
                        SettingsNote(text: "Артов не найдено.")
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(page.jobs) { job in cell(job) }
                        }
                        .disabled(!current || studio.deleting)
                        .allowsHitTesting(current && !studio.deleting)
                        .opacity(current ? 1 : 0.55)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .id(filter.page)
            if let undo = studio.undo { StudioUndoBar(undo: undo) }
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
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 16)
        .task(id: key) { await load(key) }
        .confirmationDialog("Очистить всю историю артов?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить историю", role: .destructive) {
                Task { await studio.clearHistory() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут удалены все завершённые задания, кроме избранного, независимо от фильтров.")
        }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Поиск по промпту", text: Binding(get: { filter.query }, set: {
                    studio.historyFilter.query = String($0.prefix(300))
                    studio.historyFilter.page = 0
                }))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14))
            Button {
                studio.historyFilter.favorites.toggle()
                studio.historyFilter.page = 0
            } label: {
                Image(systemName: filter.favorites ? "star.fill" : "star").frame(width: 42, height: 44)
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
                Picker("Период", selection: binding(\.days)) {
                    Text("За всё время").tag(0)
                    Text("Сегодня").tag(1)
                    Text("Последние 7 дней").tag(7)
                    Text("Последние 30 дней").tag(30)
                }
                Picker("Порядок", selection: binding(\.oldest)) {
                    Text("Сначала новые").tag(false)
                    Text("Сначала старые").tag(true)
                }
                Button("Сбросить фильтры") { studio.historyFilter = StudioHistoryFilter() }
                Button("Очистить всю историю", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(studio.deleting || received != request)
            } label: {
                Image(systemName: filter == StudioHistoryFilter() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .frame(width: 42, height: 44)
            }
        }
    }

    private func load(_ key: Request) async {
        failure = nil
        do {
            if model.preview == nil { try await Task.sleep(for: .milliseconds(250)) }
            let result = try await studio.history(key.filter)
            guard !Task.isCancelled, request == key else { return }
            if key.filter.page > result.lastPage {
                studio.historyFilter.page = result.lastPage
                return
            }
            page = result
            received = key
        } catch {
            guard !Task.isCancelled, request == key else { return }
            failure = (error as? APIError)?.message ?? "Не удалось загрузить историю."
        }
    }

    private func cell(_ job: StudioJob) -> some View {
        let studio = model.studio
        return Button {
            studio.select(job, from: page?.jobs)
            done()
        } label: {
            StudioThumb(id: job.id)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if job.favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(5)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(job.id == studio.selected?.id ? Theme.ink : Color.clear, lineWidth: 2)
                )
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Арт: \(job.prompt.prefix(60))")
        .accessibilityIdentifier("studio.history.cell")
        .contextMenu {
            Button("На весь экран", systemImage: "arrow.up.left.and.arrow.down.right") {
                studio.select(job, from: page?.jobs)
                onOpenArt(job.id)
            }
            Button(job.favorite ? "Убрать из избранного" : "В избранное", systemImage: job.favorite ? "star.slash" : "star") {
                Task { await studio.toggleFavorite(job) }
            }
            Button("Повторить настройки", systemImage: "repeat") {
                studio.reuse(job)
                done()
            }
            .disabled(!studio.canReuse)
            Button("Удалить", systemImage: "trash", role: .destructive) {
                Task { await studio.delete(job) }
            }
        }
    }
}
