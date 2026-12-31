import SwiftUI

/// «Картинки» в правке актёра — вкладка `images` в `Workspace.tsx`.
struct ActorImagesSection: View {
    @Environment(AppModel.self) private var model
    @Binding var images: ActorImages
    /// «Свой размер» остаётся выбранным и тогда, когда числа совпали с готовым форматом.
    @State private var custom = false
    @State private var picking = false

    var body: some View {
        let studio = model.studio
        SectionCaption(text: "Картинки")
        if studio.config?.online == false || studio.configCheckFailed {
            SettingsNote(text: "ComfyUI недоступен", symbol: "exclamationmark.triangle")
        }
        SettingsCard {
            ChoiceRow(title: "Чекпоинт", choices: checkpoints, selected: images.model) { images.model = $0 }
            CardDivider()
            ChoiceRow(title: "Размер", choices: ActorImages.sizes, selected: isCustom ? "custom" : images.size, onSelect: pick)
            if isCustom {
                let step = Double(StudioModels.alignment(images.model))
                CardDivider()
                number("Ширина", key: "width", 256, 4096, step, value: Double(images.width)) { images.width = Int($0) }
                CardDivider()
                number("Высота", key: "height", 256, 4096, step, value: Double(images.height)) { images.height = Int($0) }
            }
            CardDivider()
            number("Шаги", key: "steps", 1, 80, 1, value: Double(images.steps)) { images.steps = Int($0) }
            CardDivider()
            number("CFG", key: "cfg", 0, 20, 0.1, value: images.cfg) { images.cfg = $0 }
            CardDivider()
            ChoiceRow(title: "Семплер", choices: samplers, selected: images.sampler) { images.sampler = $0 }
        }
        .animation(Theme.appear, value: isCustom)
        .task { await studio.refreshConfig() }
        SectionCaption(text: "Seed")
        SettingsCard {
            ToggleRow(title: "Случайный", isOn: images.seed == -1) { images.seed = $0 ? -1 : Int.random(in: 0...4_294_967_295) }
            if images.seed != -1 {
                CardDivider()
                TextField("Seed", text: Binding(get: { String(images.seed) }, set: { images.seed = Int($0.filter(\.isNumber)) ?? 0 }))
                    .keyboardType(.numberPad)
                    .font(.system(size: TextSize.body).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, RowMetrics.plainLeading)
                    .frame(minHeight: 52)
            }
        }
        SectionCaption(text: "Негативный промпт")
        ActorText(text: $images.negative, height: 110)
        SectionCaption(text: images.loras.isEmpty ? "LoRA" : "LoRA: \(images.loras.count)")
        SettingsCard {
            ForEach(images.loras) { lora in
                LoraStrengthRow(lora: lora, remove: { images.loras.removeAll { $0.name == lora.name } }) { changed in
                    if let index = images.loras.firstIndex(where: { $0.name == lora.name }) { images.loras[index] = changed }
                }
                CardDivider()
            }
            ToolRow(title: "Добавить LoRA", symbol: "plus", enabled: images.loras.count < 8) { picking = true }
        }
        .sheet(isPresented: $picking) { ActorLoraPicker(loras: $images.loras) }
    }

    private var isCustom: Bool { custom || !StudioFormat.all.contains { $0.value == images.size } }

    private func pick(_ size: String) {
        custom = size == "custom"
        guard let format = StudioFormat.all.first(where: { $0.value == size }) else { return }
        images.width = format.width
        images.height = format.height
    }

    private var checkpoints: [Choice] {
        let known = model.studio.config?.models ?? []
        return ([images.model].filter { !known.contains($0) } + known).map { Choice($0, StudioModels.name($0)) }
    }

    private var samplers: [Choice] {
        let known = model.studio.config?.samplers ?? []
        return ([images.sampler].filter { !known.contains($0) } + known).map { Choice($0, $0) }
    }

    private func number(_ title: String, key: String, _ least: Double, _ most: Double, _ step: Double, value: Double,
                        set: @escaping (Double) -> Void) -> some View {
        ParameterRow(spec: ParameterSpec(key: "image." + key, label: title, min: least, max: most, step: step), value: value) { next in
            set(step >= 1 ? next.rounded() : next)
        }
    }
}

private struct ActorLoraPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var loras: [StudioLora]
    @State private var query = ""

    var body: some View {
        let studio = model.studio
        let rows = studio.catalog.filter { query.isEmpty || "\($0.title) \($0.name)".localizedCaseInsensitiveContains(query) }
        VStack(spacing: 0) {
            SheetBar(title: "LoRA", symbol: "xmark", label: "Закрыть", action: { dismiss() }) { EmptyView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    TextField("Найти LoRA", text: $query)
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    if let error = studio.lorasError {
                        SettingsNote(text: error, symbol: "exclamationmark.triangle")
                    } else if rows.isEmpty, studio.lorasLoading {
                        ProgressView().tint(Theme.muted).frame(maxWidth: .infinity).padding(.top, 40)
                    } else if rows.isEmpty {
                        SettingsNote(text: query.isEmpty ? "В ComfyUI нет LoRA." : "LoRA не найдена.")
                    }
                    if !rows.isEmpty {
                        SettingsCard {
                            ForEach(rows) { entry in
                                if entry.id != rows.first?.id { CardDivider() }
                                row(entry)
                            }
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task { await studio.loadLoras() }
    }

    private func row(_ entry: LoraEntry) -> some View {
        let selected = loras.contains { $0.name == entry.name }
        return Button {
            Haptics.tap()
            if selected { loras.removeAll { $0.name == entry.name } } else { loras.append(StudioLora(name: entry.name)) }
        } label: {
            HStack(spacing: 12) {
                Text(entry.title).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 8)
                if selected { SelectedMark() }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(!selected && loras.count >= 8)
    }
}
