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
                .animation(Theme.appear, value: ModelParameters.rows(model, id))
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

/// Все параметры ответа модели: рассуждения, контекст (у моделей телефона), числа и инструкция.
/// Встраивается и в окно «Настройки модели», и прямо в страницу модели в настройках.
struct ModelParameters: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    /// Страница модели показывает инструкцию отдельным разделом выше — здесь её тогда нет.
    var showsInstruction = true
    @State private var advanced = false
    @State private var instruction = false
    @State private var tools = false
    @State private var generator = false
    @State private var confirmReset = false
    @State private var promptReplaced = 0

    /// От чего появляются и исчезают строки: по нему их стек раздвигается плавно.
    static func rows(_ model: AppModel, _ id: String) -> [String] {
        model.savedModelValues(id).keys.sorted() + ["\(model.modelConfig(id)["thinking"] as? Bool ?? true)"]
    }

    var body: some View {
        let config = model.modelConfig(modelID)
        let saved = model.savedModelValues(modelID)
        let onPhone = PhoneModelID.isPhone(modelID)
        // У моделей телефона показываются все параметры выборки llama.cpp, включая Presence и Frequency penalty.
        let specs = ChatParameters.allSpecs(for: modelID, onPhone: onPhone)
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
                        Group {
                            CardDivider()
                            reasoningLimit(config)
                        }
                        .transition(.opacity)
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
                let done = await model.saveModelInstruction(text, model: modelID)
                if done { promptReplaced += 1 }
                return done
            }
            SettingsCard {
                InstructionEditor(placeholder: "Системный промпт", saved: ChatConfig.text(config["systemPrompt"]) ?? "",
                                  key: (model.user.map { "\($0.id)" } ?? "") + "|" + modelID, replaced: promptReplaced) { text in
                    await model.saveModelInstruction(text, model: modelID)
                }
            }
            .transition(.opacity)
        }

        if specs.contains(where: { saved[$0.key] != nil }) {
            Button {
                confirmReset = true
            } label: {
                Label("Вернуть значения по умолчанию", line: "arrow.uturn.backward", size: IconSize.action)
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
        // Сорвавшаяся загрузка остаётся в списке — «Добавить» должна вернуться.
        let fetching = phone.downloads[PhoneModels.visionKey(for: file)].map { !$0.isFailed } ?? false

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
                LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold)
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
