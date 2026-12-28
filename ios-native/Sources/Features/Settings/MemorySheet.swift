import SwiftUI

/// «Память» — факты о пользователе, которые модель видит во всех чатах (`user_memory.py`).
struct MemorySheet: View {
    @Environment(AppModel.self) private var model
    /// Открыта разделом внутри настроек: заголовок даёт сама навигация.
    var embedded = false
    @State private var snapshot: MemorySnapshot?
    @State private var failure: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var draft = ""
    @State private var editing: MemoryFact?
    @State private var scope = ""
    @State private var query = ""
    @State private var presets: [Choice] = []
    @State private var presetsFailed = false
    @State private var loadID = UUID()
    @State private var deleting: MemoryFact?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                SheetHeader(title: "Память", subtitle: snapshot.map { factCount($0.facts.count) }, busy: busy)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let snapshot {
                        content(snapshot)
                    } else if let failure {
                        SettingsNote(text: failure, symbol: "exclamationmark.circle")
                        retryButton
                    } else {
                        ProgressView()
                            .tint(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task(id: model.memoryRevision) { await load() }
        .task(id: model.presetRevision) { await loadPresets() }
        .sheet(item: $editing) { fact in
            MemoryEditor(fact: fact, scopes: options) { selected in
                scope = selected
                query = ""
                await load()
            }
        }
        .confirmationDialog("Удалить факт?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let fact = deleting { Task { await remove(fact) } }
                deleting = nil
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        } message: {
            Text(deleting?.text ?? "")
        }
        .alert("Не получилось", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("Понятно", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var options: [Choice] {
        (snapshot ?? MemorySnapshot()).scopes(presets: presets, selected: scope)
    }

    @ViewBuilder
    private func content(_ snapshot: MemorySnapshot) -> some View {
        SettingsCard {
            ToggleRow(title: "Память включена",
                      isOn: snapshot.enabled) { value in
                Task { await saveSettings(enabled: value, autoSave: snapshot.autoSave) }
            }
            CardDivider()
            ToggleRow(title: "Запоминать автоматически",
                      isOn: snapshot.autoSave) { value in
                Task { await saveSettings(enabled: snapshot.enabled, autoSave: value) }
            }
            .disabled(!snapshot.enabled)
            .opacity(snapshot.enabled ? 1 : 0.5)
        }
        .disabled(busy)

        if presetsFailed {
            Button("Загрузить пресеты повторно") { Task { await loadPresets() } }
        }
        Picker("Область памяти", selection: $scope) {
            ForEach(options) { choice in Text(choice.label).tag(choice.id) }
        }
        .tint(Theme.ink)
        .disabled(busy)
        .onChange(of: scope) { _, _ in query = "" }

        SectionCaption(text: "Добавить")
        SettingsCard {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Новый факт", text: $draft, axis: .vertical)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1...4)
                    .focused($typing)
                    .disabled(busy)
                    .padding(.vertical, 14)
                Button {
                    Task { await add() }
                } label: {
                    LineIcon("plus", size: IconSize.action, weight: .semibold)
                        .foregroundStyle(canAdd ? Theme.buttonPrimaryText : Theme.subtle)
                        .frame(width: 36, height: 36)
                        .background(canAdd ? Theme.buttonPrimary : Theme.fillActive, in: Circle())
                        .frame(width: 44, height: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(!canAdd)
                .accessibilityLabel("Добавить факт")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
        }

        if draft.utf16.count > 500 { SettingsNote(text: "Сократите факт до 500 символов.") }
        let facts = snapshot.matching(scope: scope, query: query)
        SectionCaption(text: "Сохранённое · \(facts.count)")
        TextField("Поиск по памяти", text: $query)
            .padding(14)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
        if facts.isEmpty {
            SettingsNote(text: query.isEmpty ? "Пока пусто." : "Ничего не найдено.")
        } else {
            SettingsCard {
                ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                    if index > 0 { CardDivider() }
                    row(fact)
                }
            }
        }
    }

    private var canAdd: Bool {
        !busy && draft.utf16.count <= 500 && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func row(_ fact: MemoryFact) -> some View {
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(fact.text)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if fact.origin == "model" {
                    Text("Запомнила модель")
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button {
                    editing = fact
                } label: {
                    Label("Изменить", icon: "pencil")
                }
                Button(role: .destructive) {
                    deleting = fact
                } label: {
                    Label("Удалить", icon: "trash")
                }
            } label: {
                LineIcon("ellipsis", size: IconSize.inline)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("Действия с фактом")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
    }

    private var retryButton: some View {
        Button("Повторить") {
            Task { await load() }
        }
        .font(.system(size: TextSize.note, weight: .semibold))
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .frame(minHeight: 44)
        .background(Theme.fill, in: Capsule())
        .buttonStyle(PressScaleStyle())
    }

    private func factCount(_ count: Int) -> String {
        let tail = count % 100
        let form = (11...14).contains(tail) ? "фактов" : count % 10 == 1 ? "факт" : (2...4).contains(count % 10) ? "факта" : "фактов"
        return "\(count) \(form)"
    }

    // MARK: - Запросы

    private func loadPresets() async {
        do {
            presets = try await model.memoryPresets()
            presetsFailed = false
        } catch { if !Task.isCancelled { presetsFailed = true } }
    }

    private func load() async {
        let request = UUID()
        loadID = request
        do {
            let next = try await model.memory()
            guard !Task.isCancelled, loadID == request else { return }
            snapshot = next
            failure = nil
        } catch is CancellationError {
        } catch {
            if loadID == request, snapshot == nil { failure = (error as? APIError)?.message ?? "Не удалось загрузить память." }
        }
    }

    private func run(_ work: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await work()
            Haptics.success()
        } catch {
            Haptics.error()
            notice = (error as? APIError)?.message ?? "Не удалось сохранить."
        }
        await load()
    }

    private func saveSettings(enabled: Bool, autoSave: Bool) async {
        guard let current = snapshot else { return }
        snapshot?.enabled = enabled
        snapshot?.autoSave = autoSave
        await run {
            do {
                snapshot = try await model.saveMemorySettings(enabled: enabled, autoSave: autoSave, version: current.version)
            } catch {
                // Без связи свежего состояния не будет: переключатель возвращается сам.
                snapshot = current
                throw error
            }
        }
    }

    private func add() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAdd else { return }
        await run {
            try await model.addMemory(text, scope: scope)
            query = ""
            draft = ""
            typing = false
        }
    }

    private func remove(_ fact: MemoryFact) async {
        await run { try await model.deleteMemory(fact) }
    }
}

/// Ошибка записи (в том числе конфликт с сайтом) не закрывает редактор и не теряет правки.
private struct MemoryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let fact: MemoryFact
    let scopes: [Choice]
    let saved: (String) async -> Void
    @State private var text: String
    @State private var scope: String
    @State private var busy = false
    @State private var failure: String?
    @State private var comparison: MemoryFact?
    @State private var removed = false

    init(fact: MemoryFact, scopes: [Choice], saved: @escaping (String) async -> Void) {
        self.fact = fact
        self.scopes = scopes
        self.saved = saved
        _text = State(initialValue: fact.text)
        _scope = State(initialValue: fact.scope)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionCaption(text: "Изменить факт")
                TextField("Факт или предпочтение", text: $text, axis: .vertical)
                    .lineLimit(3...12)
                    .padding(14)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
                Picker("Область памяти", selection: $scope) {
                    ForEach(scopes) { choice in Text(choice.label).tag(choice.id) }
                }
                .tint(Theme.ink)
                if text.utf16.count > 500 { SettingsNote(text: "Сократите факт до 500 символов.") }
                if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
                if let comparison {
                    SectionCaption(text: "Текущая запись · " + (scopes.first { $0.id == comparison.scope }?.label ?? "Пресет"))
                    Text(comparison.text).textSelection(.enabled)
                }
                HStack {
                    Button("Отмена") { dismiss() }
                    Spacer()
                    if busy { ProgressView().tint(Theme.muted) }
                    Button(removed ? "Создать заново" : comparison == nil ? "Сохранить" : "Сохранить мои правки") {
                        Task { await save() }
                    }
                    .disabled(text.utf16.count > 500 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
            .disabled(busy)
        }
        .interactiveDismissDisabled(busy || text != fact.text || scope != fact.scope)
        .presentationBackground(Theme.sheet)
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if removed { try await model.addMemory(value, scope: scope) }
            else { try await model.updateMemory(comparison ?? fact, text: value, scope: scope) }
            await saved(scope)
            dismiss()
        } catch {
            let issue = error as? APIError
            failure = issue?.message ?? "Не удалось сохранить факт."
            if !removed, let status = issue?.status, [404, 409].contains(status), let latest = try? await model.memory() {
                comparison = latest.facts.first { $0.id == fact.id }
                removed = comparison == nil
            }
        }
    }
}
