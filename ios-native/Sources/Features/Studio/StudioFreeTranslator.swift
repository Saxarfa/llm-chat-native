import SwiftUI

/// «Переводчик» студии (`Translator.tsx`): любой текст между русским и английским, модель — та же, что у перевода промпта.
struct StudioFreeTranslator: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let translator: String
    let web: Bool
    let done: () -> Void
    @State private var source = "ru"
    @State private var text = ""
    @State private var result = ""
    @State private var request: StudioTranslation.Request?
    @State private var failure: String?

    private var entry: StudioTranslation.Request {
        StudioTranslation.Request(prompt: text, translator: translator, mode: "text", source: source)
    }
    private var limit: Int { StudioTranslation.limit(web: web) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            languages
            TextEditorCard(text: Binding(get: { text }, set: { value in
                guard value != text else { return }
                text = StudioText.clip(value, limit)
                clear()
            }), placeholder: "Текст для перевода")
            action
            if text.utf16.count > limit { SettingsNote(text: "Сократите текст до \(limit) символов.") }
            if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
            if !result.isEmpty { answer.transition(.opacity) }
        }
        .animation(Theme.appear, value: result.isEmpty)
        .animation(Theme.appear, value: request == nil)
        .animation(Theme.appear, value: failure)
        .animation(Theme.appear, value: source)
        .task(id: request) { if let request { await translate(request) } }
        .onChange(of: translator) { _, _ in clear() }
    }

    private var languages: some View {
        HStack(spacing: 12) {
            Text(Self.name(source)).contentTransition(.interpolate).frame(maxWidth: .infinity)
            SmallIconButton(symbol: "arrow.left.arrow.right", label: "Поменять языки местами") { swapLanguages() }
            Text(Self.name(entry.target)).contentTransition(.interpolate).frame(maxWidth: .infinity)
        }
        .font(.system(size: TextSize.body, weight: .medium))
    }

    @ViewBuilder
    private var action: some View {
        if request != nil {
            HStack {
                AtomIndicator(size: 18, orbits: true)
                WaveText(text: "Перевожу…", size: 15, color: Theme.muted)
                Spacer()
                Button("Отмена") { request = nil }
            }
        } else {
            WideButton(title: web ? "Открыть Google" : "Перевести", symbol: web ? "arrow.up.right" : "character.bubble") {
                Keyboard.hide()
                if web {
                    if let url = StudioTranslation.googleURL(text, source: source, target: entry.target) { openURL(url) }
                } else {
                    result = ""
                    failure = nil
                    request = entry
                }
            }
            .disabled(text.utf16.count > limit || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private var answer: some View {
        let studio = model.studio
        Text(result)
            .font(.system(size: TextSize.reading))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        HStack(spacing: 16) {
            Button("Скопировать") {
                UIPasteboard.general.string = result
                Haptics.success()
            }
            if source == "ru" {
                Button("Добавить в промпт") {
                    studio.addTriggers(result)
                    done()
                }
                .disabled(!fits(studio.draft.prompt.utf16.count + 2))
                Button("Заменить промпт") {
                    studio.edit { $0.prompt = result }
                    done()
                }
                .disabled(!fits(0))
            }
        }
        .font(.system(size: TextSize.note, weight: .medium))
        .frame(minHeight: 44)
    }

    private func fits(_ used: Int) -> Bool {
        model.studio.ready && !model.studio.switching && used + result.utf16.count <= 16_000
    }

    private static func name(_ language: String) -> String { language == "ru" ? "Русский" : "Английский" }

    private func clear() {
        request = nil
        result = ""
        failure = nil
    }

    /// Перевод становится исходным текстом: так проверяют его обратным переводом.
    private func swapLanguages() {
        Haptics.tap()
        source = entry.target
        if !result.isEmpty { text = result }
        clear()
    }

    private func translate(_ asked: StudioTranslation.Request) async {
        do {
            let value = try await model.studio.translate(asked)
            guard !Task.isCancelled, request == asked, entry == asked else { return }
            result = value
        } catch {
            guard !Task.isCancelled, request == asked, entry == asked else { return }
            failure = (error as? APIError)?.message ?? "Не удалось перевести текст. Попробуйте ещё раз."
        }
        request = nil
    }
}
