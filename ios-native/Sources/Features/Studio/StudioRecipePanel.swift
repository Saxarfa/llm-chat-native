import SwiftUI

/// «Сохранить как пресет», «Обновить» и «Переименовать» — окно пресета сайта (`StudioRecipes.tsx`).
struct StudioRecipePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editor: StudioRecipeEditor
    @State private var failure: String?
    @FocusState private var naming: Bool

    init(editor: StudioRecipeEditor) {
        _editor = State(initialValue: editor)
    }

    var body: some View {
        let busy = model.studio.recipeBusy
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: editor.title, busy: busy)
                Group {
                    SettingsCard {
                        TextField("Название", text: Binding(get: { editor.name },
                                                            set: { editor.name = StudioText.clip($0, StudioRecipeEditor.nameLimit) }))
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.ink)
                            .focused($naming)
                            .submitLabel(.done)
                            .padding(.horizontal, RowMetrics.plainLeading)
                            .frame(minHeight: RowMetrics.height)
                            .accessibilityIdentifier("studio.recipe.name")
                    }
                    if editor.savesValues {
                        summary
                        seed
                    }
                    if let text = failure ?? editor.problem {
                        SettingsNote(text: text, symbol: "exclamationmark.circle")
                    }
                }
                .disabled(busy)
                .padding(.horizontal, RowMetrics.cardInset)
            }
            .animation(Theme.appear, value: editor.fixed)
            .animation(Theme.appear, value: failure ?? editor.problem)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        // Кнопка стоит над клавиатурой, а не под ней; строки под ней размыты, а не срезаны.
        .softEdgeBar(edge: .bottom, tint: Theme.canvas) {
            Button(editor.action) { save() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || !editor.canSave)
                .accessibilityIdentifier("studio.recipe.save")
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.vertical, 10)
        }
        .interactiveDismissDisabled(busy)
        .onAppear { if editor.mode != .update { naming = true } }
        .onChange(of: editor.name) { _, _ in failure = nil }
    }

    private var summary: some View {
        let values = editor.values
        return SettingsCard {
            ValueRow(title: "Чекпоинт", value: StudioModels.name(values.model))
            CardDivider()
            ValueRow(title: "Размер", value: "\(values.width) × \(values.height)")
            CardDivider()
            ValueRow(title: "Шаги", value: "\(values.steps) · CFG \(values.cfg.formatted(.number.precision(.fractionLength(0...2))))")
            if !values.loras.isEmpty {
                CardDivider()
                ValueRow(title: "LoRA", value: String(values.loras.count))
            }
        }
    }

    private var seed: some View {
        SettingsCard {
            ToggleRow(title: "Сохранить фиксированный seed", isOn: editor.fixed) { editor.fixed = $0 }
            if editor.fixed {
                CardDivider()
                TextField("Seed", text: Binding(get: { editor.seed }, set: { editor.seed = StudioText.clip($0, 16) }))
                    .keyboardType(.numberPad)
                    .font(.system(size: RowMetrics.text).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, RowMetrics.plainLeading)
                    .frame(minHeight: RowMetrics.height)
            }
        }
    }

    private func save() {
        naming = false
        failure = nil
        Task {
            do {
                try await model.studio.saveRecipe(editor)
                Haptics.success()
                dismiss()
            } catch {
                Haptics.error()
                failure = (error as? APIError)?.message ?? "Не удалось сохранить пресет. Повторите попытку."
            }
        }
    }
}
