import SwiftUI

struct StudioTranslationPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var catalog: StudioTranslation?
    @State private var translator = ""
    @State private var request: StudioTranslation.Request?
    @State private var result: String?
    @State private var translated: StudioTranslation.Request?
    @State private var failure: String?
    @State private var attempt = 0

    private var key: String {
        "llm.studioTranslationModel.v1.\(model.serverURL?.absoluteString ?? "").\(model.user?.id ?? 0)"
    }
    private var current: StudioTranslation.Request {
        StudioTranslation.Request(prompt: model.studio.draft.prompt, translator: translator)
    }

    var body: some View {
        VStack(spacing: 8) {
            SheetHeader(title: "Промпт на английский", busy: catalog == nil && failure == nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(current.prompt).textSelection(.enabled)
                    if let catalog {
                        controls(catalog)
                    } else if failure != nil {
                        Button("Повторить") { attempt += 1 }
                    }
                    if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
                    if let result, translated == current {
                        SectionCaption(text: "Английский промпт")
                        Text(result).textSelection(.enabled)
                        WideButton(title: "Использовать промпт", symbol: "checkmark") {
                            guard translated == current else { return }
                            model.studio.edit { $0.prompt = result }
                            dismiss()
                        }
                        .disabled(!model.studio.ready || model.studio.switching || result.count > 16_000)
                        Button("Скопировать") { UIPasteboard.general.string = result }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
        }
        .foregroundStyle(Theme.ink)
        .task(id: attempt) { await load() }
        .task(id: request) { if let request { await translate(request) } }
        .onChange(of: current) { _, _ in
            guard catalog != nil else { return }
            request = nil
            result = nil
            failure = nil
        }
    }

    @ViewBuilder
    private func controls(_ catalog: StudioTranslation) -> some View {
        let web = catalog.web(translator)
        let limit = web ? 5000 : 12000
        Picker("Модель перевода", selection: $translator) {
            ForEach(catalog.options) { item in Text(item.label).tag(item.id) }
        }
        .tint(Theme.ink)
        .onChange(of: translator) { _, value in
            if model.preview == nil { UserDefaults.standard.set(value, forKey: key) }
        }
        if request != nil {
            HStack {
                AtomIndicator(size: 18, orbits: true)
                WaveText(text: "Перевожу…", size: 15, color: Theme.muted)
                Spacer()
                Button("Отмена") { request = nil }
            }
        } else {
            WideButton(title: web ? "Открыть Google" : "На английский", symbol: web ? "arrow.up.right" : "character.bubble") {
                if web {
                    if let url = StudioTranslation.googleURL(current.prompt) { openURL(url) }
                } else { request = current }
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

    private func translate(_ entry: StudioTranslation.Request) async {
        result = nil
        failure = nil
        do {
            guard let api = model.api else { throw APIError.unreachable }
            let body = entry.body(settings: model.settings, serverURL: model.serverURL)
            let json = try await api.json("/api/translate", method: "POST", body: body, timeout: 185)
            guard !Task.isCancelled, request == entry, current == entry else { return }
            guard let text = ChatConfig.text(json["text"]) else { throw APIError(status: 0, message: "Модель вернула пустой перевод.") }
            translated = entry
            result = text
        } catch {
            guard !Task.isCancelled, request == entry, current == entry else { return }
            failure = (error as? APIError)?.message ?? "Не удалось перевести промпт."
        }
        request = nil
    }
}
