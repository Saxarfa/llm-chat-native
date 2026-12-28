import SwiftUI
import UniformTypeIdentifiers

/// «Модель и контекст» — модель ПК: загрузить, выгрузить, сменить размер контекста (`ModelRuntimeControls.tsx`).
struct ModelRuntimeSection: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    @State private var runtime: ModelRuntime?
    @State private var checked = false
    @State private var sending = false
    @State private var problem: String?
    @State private var custom = ""
    @State private var asking = false

    private var info: ModelRuntime.Model? { runtime?.models.first { $0.id == modelID } }

    private var operation: ModelRuntime.Operation? {
        guard let operation = runtime?.operation, operation.active else { return nil }
        return operation
    }

    private var busy: Bool { sending || operation != nil }

    private var status: String {
        if let operation, operation.model == modelID { return operation.title }
        guard let runtime else { return checked ? "Нет связи" : "Проверяю…" }
        return runtime.available ? info?.title ?? "Нет данных" : "Нет связи"
    }

    private var failure: String? {
        if let problem { return problem }
        guard let last = runtime?.operation, last.state == "failed", last.model == modelID else { return nil }
        return last.error
    }

    var body: some View {
        SectionCaption(text: "Модель и контекст")
        SettingsCard {
            ValueRow(title: "Состояние", value: status)
            if let runtime, runtime.available {
                if runtime.manages(ChatConfig.text(model.settings.shared["endpoint"]) ?? "") {
                    controls
                } else {
                    CardDivider()
                    ValueRow(title: "Сервер моделей", value: "другой")
                }
            }
        }
        .task(id: modelID) {
            while !Task.isCancelled {
                let fresh = await model.loadRuntime()
                if !Task.isCancelled {
                    runtime = fresh
                    checked = true
                }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
        .alert("Свой размер контекста", isPresented: $asking) {
            TextField("", text: $custom).keyboardType(.numberPad)
            Button("Применить") { applyCustom() }
            Button("Отмена", role: .cancel) {}
        }
        if let failure { SettingsNote(text: failure, symbol: "exclamationmark.triangle") }
    }

    @ViewBuilder
    private var controls: some View {
        let known = info?.configured != nil
        CardDivider()
        action("Загрузить", enabled: known && info?.ready != true) { run("load") }
        CardDivider()
        action("Выгрузить", enabled: known && info?.unloaded != true) { run("unload") }
        if let info, info.canContext {
            CardDivider()
            ChoiceRow(title: "Контекст", choices: contexts(info), selected: String(info.configured ?? 0)) { value in
                if value == "custom" {
                    custom = String(info.configured ?? 8192)
                    asking = true
                } else if let size = Int(value) {
                    run("context", context: size)
                }
            }
            .disabled(busy)
        }
    }

    private func contexts(_ info: ModelRuntime.Model) -> [Choice] {
        var sizes = ModelRuntime.contexts.filter { $0 <= info.limit }
        if let now = info.configured, !sizes.contains(now) { sizes.append(now) }
        return sizes.sorted().map { Choice(String($0), $0 % 1024 == 0 ? "\($0 / 1024)K" : AnswerStats.count($0)) } + [Choice("custom", "Свой размер")]
    }

    private func action(_ title: String, enabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack {
                Text(title).foregroundStyle(enabled && !busy ? Theme.ink : Theme.subtle)
                Spacer()
            }
            .font(.system(size: RowMetrics.text))
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: RowMetrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(!enabled || busy)
    }

    private func applyCustom() {
        guard let info, let size = Int(custom.trimmingCharacters(in: .whitespaces)) else { return }
        if let reason = ModelRuntime.contextProblem(size, limit: info.limit) {
            problem = reason
            return
        }
        run("context", context: size)
    }

    private func run(_ action: String, context: Int? = nil) {
        guard !busy, context == nil || context != info?.configured else { return }
        sending = true
        problem = nil
        Haptics.tap()
        Task {
            do {
                let started = try await model.runRuntime(modelID, action: action, context: context,
                                                         expected: context == nil ? nil : info?.configured)
                if let started { runtime?.operation = started }
            } catch {
                problem = (error as? APIError)?.message ?? "Не удалось выполнить действие."
                Haptics.error()
            }
            sending = false
        }
    }
}

/// «Инструменты» модели (`ModelToolSettings.tsx`).
struct ModelToolsSection: View {
    @Environment(AppModel.self) private var model
    let modelID: String

    var body: some View {
        let config = model.modelConfig(modelID)
        let on = ModelTools.enabled(config)
        SettingsCard {
            ToggleRow(title: "Использовать инструменты", isOn: on) { set("toolCallingEnabled", $0) }
            if on {
                ForEach(ModelTools.all) { tool in
                    CardDivider()
                    ToggleRow(title: tool.label, isOn: ModelTools.allowed(config, tool.value)) { value in
                        set("toolPermissions", ModelTools.setting(model.modelConfig(modelID), tool.value, value))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.appear, value: on)
    }

    private func set(_ key: String, _ value: Any) {
        Task { await model.setModelValue(key, value, model: modelID) }
    }
}

/// «Генератор изображений» модели (`ImageGeneratorSettings.tsx`).
struct ImageGeneratorSection: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    @State private var checkpoints: [String] = []

    var body: some View {
        let value = ImageGenerator(model.modelConfig(modelID)[ImageGenerator.key])
        SettingsCard {
            ChoiceRow(title: "Источник изображений", choices: ImageGenerator.sources, selected: value.source) { source in
                save(value) {
                    $0.source = source
                    // Пустое имя сервер не принимает, а список мог ещё не прийти; запасное — как на сайте.
                    if source == "local", $0.checkpoint.isEmpty { $0.checkpoint = checkpoints.first ?? "anima_baseV10.safetensors" }
                }
            }
            if value.source == "local" {
                CardDivider()
                ChoiceRow(title: "Чекпоинт", choices: names(value.checkpoint), selected: value.checkpoint) { name in
                    save(value) { $0.checkpoint = name }
                }
            }
        }
        .animation(Theme.appear, value: value.source)
        .task { checkpoints = await model.imageCheckpoints() }
    }

    private func names(_ current: String) -> [Choice] {
        let list = checkpoints.contains(current) || current.isEmpty ? checkpoints : [current] + checkpoints
        return list.map { Choice($0, StudioModels.name($0)) }
    }

    private func save(_ value: ImageGenerator, _ change: (inout ImageGenerator) -> Void) {
        var next = value
        change(&next)
        let json = next.json
        Task { await model.setModelValue(ImageGenerator.key, json, model: modelID) }
    }
}

/// Готовые инструкции над полем «Системный промпт» (`SystemPromptEditor.tsx`): нажатие ставит, прежний текст можно вернуть.
struct PromptPresetBar: View {
    let current: String
    let onApply: (String) async -> Bool
    @State private var undo: (before: String, applied: String)?
    @State private var asked: PromptPreset?

    var body: some View {
        let active = PromptPreset.matching(current)
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PromptPreset.all) { preset in
                        Button { asked = preset } label: {
                            HStack(spacing: 5) {
                                if active?.id == preset.id { LineIcon("checkmark", size: IconSize.badge, weight: .semibold) }
                                Text(preset.title)
                            }
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                }
                .noScrollToTop()
            }
            // Чипы уходят за край экрана, а не обрезаются по карточке.
            .contentMargins(.horizontal, RowMetrics.cardInset, for: .scrollContent)
            .padding(.horizontal, -RowMetrics.cardInset)
            if let undo, undo.applied == current {
                Button("Вернуть предыдущий") {
                    let text = undo.before
                    Task { if await onApply(text) { self.undo = nil } }
                }
                .buttonStyle(PillButtonStyle())
                .transition(.opacity)
            }
        }
        .animation(Theme.appear, value: current)
        .sheet(item: $asked) { preset in
            PromptPresetSheet(preset: preset, applied: active?.id == preset.id) {
                let before = current
                Task { if await onApply(preset.prompt) { undo = (before, preset.prompt) } }
            }
        }
    }
}

private struct PromptPresetSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preset: PromptPreset
    let applied: Bool
    let onApply: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: preset.title)
            ScrollView {
                Text(preset.prompt)
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, RowMetrics.cardInset)
                    .padding(.vertical, 12)
            }
            WideButton(title: applied ? "Применён" : "Применить", symbol: "checkmark") {
                onApply()
                dismiss()
            }
            .disabled(applied)
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 12)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
    }
}

/// «Порядок и видимость» моделей в меню — общие с сайтом. Модели телефона здесь не участвуют.
struct ModelOrderPage: View {
    @Environment(AppModel.self) private var model
    @State private var items: [ModelOption] = []

    var body: some View {
        let preferences = model.pickerPreferences
        List {
            ForEach(items) { item in
                let shown = preferences.shown(item)
                HStack(spacing: 12) {
                    ModelPortrait(modelID: item.id, size: 28)
                    Text(item.name)
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(shown ? Theme.ink : Theme.subtle)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        Haptics.tap()
                        Task { await model.setModelShown(item.id, !shown) }
                    } label: {
                        IconSwap(shown ? "eye" : "eye.slash", size: IconSize.action)
                            .foregroundStyle(shown ? Theme.ink : Theme.subtle)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(shown ? "Скрыть" : "Показать")
                }
                .listRowBackground(Theme.card)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
            }
            .onMove { from, to in
                items.move(fromOffsets: from, toOffset: to)
                let ids = items.map(\.id)
                Task { await model.saveModelOrder(ids) }
            }
        }
        .environment(\.editMode, .constant(.active))
        .environment(\.defaultMinListRowHeight, RowMetrics.height)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .onAppear { items = model.arrangedModels }
        .onChange(of: model.models) { _, _ in items = model.arrangedModels }
        .accessibilityIdentifier("models.order")
    }
}

/// «Ваши данные»: резервная копия JSON, та же, что на сайте.
struct DataPage: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    @State private var importing = false
    @State private var archive: ChatArchive.Parsed?
    @State private var notice: String?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SettingsCard {
                    ToolRow(title: "Скачать JSON", symbol: "square.and.arrow.down", enabled: !busy && !model.offline) { export() }
                    CardDivider(inset: RowMetrics.textInset)
                    ToolRow(title: "Восстановить из файла", symbol: "arrow.counterclockwise", enabled: !busy && !model.offline) { importing = true }
                }
                if busy { ProgressView().tint(Theme.muted).frame(maxWidth: .infinity) }
                if let notice { SettingsNote(text: notice, symbol: failed ? "exclamationmark.triangle" : "checkmark.circle") }
            }
            .animation(Theme.appear, value: busy)
            .animation(Theme.appear, value: notice)
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.top, 8)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { read(url) }
        }
        .confirmationDialog("Импортировать копию?", isPresented: asking, titleVisibility: .visible) {
            Button("Импортировать", role: .destructive) {
                if let archive { restore(archive) }
                archive = nil
            }
            Button("Отмена", role: .cancel) { archive = nil }
        } message: {
            Text("Сессий в копии: \(archive?.chats.count ?? 0)" + (archive?.settings == nil ? "." : ". Настройки аккаунта заменятся."))
        }
    }

    private var asking: Binding<Bool> {
        Binding(get: { archive != nil }, set: { if !$0 { archive = nil } })
    }

    private func export() {
        run("Не удалось скачать копию.") {
            let url = try await model.exportArchive()
            ChatShare.present(items: [url])
            return nil
        }
    }

    private func read(_ url: URL) {
        run(ChatArchive.invalid) {
            // Копия — десятки мегабайт: читается и разбирается вне главного потока.
            archive = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try ChatArchive.read(try Data(contentsOf: url))
            }.value
            return nil
        }
    }

    private func restore(_ archive: ChatArchive.Parsed) {
        run("Не удалось восстановить копию.") {
            let count = try await model.importArchive(archive)
            return "Восстановлено сессий: \(count) из \(archive.chats.count)."
        }
    }

    private func run(_ fallback: String, _ work: @escaping () async throws -> String?) {
        guard !busy else { return }
        busy = true
        notice = nil
        Task {
            do {
                notice = try await work()
                failed = false
                Haptics.success()
            } catch {
                notice = (error as? APIError)?.message ?? fallback
                failed = true
                Haptics.error()
            }
            busy = false
        }
    }
}

/// «База удалена · Восстановить» — в окне баз знаний.
struct KnowledgeUndoBar: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        if let undo = model.knowledgeUndo {
            SettingsCard {
                HStack {
                    Text(problem ?? undo.title)
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(problem == nil ? Theme.muted : Theme.danger)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Восстановить") {
                        busy = true
                        problem = nil
                        Task {
                            do {
                                try await model.restoreKnowledge()
                                Haptics.success()
                            } catch {
                                let issue = error as? APIError
                                problem = issue?.message ?? "Не удалось восстановить."
                                Haptics.error()
                                // Восстанавливать уже нечего.
                                if issue?.status == 404, model.knowledgeUndo == undo { model.knowledgeUndo = nil }
                            }
                            busy = false
                        }
                    }
                    .font(.system(size: TextSize.note, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .disabled(busy)
                }
                .padding(.horizontal, RowMetrics.plainLeading)
            }
            .onChange(of: undo) { _, _ in problem = nil }
            .onDisappear { problem = nil }
        }
    }
}

/// Строка настроек с текстом: сохраняется по окончании ввода.
struct SettingsTextRow: View {
    let title: String
    let saved: String
    let onSave: (String) -> Void
    @State private var text = ""
    /// Сохранённое, с которого начали править.
    @State private var base = ""
    /// Отправленное: отвергнутое не уходит второй раз при закрытии страницы.
    @State private var sent: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: TextSize.caption))
                .foregroundStyle(Theme.muted)
            TextField("", text: $text, axis: .vertical)
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.ink)
                .lineLimit(1...5)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focused)
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 12)
        .onAppear {
            text = saved
            base = saved
        }
        .onChange(of: saved) { _, value in
            // Своё отправленное и возврат к прежнему после отказа ПК: набранное остаётся.
            if value == sent || (sent != nil && value == base) { return }
            if !focused { text = value }
            base = value
        }
        .onChange(of: focused) { _, on in if on { sent = nil } else { commit() } }
        .onDisappear { commit() }
    }

    private func commit() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != saved, value != sent else { return }
        sent = value
        onSave(value)
    }
}
