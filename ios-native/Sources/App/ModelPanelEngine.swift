import Foundation

extension AppModel {
    /// На устройстве, отдельно от modelPicker сайта и от других аккаунтов. Снимки — только в памяти.
    private var panelKey: String? {
        guard preview == nil, let user, let serverURL else { return nil }
        return "modelPanel.v1.\(serverURL.scheme ?? "").\(serverURL.host ?? ""):\(serverURL.port ?? 0).\(user.id)"
    }

    func restorePanel() {
        panelChoices = [:]
        let defaults = UserDefaults.standard
        panel = PanelPreferences.load(panelKey.flatMap { defaults.data(forKey: $0) })
        recentModels = panelKey.flatMap { defaults.stringArray(forKey: $0 + ".recent") } ?? []
        chatShelf = ModelShelf(picked: panelKey.flatMap { defaults.stringArray(forKey: $0 + ".mine") })
        agentShelf = ModelShelf(picked: panelKey.flatMap { defaults.stringArray(forKey: $0 + ".agent") })
        agentRecent = panelKey.flatMap { defaults.stringArray(forKey: $0 + ".agentRecent") } ?? []
        let saved = panelKey.flatMap { defaults.dictionary(forKey: $0 + ".agentDefault") as? [String: String] }
        agent.preferred = saved?["model"].map { AgentModel.Preferred(model: $0, effort: saved?["effort"] ?? "") }
    }

    // MARK: - Модель по умолчанию

    /// Новые сессии «Агента» начинаются с неё; `nil` — с последней выбранной.
    func saveAgentDefault(_ choice: AgentModel.Preferred?) {
        agent.preferred = choice
        guard let panelKey else { return }
        let key = panelKey + ".agentDefault"
        if let choice { UserDefaults.standard.set(["model": choice.model, "effort": choice.effort], forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Открытая модель со своим уровнем уже стоит по умолчанию. Уровень, выбранный только для этой сессии, — ещё нет.
    var isDefaultChoice: Bool { settings.usualModel == activeModelID && (panelChoice == nil || panelChoice?.level == savedLevel(activeModelID)) }

    /// Модель новых сессий чата и её уровень рассуждений.
    var defaultChoiceName: String {
        let id = settings.usualModel, level = savedLevel(id)
        return [settings.modelName(id), panelLevels(id).first { $0.value == level }?.label ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func savedLevel(_ id: String) -> String {
        let config = modelConfig(id)
        if case .levels? = settings.reasoning(id) { return ChatParameters.level(id, config: config) }
        return (config["thinking"] as? Bool ?? true) ? "on" : "off"
    }

    /// Та же настройка аккаунта, что «По умолчанию» на сайте. Уровень хранится в параметрах модели.
    func makeDefault() async {
        let id = activeModelID
        guard !PhoneModelID.isPhone(id) else { return }
        // Обе правки — сразу: отметка «по умолчанию» не ждёт ответа ПК на первую.
        async let model = saveShared(["model": id])
        if let level = panelChoice?.level {
            if case .levels? = settings.reasoning(id) { await setModelValue("reasoning_strength", level, model: id) }
            else { await setModelValue("thinking", level == "on", model: id) }
        }
        _ = await model
    }

    /// «Мои модели» чата или «Агента»; `nil` — вернуть подобранный список.
    func saveShelf(_ picked: [String]?, agent: Bool) {
        if agent { agentShelf.picked = picked } else { chatShelf.picked = picked }
        guard let panelKey else { return }
        let key = panelKey + (agent ? ".agent" : ".mine")
        if let picked { UserDefaults.standard.set(picked, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Что стоит в «Моих моделях» сейчас.
    func shelfModels(_ catalog: PanelCatalog) -> [String] {
        let all = catalog.items.map(\.id)
        return chatShelf.list(available: all, favorites: all.filter(catalog.preferences.favorite), recent: recentModels, current: activeModelID)
    }

    func rememberAgentModel(_ id: String) {
        guard !id.isEmpty, agentRecent.first != id else { return }
        agentRecent = PanelPreferences.recent(id, before: agentRecent)
        if let panelKey { UserDefaults.standard.set(agentRecent, forKey: panelKey + ".agentRecent") }
    }

    func savePanel(_ value: PanelPreferences) {
        guard value.custom.valid else { return }
        panel = value
        if let panelKey, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: panelKey)
        }
    }

    func rememberModel(_ id: String) {
        guard !incognitoMode, !id.isEmpty, recentModels.first != id else { return }
        recentModels = PanelPreferences.recent(id, before: recentModels)
        if let panelKey { UserDefaults.standard.set(recentModels, forKey: panelKey + ".recent") }
    }

    func panelCatalog(query: String = "") -> PanelCatalog {
        PanelCatalog(allModels, preferences: ModelPickerPreferences(settings.shared["modelPicker"]), query: query)
    }

    func panelLevels(_ id: String) -> [Choice] {
        let toggle = [Choice("off", "Выкл."), Choice("on", "Вкл.")]
        if PhoneModelID.isPhone(id) {
            return phone.infos[PhoneModelID.file(of: id)]?.thinking.canToggle == true ? toggle : []
        }
        switch settings.reasoning(id) {
        case .levels(let levels): return levels
        case .toggle: return toggle
        case nil: return []
        }
    }

    func panelLevelName(_ entry: PanelEntry) -> String? {
        guard let level = entry.level else { return nil }
        return panelLevels(entry.modelID).first { $0.value == level }?.label
    }

    var panelChoice: PanelEntry? {
        guard let choice = panelChoices[activeChatID ?? ""], choice.modelID == activeModelID,
              panelLevelName(choice) != nil else { return nil }
        return choice
    }

    /// Для первой отправки activeChatID ещё nil (или уже id временной сессии).
    /// После переноса читаем по id запроса. У вопроса из очереди даже отсутствие пресета — его собственный выбор.
    func panelChoiceForSend(chat: String, fromDraft: Bool, queuedItem: QueuedMessage?) -> PanelEntry? {
        if fromDraft { panelChoices[chat] = panelChoices.removeValue(forKey: "") }
        let entry = queuedItem == nil ? panelChoices[chat] : queuedItem?.panelChoice
        guard let entry, entry.modelID == activeModelID, panelLevelName(entry) != nil else { return nil }
        return entry
    }

    var panelLevel: String {
        if let level = panelChoice?.level { return level }
        let id = activeModelID
        let config = activeConfig
        if case .levels? = settings.reasoning(id) { return ChatParameters.level(id, config: config) }
        return (config["thinking"] as? Bool ?? !PhoneModelID.isPhone(id)) ? "on" : "off"
    }

    func setPanelLevel(_ value: String, modelID: String) async {
        guard modelID == activeModelID, panelLevels(modelID).contains(where: { $0.value == value }) else { return }
        if panelChoice != nil {
            panelChoices[activeChatID ?? ""] = PanelEntry(modelID: modelID, level: value)
        } else if case .levels? = settings.reasoning(modelID) {
            await setModelValue("reasoning_strength", value, model: modelID)
        } else {
            await setModelValue("thinking", value == "on", model: modelID)
        }
    }

    var panelSettings: ServerSettings { panelChoice?.applying(to: settings) ?? settings }

    /// У ответа свой снимок выбора: во время загрузки GGUF можно успеть сменить сессию или уровень.
    func phoneAnswerConfig(_ model: String, chat: String) -> [String: Any] {
        let choice = lives[chat] == nil ? panelChoices[chat] : lives[chat]?.panelChoice
        let source = choice?.modelID == model ? choice?.applying(to: settings) : nil
        return ChatConfig.config(model: model, settings: source ?? settings, overrides: [:])
    }

    func panelEntries(_ entries: [PanelEntry], in block: PanelBlock) -> [PanelEntry] {
        if block.kind == .current, !entries.isEmpty, let panelChoice { return [panelChoice] }
        guard block.kind == .custom else { return entries }
        return entries.filter { $0.level == nil || panelLevelName($0) != nil }
    }

    func loadPanelInfo(_ layout: ModelPanel) async {
        let presets = layout.blocks.filter(\.visible).flatMap(\.entries).filter { $0.level != nil }
        let ids = Set(presets.map(\.modelID) + [activeModelID])
        for option in phone.options where ids.contains(option.id) && !Task.isCancelled {
            await phone.loadInfo(PhoneModelID.file(of: option.id))
        }
    }
}
