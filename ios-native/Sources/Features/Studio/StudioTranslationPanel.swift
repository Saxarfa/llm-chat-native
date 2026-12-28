import SwiftUI

struct StudioTranslationPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var catalog: StudioTranslation?
    @State private var translator = ""
    /// Не загрузился список моделей.
    @State private var failure: String?
    @State private var attempt = 0

    private var work: StudioTranslationWork { model.studio.promptTranslation }

    private var key: String {
        "llm.studioTranslationModel.v1.\(model.serverURL?.absoluteString ?? "").\(model.user?.id ?? 0)"
    }
    private var current: StudioTranslation.Request {
        StudioTranslation.Request(prompt: model.studio.draft.prompt, translator: translator)
    }
    private var hasPrompt: Bool { !current.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            SheetHeader(title: "Перевод", busy: catalog == nil && failure == nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let catalog {
                        picker(catalog)
                    }
                    if hasPrompt {
                        SectionCaption(text: "Промпт на английский")
                        card(current.prompt)
                        if let catalog { controls(catalog) }
                    }
                    if let failure = failure ?? work.failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
                    if catalog == nil, failure != nil {
                        WideButton(title: "Повторить", symbol: "arrow.clockwise") { attempt += 1 }
                    }
                    if let result = work.result, work.asked == current {
                        SectionCaption(text: "Английский промпт")
                        card(result)
                        WideButton(title: "Использовать промпт", symbol: "checkmark") {
                            guard work.asked == current else { return }
                            model.studio.edit { $0.prompt = result }
                            dismiss()
                        }
                        .disabled(!model.studio.ready || model.studio.switching || result.count > 16_000)
                        WideButton(title: "Скопировать", symbol: "doc.on.doc") { UIPasteboard.general.string = result }
                    }
                    if let catalog {
                        SectionCaption(text: "Переводчик")
                        StudioFreeTranslator(translator: translator, web: catalog.web(translator), done: { dismiss() })
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, RowMetrics.cardInset)
                .animation(Theme.appear, value: catalog == nil)
                .animation(Theme.appear, value: work.busy)
                .animation(Theme.appear, value: work.result == nil)
                .animation(Theme.appear, value: failure ?? work.failure)
            }
        }
        .foregroundStyle(Theme.ink)
        .scrollDismissesKeyboard(.interactively)
        .task(id: attempt) { await load() }
        // Пока список моделей не пришёл, переводчик неизвестен: сверять не с чем.
        .onChange(of: current) { _, now in if catalog != nil { work.settle(for: now) } }
    }

    private func card(_ text: String) -> some View {
        SettingsCard {
            Text(text)
                .font(.system(size: TextSize.reading))
                .textSelection(.enabled)
                .padding(.horizontal, RowMetrics.plainLeading)
                .padding(.vertical, 14)
        }
    }

    private func picker(_ catalog: StudioTranslation) -> some View {
        SettingsCard {
            ChoiceRow(title: "Модель", choices: catalog.options, selected: translator) { value in
                translator = value
                if model.preview == nil { UserDefaults.standard.set(value, forKey: key) }
            }
        }
    }

    @ViewBuilder
    private func controls(_ catalog: StudioTranslation) -> some View {
        let web = catalog.web(translator)
        let limit = StudioTranslation.limit(web: web)
        if work.busy {
            HStack {
                MoonIndicator(size: 18)
                WaveText(text: "Перевожу…", size: 15, color: Theme.muted)
                Spacer()
                Button("Отмена") { work.stop() }
            }
        } else {
            WideButton(title: web ? "Открыть Google" : "На английский", symbol: web ? "arrow.up.right" : "character.bubble") {
                if web {
                    if let url = StudioTranslation.googleURL(current.prompt) { openURL(url) }
                } else {
                    let studio = model.studio
                    work.start(current, failed: "Не удалось перевести промпт.") { try await studio.translate($0) }
                }
            }
            .disabled(current.prompt.utf16.count > limit || current.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if current.prompt.utf16.count > limit { SettingsNote(text: "Сократите промпт до \(limit) символов.") }
        }
    }

    private func load() async {
        failure = nil
        do {
            guard let api = model.api else { throw APIError.unreachable }
            let json = try await api.json("/api/translation/models")
            guard !Task.isCancelled else { return }
            let prefs = ModelPickerPreferences(model.settings.shared["modelPicker"])
            let options = prefs.visible(model.models, query: "")
            let value = StudioTranslation(json: json, models: options, preferred: UserDefaults.standard.string(forKey: key),
                                          active: model.activeModelID)
            catalog = value
            translator = value.initial
        } catch {
            if !Task.isCancelled { failure = (error as? APIError)?.message ?? "Не удалось загрузить переводчики." }
        }
    }
}
