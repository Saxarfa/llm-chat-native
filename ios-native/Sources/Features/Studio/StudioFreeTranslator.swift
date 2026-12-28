import SwiftUI

/// «Переводчик» студии (`Translator.tsx`): любой текст между русским и английским, модель — та же, что у перевода промпта.
struct StudioFreeTranslator: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let translator: String
    let web: Bool
    let done: () -> Void

    private var work: StudioTranslationWork { model.studio.freeTranslation }
    private var entry: StudioTranslation.Request {
        StudioTranslation.Request(prompt: work.text, translator: translator, mode: "text", source: work.source)
    }
    private var limit: Int { StudioTranslation.limit(web: web) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            languages
            TextEditorCard(text: Binding(get: { work.text }, set: { value in
                guard value != work.text else { return }
                work.text = StudioText.clip(value, limit)
                work.stop()
            }), placeholder: "Текст для перевода")
            action
            if work.text.utf16.count > limit { SettingsNote(text: "Сократите текст до \(limit) символов.") }
            if let failure = work.failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
            if let result = work.result { answer(result).transition(.opacity) }
        }
        .animation(Theme.appear, value: work.result == nil)
        .animation(Theme.appear, value: work.busy)
        .animation(Theme.appear, value: work.failure)
        .animation(Theme.appear, value: work.source)
        .onChange(of: translator, initial: true) { _, _ in work.settle(for: entry) }
    }

    private var languages: some View {
        HStack(spacing: 12) {
            Text(Self.name(work.source)).contentTransition(.interpolate).frame(maxWidth: .infinity)
            SmallIconButton(symbol: "arrow.left.arrow.right", label: "Поменять языки местами") { swapLanguages() }
            Text(Self.name(entry.target)).contentTransition(.interpolate).frame(maxWidth: .infinity)
        }
        .font(.system(size: TextSize.body, weight: .medium))
    }

    @ViewBuilder
    private var action: some View {
        if work.busy {
            HStack {
                MoonIndicator(size: 18)
                WaveText(text: "Перевожу…", size: 15, color: Theme.muted)
                Spacer()
                Button("Отмена") { work.stop() }
            }
        } else {
            WideButton(title: web ? "Открыть Google" : "Перевести", symbol: web ? "arrow.up.right" : "character.bubble") {
                Keyboard.hide()
                if web {
                    if let url = StudioTranslation.googleURL(work.text, source: work.source, target: entry.target) { openURL(url) }
                } else {
                    let studio = model.studio
                    work.start(entry, failed: "Не удалось перевести текст. Попробуйте ещё раз.") { try await studio.translate($0) }
                }
            }
            .disabled(work.text.utf16.count > limit || work.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private func answer(_ result: String) -> some View {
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
            if work.source == "ru" {
                Button("Добавить в промпт") {
                    studio.addTriggers(result)
                    done()
                }
                .disabled(!fits(result, after: studio.draft.prompt.utf16.count + 2))
                Button("Заменить промпт") {
                    studio.edit { $0.prompt = result }
                    done()
                }
                .disabled(!fits(result, after: 0))
            }
        }
        .font(.system(size: TextSize.note, weight: .medium))
        .frame(minHeight: 44)
    }

    private func fits(_ result: String, after used: Int) -> Bool {
        model.studio.ready && !model.studio.switching && used + result.utf16.count <= 16_000
    }

    private static func name(_ language: String) -> String { language == "ru" ? "Русский" : "Английский" }

    /// Перевод становится исходным текстом: так проверяют его обратным переводом.
    private func swapLanguages() {
        Haptics.tap()
        work.source = entry.target
        if let result = work.result { work.text = result }
        work.stop()
    }
}
