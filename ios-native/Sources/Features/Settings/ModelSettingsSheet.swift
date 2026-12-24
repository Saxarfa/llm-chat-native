import SwiftUI

/// «Настройки модели» — значения для всех чатов с моделью (`model_configs` на ПК, как
/// «Профиль модели» на сайте). Открывается кнопкой в шапке чата (модель чата) и из «Моделей
/// на телефоне» (любая скачанная). Веб-поиск, память и базы знаний — в меню «+» у поля ввода.
struct ModelSettingsSheet: View {
    @Environment(AppModel.self) private var model
    /// `nil` — модель открытого чата.
    var modelID: String? = nil

    var body: some View {
        let id = modelID ?? model.activeModelID
        VStack(spacing: 0) {
            SheetHeader(title: "Настройки модели", subtitle: model.settings.modelName(id))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ModelParameters(modelID: id)
                }
                .id(id)
                .padding(.horizontal, RowMetrics.plainLeading)
                .padding(.bottom, 32)
                // Без «нажатия по пустому месту»: оно срабатывало и от нажатия по полю ввода
                // и сразу прятало клавиатуру. Клавиатура уходит, если потянуть список.
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("model.settings")
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .settingsNotice()
    }
}

/// Ошибка сохранения — одно и то же окно для шторок параметров и настроек.
extension View {
    func settingsNotice() -> some View {
        modifier(SettingsNoticeAlert())
    }
}

private struct SettingsNoticeAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert("Не сохранилось", isPresented: Binding(
            get: { model.settingsNotice != nil },
            set: { if !$0 { model.settingsNotice = nil } }
        )) {
            Button("Понятно", role: .cancel) { model.settingsNotice = nil }
        } message: {
            Text(model.settingsNotice ?? "")
        }
    }
}

/// Все параметры ответа модели: у моделей картинок — свои (Nano Banana, Omni), у остальных —
/// рассуждения, контекст (у моделей телефона), числа и инструкция. Встраивается и в окно
/// «Настройки модели», и прямо в страницу модели в настройках.
struct ModelParameters: View {
    let modelID: String
    /// Страница модели показывает инструкцию отдельным разделом выше — здесь её тогда нет.
    var showsInstruction = true

    var body: some View {
        if ChatParameters.isNano(modelID) {
            NanoParameters(modelID: modelID)
        } else {
            TextParameters(modelID: modelID, showsInstruction: showsInstruction)
        }
    }
}

/// Текстовые модели: рассуждения, контекст (у моделей телефона), числовые параметры, инструкция.
private struct TextParameters: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    var showsInstruction = true
    @State private var advanced = false
    @State private var instruction = false
    @State private var tools = false
    @State private var generator = false
    @State private var confirmReset = false

    var body: some View {
        let config = model.modelConfig(modelID)
        let saved = model.savedModelValues(modelID)
        let onPhone = PhoneModelID.isPhone(modelID)
        // У моделей телефона показываются все параметры выборки llama.cpp, включая Presence и Frequency penalty.
        let specs = ChatParameters.allSpecs(for: modelID, onPhone: onPhone)
            .map { ChatParameters.spec($0, for: modelID) }
        let main = specs.filter { ChatParameters.mainKeys.contains($0.key) }
        let rest = specs.filter { !ChatParameters.mainKeys.contains($0.key) }
        // У моделей телефона рассуждения по умолчанию выключены: они заметно замедляют ответ.
        let thinkingOn = (config["thinking"] as? Bool) ?? !onPhone
        let file = PhoneModelID.file(of: modelID)
        let phoneThinking = model.phone.infos[file]?.thinking

        if onPhone {
            SettingsCard {
                if phoneThinking?.canToggle == true {
                    ToggleRow(title: "Рассуждения",
                              isOn: thinkingOn) { value in
                        set("thinking", value)
                    }
                    if thinkingOn {
                        CardDivider()
                        reasoningLimit(config)
                    }
                } else if phoneThinking == .always {
                    reasoningLimit(config)
                } else {
                    Text(phoneThinking == nil ? "Читаю сведения о модели…" : "Эта модель не умеет рассуждать перед ответом.")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .task { await model.phone.loadInfo(file) }
            PhoneContextSection(modelID: modelID)
            PhoneAbilitiesSection(modelID: modelID)
        } else if let reasoning = model.settings.reasoning(modelID) {
            SettingsCard {
                switch reasoning {
                case .toggle:
                    ToggleRow(title: "Рассуждения",
                              isOn: thinkingOn) { value in
                        set("thinking", value)
                    }
                case .levels(let levels):
                    ChoiceRow(title: "Рассуждения", choices: levels,
                              selected: ChatParameters.level(modelID, config: config)) { value in
                        set("reasoning_strength", value)
                    }
                }
            }
        }


        if !onPhone, ChatConfig.group(of: modelID) == .local { ModelRuntimeSection(modelID: modelID) }

        if !main.isEmpty {
            SectionCaption(text: "Ответ")
            SettingsCard {
                ForEach(Array(main.enumerated()), id: \.element.id) { index, spec in
                    if index > 0 { CardDivider() }
                    row(spec, config: config, saved: saved)
                }
            }
        }

        if !rest.isEmpty {
            DisclosureHeader(title: "Расширенные параметры", open: $advanced)
            if advanced {
                SettingsCard {
                    ForEach(Array(rest.enumerated()), id: \.element.id) { index, spec in
                        if index > 0 { CardDivider() }
                        row(spec, config: config, saved: saved)
                    }
                }
                .transition(.opacity)
            }
        }

        if !onPhone {
            DisclosureHeader(title: "Инструменты", open: $tools)
                .onAppear { if model.preview == .modelTools { tools = true } }
            if tools { ModelToolsSection(modelID: modelID).transition(.opacity) }
            DisclosureHeader(title: "Генератор изображений", open: $generator)
            if generator { ImageGeneratorSection(modelID: modelID).transition(.opacity) }
        }

        if showsInstruction {
            DisclosureHeader(title: "Инструкция модели", open: $instruction)
        }
        if showsInstruction && instruction {
            PromptPresetBar(current: ChatConfig.text(config["systemPrompt"]) ?? "") { text in
                await model.saveModelInstruction(text, model: modelID)
            }
            SettingsCard {
                InstructionEditor(placeholder: "Системный промпт",
                                  saved: ChatConfig.text(config["systemPrompt"]) ?? "") { text in
                    await model.saveModelInstruction(text, model: modelID)
                }
            }
            .transition(.opacity)
        }

        if specs.contains(where: { saved[$0.key] != nil }) {
            Button {
                confirmReset = true
            } label: {
                Label("Вернуть значения по умолчанию", systemImage: "arrow.uturn.backward")
                    .font(.system(size: TextSize.note, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
            .buttonStyle(PressScaleStyle())
            .padding(.top, 6)
            .confirmationDialog("Вернуть значения по умолчанию?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Вернуть", role: .destructive) {
                    Task { await model.resetModelValues(specs.map(\.key), model: modelID) }
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    /// Сколько токенов модель телефона рассуждает, прежде чем перейти к ответу.
    private func reasoningLimit(_ config: [String: Any]) -> some View {
        let limit = Int(ChatParameters.number(config[PhoneSampling.reasoningKey]) ?? 0)
        let choices = [Choice("0", "Без предела")] + PhoneSampling.reasoningChoices.map { Choice(String($0), "\($0) токенов") }
        return ChoiceRow(title: "Предел рассуждений", choices: choices, selected: String(limit)) { value in
            set(PhoneSampling.reasoningKey, value == "0" ? nil : Int(value))
        }
    }

    private func row(_ spec: ParameterSpec, config: [String: Any], saved: [String: Any]) -> some View {
        ParameterRow(spec: spec, value: ChatParameters.number(config[spec.key]) ?? spec.fallback ?? spec.min,
                     changed: saved[spec.key] != nil,
                     changedLabel: "Своё значение",
                     onCommit: { value in set(spec.key, ChatParameters.stored(value, spec: spec)) },
                     onReset: { set(spec.key, nil) })
    }

    private func set(_ key: String, _ value: Any?) {
        Task { await model.setModelValue(key, value, model: modelID) }
    }
}

/// Контекст модели телефона, сжатие его кэша и сколько памяти всё вместе займёт.
private struct PhoneContextSection: View {
    @Environment(AppModel.self) private var model
    let modelID: String

    var body: some View {
        let phone = model.phone
        let file = PhoneModelID.file(of: modelID)
        let plan = phone.plan(file)
        let setting = phone.contextSetting(file)
        let sizes = phone.contextChoices(file)
        let kv = phone.kvSetting(file)
        let auto = Choice("auto", setting == nil ? "Авто · \(Self.tokens(plan.context))" : "Авто")

        SectionCaption(text: "Память")
        SettingsCard {
            ChoiceRow(title: "Контекст", choices: [auto] + sizes.map { Choice(String($0), Self.tokens($0)) },
                      selected: setting.map { String(min($0, sizes.last ?? $0)) } ?? "auto") { value in
                phone.clearSafe(file)
                Task { await model.setModelValue(PhoneModels.contextKey, Int(value), model: modelID) }
            }
            CardDivider()
            ChoiceRow(title: "KV-кэш", choices: PhoneKV.allCases.map { kind in
                Choice(kind.rawValue, kind == .auto && kv == .auto ? "Авто · \(plan.cache.title)" : kind.title)
            }, selected: kv.rawValue) { value in
                Task { await model.setModelValue(PhoneKV.key, value == PhoneKV.auto.rawValue ? nil : value, model: modelID) }
            }
        }
        if plan.reduced {
            SettingsNote(text: "Контекст уменьшен до \(Self.tokens(plan.context)): в прошлый раз приложение закрылось.",
                         symbol: "exclamationmark.triangle")
        }
        if let item = phone.installed.first(where: { $0.file == file }) {
            let outlook = phone.outlook(item)
            let pair = Self.pair(outlook.need, phone.limits)
            SettingsNote(text: "Нужно около \(PhoneMemory.gigabytes(pair.need)) из \(PhoneMemory.gigabytes(pair.limit))"
                         + (outlook.fit == .tooBig ? " — памяти может не хватить." : "."),
                         symbol: outlook.fit == .tooBig ? "exclamationmark.triangle" : "memorychip")
        }
    }

    /// Пределов два — показывается тот, до которого ближе.
    private static func pair(_ need: PhoneMemory.Need, _ limits: PhoneMemory.Limits) -> (need: Int64, limit: Int64) {
        let app = need.app(limits.weightsCounted)
        let closer = limits.app > 0 && limits.metal > 0 && Double(app) / Double(limits.app) > Double(need.total) / Double(limits.metal)
        return closer || limits.metal == 0 ? (app, limits.app) : (need.total, limits.metal)
    }

    static func tokens(_ count: Int) -> String {
        count >= 1024 ? "\(count / 1024)K" : String(count)
    }
}

/// Зрение (проектор картинок рядом с моделью) и ускорение MTP (голова в самом файле модели).
private struct PhoneAbilitiesSection: View {
    @Environment(AppModel.self) private var model
    let modelID: String

    var body: some View {
        let phone = model.phone
        let file = PhoneModelID.file(of: modelID)
        let hasMTP = phone.infos[file]?.hasMTP == true
        let sees = phone.visionFile(for: file) != nil
        let item = phone.installed.first { $0.file == file }
        let fetching = phone.downloads[PhoneModels.visionKey(for: file)] != nil

        SectionCaption(text: "Умения")
        SettingsCard {
            if PhoneToolFormat.detect(phone.infos[file]?.chatTemplate) != nil {
                ToggleRow(title: "Инструменты",
                          isOn: (model.modelConfig(modelID)[PhoneToolbox.key] as? Bool) ?? true) { value in
                    Task { await model.setModelValue(PhoneToolbox.key, value, model: modelID) }
                }
                CardDivider()
            }
            if hasMTP {
                ToggleRow(title: "Ускорение MTP",
                          isOn: (model.modelConfig(modelID)["mtp"] as? Bool) ?? true) { value in
                    Task { await model.setModelValue("mtp", value, model: modelID) }
                }
                CardDivider()
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Зрение")
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.ink)
                    Text(sees ? "Видит картинки из вопроса" : fetching ? "Скачиваю файл зрения…" : "Понимает только текст")
                        .font(.system(size: TextSize.caption))
                        .foregroundStyle(Theme.subtle)
                }
                Spacer(minLength: 8)
                if sees {
                    SelectedMark()
                } else if fetching {
                    ProgressView().controlSize(.small).tint(Theme.muted)
                } else if let item, item.repo != nil {
                    Button("Добавить") {
                        Haptics.tap()
                        Task { await phone.addVision(for: item) }
                    }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityIdentifier("phone.vision.add")
                }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: 58)
        }
    }
}

/// Модели картинок AI Studio (Nano Banana, Omni): как `NanoChatParameters.tsx`.
private struct NanoParameters: View {
    @Environment(AppModel.self) private var model
    let modelID: String

    private struct Sample {
        let spec: ParameterSpec
        /// Значение модели, пока параметр не меняли (−1 у длины — «максимум»).
        let fallback: Double
    }

    private static func samples(for model: String) -> [Sample] {
        let sampling = ChatParameters.nanoSampling(model)
        var result: [Sample] = []
        if sampling.temperature, let spec = ChatParameters.nanoSpecs["nano_temperature"] {
            result.append(Sample(spec: spec, fallback: 1))
        }
        if sampling.topP, let spec = ChatParameters.nanoSpecs["nano_top_p"] {
            result.append(Sample(spec: spec, fallback: 0.95))
        }
        if sampling.textLimits, let spec = ChatParameters.nanoSpecs["nano_max_output_tokens"] {
            result.append(Sample(spec: spec, fallback: -1))
        }
        return result
    }

    private static func list(_ value: Any?) -> [String]? {
        let items = (value as? [Any])?.compactMap { $0 as? String } ?? []
        return items.isEmpty ? nil : items
    }

    var body: some View {
        let config = model.modelConfig(modelID)
        let entry = model.imageCatalog[modelID] ?? [:]
        let features = ChatConfig.dict(entry["features"])
        let ratios = Self.list(entry["aspect_ratios"]) ?? ["auto"]
        let imageTask = ChatParameters.isOmni(modelID) ? "auto" : (config["nano_image_task"] as? String ?? "auto")
        let upscale = imageTask == "upscale"
        let available = Self.list(entry["image_sizes"]) ?? ["1K"]
        let sizes = upscale ? available.filter { ["2K", "4K", "8K"].contains($0) } : available
        let savedRatio = (config["nano_aspect_ratio"] as? String) ?? ""
        let ratio = ratios.contains(savedRatio) ? savedRatio : "auto"
        let savedSize = (config["nano_image_size"] as? String) ?? ""
        let size = sizes.contains(savedSize) ? savedSize : (sizes.contains("1K") ? "1K" : (sizes.first ?? "2K"))
        let levels = (features["thinking_level"] as? Bool) == true ? ChatParameters.nanoThinkingLevels(modelID) : nil
        let savedThinking = (config["nano_thinking"] as? String) ?? ""
        let thinking = levels?.contains { $0.value == savedThinking } == true
            ? savedThinking : ChatParameters.nanoDefaultThinking(modelID)
        let samplingSpecs = Self.samples(for: modelID)
        let googleSearch = (features["google_search"] as? Bool) == true
        let imageSearch = (features["image_search"] as? Bool) == true
        let video = ChatParameters.isOmni(modelID)
        let tasks = video && (features["video_tasks"] as? Bool) == true
        let savedTask = (config["nano_video_task"] as? String) ?? ""
        let task = tasks && ChatParameters.omniTasks.contains { $0.value == savedTask } ? savedTask : "auto"
        let durations = ChatParameters.omniDurations(modelID, task: task)
        let savedDuration = ChatParameters.number(config["nano_video_duration"]).map { Int($0) } ?? 0
        let duration = durations.contains(savedDuration) ? savedDuration : 5
        let savedResolution = (config["nano_video_resolution"] as? String) ?? ""
        let resolution = ChatParameters.omniResolutions.contains { $0.value == savedResolution } ? savedResolution : "720p"

        if (entry["available"] as? Bool) == false {
            SettingsNote(text: ChatConfig.text(entry["reason"]) ?? "Модель недоступна в текущем подключении AI Studio.",
                         symbol: "exclamationmark.circle")
        }

        SettingsCard {
            if ChatParameters.nanoOutputFormat(modelID) {
                ChoiceRow(title: "Задача", choices: ChatParameters.imageTasks, selected: imageTask) { set("nano_image_task", $0) }
                CardDivider()
                ChoiceRow(title: "Фон", choices: ChatParameters.backgrounds,
                          selected: config["nano_background"] as? String ?? "auto") { set("nano_background", $0) }
                CardDivider()
                ChoiceRow(title: "Формат ответа",
                          choices: [Choice("text_image", "С текстом"), Choice("image", "Без текста")],
                          selected: (config["nano_response_mode"] as? String) == "image" ? "image" : "text_image") { value in
                    set("nano_response_mode", value)
                }
                CardDivider()
            }
            if tasks {
                ChoiceRow(title: "Задача видео", choices: ChatParameters.omniTasks, selected: task) { value in
                    set("nano_video_task", value)
                }
                CardDivider()
            }
            if !upscale && (!video || (task != "edit" && task != "extend")) {
                ChoiceRow(title: "Соотношение сторон",
                          choices: ratios.map { Choice($0, $0 == "auto" ? "Авто" : $0) }, selected: ratio) { value in
                    set("nano_aspect_ratio", value)
                }
            }
            if !video && sizes.count > 1 {
                CardDivider()
                ChoiceRow(title: "Размер", choices: sizes.map { Choice($0, $0 == "auto" ? "Авто" : $0) }, selected: size) { value in
                    set("nano_image_size", value)
                }
            }
            if video && task != "edit" {
                if task != "extend" { CardDivider() }
                ChoiceRow(title: "Длительность", choices: durations.map { Choice(String($0), "\($0) с") },
                          selected: String(duration)) { value in
                    set("nano_video_duration", Int(value) ?? 5)
                }
                CardDivider()
                ChoiceRow(title: "Разрешение", choices: ChatParameters.omniResolutions, selected: resolution) { value in
                    set("nano_video_resolution", value)
                }
            }
            if let levels {
                CardDivider()
                ChoiceRow(title: "Рассуждения", choices: levels, selected: thinking) { value in
                    set("nano_thinking", value)
                }
            }
        }

        if googleSearch || imageSearch {
            SettingsCard {
                if googleSearch {
                    ToggleRow(title: "Google Search",
                              isOn: (config["nano_google_search"] as? Bool) != false) { value in
                        set("nano_google_search", value)
                    }
                }
                if googleSearch && imageSearch { CardDivider() }
                if imageSearch {
                    ToggleRow(title: "Поиск по картинкам",
                              isOn: (config["nano_image_search"] as? Bool) == true) { value in
                        set("nano_image_search", value)
                    }
                }
            }
        }

        if !samplingSpecs.isEmpty {
            SettingsCard {
                ForEach(Array(samplingSpecs.enumerated()), id: \.element.spec.id) { index, item in
                    if index > 0 { CardDivider() }
                    ParameterRow(spec: item.spec, value: ChatParameters.number(config[item.spec.key]) ?? item.fallback,
                                 onCommit: { value in set(item.spec.key, ChatParameters.stored(value, spec: item.spec)) })
                }
            }
        }

        if !upscale && (features["system_instruction"] as? Bool) != false {
            SectionCaption(text: "Инструкции для модели")
            SettingsCard {
                InstructionEditor(placeholder: "Системная инструкция",
                                  saved: (config["nano_system_instruction"] as? String) ?? "") { text in
                    await model.setModelValue("nano_system_instruction", text, model: modelID)
                    return model.settingsNotice == nil
                }
            }
        }
    }

    private func set(_ key: String, _ value: Any) {
        Task { await model.setModelValue(key, value, model: modelID) }
    }
}

/// Раскрывающаяся группа: такая же строка-карточка, как остальные, содержимое — карточкой под ней.
struct DisclosureHeader: View {
    let title: String
    @Binding var open: Bool

    var body: some View {
        Button {
            Haptics.tap()
            withAnimation(Theme.spring) { open.toggle() }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: RowMetrics.chevron, weight: .semibold))
                    .foregroundStyle(Theme.subtle)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: RowMetrics.height)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityHint(open ? "Свернуть" : "Развернуть")
    }
}
