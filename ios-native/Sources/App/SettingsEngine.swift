import Foundation

/// Настройки моделей, параметры чата и общие настройки аккаунта. Повторяет `saveOverrides`,
/// `saveSettings` и `saveProfile` из `frontend/src/store.ts`.
///
/// Изменения профиля сохраняются за моделью (`model_configs`). Временный режим панели
/// меняет только параметры запроса (`ModelPanelEngine`). Старые правки отдельных чатов
/// (`overrides[model]`) не учитываются и убираются из чата при следующей правке.
/// У чата свои только веб-поиск (`searchMode`) и базы знаний (`knowledge`).
extension AppModel {
    /// Параметры открытого чата (или нового — до первой отправки).
    var activeOverrides: [String: Any] {
        guard let id = activeChatID else { return draftOverrides }
        return chatMeta[id]?.overrides ?? overridesLines[id].map { $0.laid(on: [:]) } ?? [:]
    }

    /// Итоговые параметры активной модели; в чате с актёром — вместе с его настройками.
    var activeConfig: [String: Any] {
        ChatConfig.config(model: activeModelID, settings: settings, overrides: ChatConfig.actorOverrides(activeOverrides))
    }

    /// Модель сменили — актёр остаётся с прежней.
    func leaveActor(_ id: String) async {
        guard activeChatID == id, let overrides = chatMeta[id]?.overrides, overrides["workspacePreset"] != nil else { return }
        await saveOverrides(ChatConfig.withoutActor(overrides))
    }

    /// Итоговые параметры модели: общие умолчания, умолчания модели, профиль и её настройки.
    func modelConfig(_ id: String) -> [String: Any] {
        ChatConfig.config(model: id, settings: settings, overrides: [:])
    }

    /// Что пользователь поменял в настройках модели (без сброшенных `null`).
    func savedModelValues(_ id: String) -> [String: Any] {
        ChatConfig.dict(settings.modelConfigs[id]).filter { !($0.value is NSNull) }
    }

    /// Параметры сессии на пути к ПК: `base` — известные ему, `edit` — выбранное здесь (`NSNull` — убрано).
    struct OverridesLine {
        var base: [String: Any]
        var edit: [String: Any] = [:]
        /// Выбор без связи, который лежал на телефоне раньше этого.
        var unsent = false
        var ticket = UUID()
        var tail: Task<Void, Never>?

        func laid(on fresh: [String: Any]) -> [String: Any] {
            fresh.merging(edit) { _, new in new }.filter { !($0.value is NSNull) }
        }
    }

    /// Параметры сессии, пришедшие с ПК, — вместе с выбором, которого он ещё не подтвердил.
    func layered(_ id: String, _ fresh: [String: Any]) -> [String: Any] {
        guard let line = overridesLines[id] else { return fresh }
        overridesLines[id]?.base = fresh
        return line.laid(on: fresh)
    }

    private static func same(_ left: Any?, _ right: Any?) -> Bool {
        guard let left, let right else { return left == nil && right == nil }
        return NSDictionary(dictionary: ["v": left]).isEqual(to: ["v": right])
    }

    /// Сохраняет параметры чата. Экран меняется сразу; при ошибке — откат. ПК заменяет их целиком, поэтому уходят они по
    /// одному за раз и только поверх тех, что он прислал сам.
    func saveOverrides(_ value: [String: Any]) async {
        guard let id = activeChatID else {
            draftOverrides = value
            return
        }
        let shown = activeOverrides
        var edit: [String: Any] = [:]
        for key in Set(value.keys).union(shown.keys) where !Self.same(value[key], shown[key]) { edit[key] = value[key] ?? NSNull() }
        guard !edit.isEmpty else { return }
        // Сессия есть только на телефоне или связи нет: выбор действует сразу, на ПК уйдёт потом.
        if changesHere(id), var local = store.chats[id] {
            chatSync.metadataChanged(id)
            show(overrides: value, in: id)
            local.overrides = value
            local.overridesDirty = local.serverUpdatedAt > 0 || uploads[id] != nil
            store.put(local)
            return
        }
        guard preview == nil, let api else {
            show(overrides: value, in: id)
            return
        }
        let ticket = UUID()
        var line = overridesLines[id] ?? OverridesLine(base: shown, unsent: store.chats[id]?.overridesDirty ?? false)
        line.edit.merge(edit) { _, new in new }
        line.ticket = ticket
        let before = line.tail
        let job = Task {
            await before?.value
            await deliverOverrides(id, ticket: ticket, api: api)
        }
        line.tail = job
        overridesLines[id] = line
        chatMeta[id]?.overrides = value
        store.settle(id) { ($0.overrides, $0.overridesDirty) = (value, false) }
        await job.value
    }

    private func show(overrides value: [String: Any], in id: String) {
        if chatMeta[id] == nil { chatMeta[id] = ChatMeta(overrides: value, branch: "main") } else { chatMeta[id]?.overrides = value }
    }

    private func deliverOverrides(_ id: String, ticket: UUID, api: APIClient) async {
        // Пока ждали очереди, выбрали ещё — уйдёт всё вместе.
        guard overridesLines[id]?.ticket == ticket, self.api === api else { return }
        var reason = "Сессия ещё не загружена. Повторите, когда она откроется."
        var lost = false
        if await overridesKnown(id), let all = chatMeta[id]?.overrides {
            guard overridesLines[id]?.ticket == ticket, self.api === api else { return }
            chatSync.metadataChanged(id)
            do {
                _ = try await api.json("/api/chats/\(APIClient.pathSafe(id))/overrides", method: "PUT",
                                       body: ["overrides": all, "source_tab": settingsTab])
                // История, снятая до этого выбора, его не отменяет.
                chatSync.metadataChanged(id)
                if overridesLines[id]?.ticket == ticket { overridesLines[id] = nil } else { overridesLines[id]?.base = all }
                return
            } catch {
                reason = (error as? APIError)?.message ?? "Не удалось сохранить параметры чата."
                lost = (error as? APIError)?.status == 0
            }
        }
        guard self.api === api, let line = overridesLines[id], line.ticket == ticket else { return }
        overridesLines[id] = nil
        // Копия сессии есть на телефоне: без связи выбор остаётся и уйдёт вместе с ней.
        if lost || offline, store.chats[id] != nil {
            store.settle(id) { ($0.overrides, $0.overridesDirty) = (line.laid(on: line.base), true) }
            return
        }
        chatMeta[id]?.overrides = line.base
        store.settle(id) { ($0.overrides, $0.overridesDirty) = (line.base, line.unsent) }
        settingsNotice = reason
        Haptics.error()
    }

    /// Параметры сессии пришли с ПК. С диска или ещё не загруженные не годятся: `PUT` стёр бы на ПК актёра, базы и поиск.
    private func overridesKnown(_ id: String) async -> Bool {
        var idle = 0
        while chatMeta[id]?.checked != true {
            // Сессию уже не загружают: ушли из неё или ПК не ответил.
            idle = checkingThread[id] == nil ? idle + 1 : 0
            guard !offline, idle < 20, overridesLines[id] != nil else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Один параметр модели для всех её чатов; `nil` — вернуть значение по умолчанию.
    func setModelValue(_ key: String, _ value: Any?, model chosen: String? = nil) async {
        let model = chosen ?? activeModelID
        var patch: [String: Any] = [key: value ?? NSNull()]
        if key == "reasoning_strength", let level = value as? String, case .levels? = settings.reasoning(model) {
            patch = ChatParameters.levelPatch(model, value: level, config: modelConfig(model))
        }
        await saveModelConfig(model: model, patch: patch)
        await dropChatValues(Array(patch.keys), model: model)
    }

    /// Возвращает значения по умолчанию для этих параметров модели.
    func resetModelValues(_ keys: [String], model: String) async {
        let saved = savedModelValues(model)
        let patch = Dictionary(uniqueKeysWithValues: keys.filter { saved[$0] != nil }.map { ($0, NSNull() as Any) })
        if !patch.isEmpty { await saveModelConfig(model: model, patch: patch) }
        await dropChatValues(keys, model: model)
    }

    /// Старые правки «только для этого чата» больше не действуют: убираем их из открытого чата,
    /// чтобы и сайт показывал в нём настройки модели.
    private func dropChatValues(_ keys: [String], model: String) async {
        var all = activeOverrides
        var values = ChatConfig.dict(all[model])
        let thinking = keys.contains("thinking") && all["thinking"] != nil
        guard thinking || keys.contains(where: { values[$0] != nil }) else { return }
        for key in keys { values.removeValue(forKey: key) }
        if thinking { all.removeValue(forKey: "thinking") }
        if values.isEmpty { all.removeValue(forKey: model) } else { all[model] = values }
        await saveOverrides(all)
    }

    /// Веб-поиск этого чата: «disabled», «auto» или «forced».
    var activeSearchMode: String {
        ChatConfig.searchMode(activeOverrides, settings: settings)
    }

    func setSearchMode(_ mode: String) async {
        var all = activeOverrides
        all["searchMode"] = mode
        await saveOverrides(all)
    }

    /// Память модели: может ли модель читать и менять сохранённые факты (для всех её чатов).
    func memoryEnabled(_ model: String) -> Bool {
        (ChatConfig.dict(settings.modelConfigs[model])["memoryEnabled"] as? Bool) != false
    }

    // MARK: - Настройки аккаунта

    /// Значение по умолчанию для всех чатов с моделью; `nil` — убрать (сервер хранит `null`,
    /// `ChatConfig.config` его не учитывает).
    func setModelDefault(model: String, key: String, value: Any?) async {
        await saveModelConfig(model: model, patch: [key: value ?? NSNull()])
    }

    private func saveModelConfig(model: String, patch: [String: Any]) async {
        let session = activeChatID ?? ""
        let previousChoice = panelChoice
        let changesLevel = model == activeModelID && !Set(patch.keys).isDisjoint(with: [
            "thinking", "reasoning_strength", "reasoning_effort",
        ])
        if changesLevel { panelChoices[session] = nil }
        do {
            try await changeSettings(["model_configs": [model: patch]], onPhone: PhoneModelID.isPhone(model))
        } catch {
            if changesLevel, session == (activeChatID ?? ""), model == activeModelID, panelChoices[session] == nil {
                panelChoices[session] = previousChoice
            }
            settingsNotice = (error as? APIError)?.message ?? "Не удалось сохранить параметры модели."
        }
    }

    /// Общие настройки (`settings` на сервере): сохраняются только переданные поля.
    func saveShared(_ patch: [String: Any]) async -> Bool {
        do {
            try await changeSettings(["settings": patch])
            return true
        } catch {
            settingsNotice = (error as? APIError)?.message ?? "Не удалось сохранить настройки."
            Haptics.error()
            return false
        }
    }

    /// Инструкция модели: как «Профиль модели → Инструкции» на сайте, пишется и в профиль,
    /// и в параметры модели (там она главнее профиля).
    func saveModelInstruction(_ text: String, model chosen: String? = nil) async -> Bool {
        let model = chosen ?? activeModelID
        do {
            try await changeSettings(["model_profiles": [model: ["systemPrompt": text]],
                                      "model_configs": [model: ["systemPrompt": text]]], onPhone: PhoneModelID.isPhone(model))
            return true
        } catch {
            settingsNotice = (error as? APIError)?.message ?? "Не удалось сохранить инструкцию."
            Haptics.error()
            return false
        }
    }

    // MARK: - Очередь правок

    /// Правка настроек на пути к ПК.
    final class SettingsEdit {
        let patch: [String: Any]
        init(_ patch: [String: Any]) { self.patch = patch }
    }

    /// Правка настроек аккаунта: на экране сразу, на ПК — по порядку, по одной, как у сайта (`storageManager.ts`). Не принял —
    /// убирается только она сама, остальные остаются. `onPhone` — это модель телефона: без ПК правка действует и ждёт связи.
    func changeSettings(_ patch: [String: Any], onPhone: Bool = false) async throws {
        guard preview == nil else {
            settings.merge(patch)
            renameOptions()
            return
        }
        if settingsEdits.isEmpty { settingsBase = settings }
        let edit = SettingsEdit(patch), before = settingsTail
        settingsEdits.append(edit)
        settings.merge(patch)
        if patch["model_profiles"] != nil { renameOptions() }
        let job = Task {
            // ПК не ответил на прошлую правку — эта не ждёт его ещё раз.
            if let before, case .failure(let error) = await before.result, (error as? APIError)?.status == 0 { throw error }
            try await postSettings(patch)
        }
        settingsTail = job
        let result = await job.result
        if settingsTail == job { settingsTail = nil }
        // Пока правка ехала, из аккаунта вышли.
        guard let place = settingsEdits.firstIndex(where: { $0 === edit }) else { return }
        settingsEdits.remove(at: place)
        settingsRevision += 1
        var refusal: Error?
        if case .failure(let error) = result { refusal = error }
        if onPhone, let error = refusal, !Self.refused(error) {
            PhoneEdits.add(patch, for: accountPlace)
            refusal = nil
        }
        if refusal == nil { settingsBase?.merge(patch) }
        showSettings()
        if settingsEdits.isEmpty { settingsBase = nil }
        keepSettings()
        if let refusal { throw refusal }
    }

    /// ПК ответил, что такую правку не примет: повторять её незачем.
    private static func refused(_ error: Error) -> Bool {
        guard let status = (error as? APIError)?.status else { return false }
        return (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    /// Настройки, известные ПК, и поверх — правки, которых он ещё не видел.
    private func showSettings() {
        guard var next = settingsBase else { return }
        next.chatGPT = settings.chatGPT
        for edit in settingsEdits { next.merge(edit.patch) }
        replaceSettings(next)
    }

    /// Те же настройки не присваиваются заново: их читает каждый экран.
    private func replaceSettings(_ next: ServerSettings) {
        guard !next.same(as: settings) else { return }
        settings = next
        renameOptions()
    }

    private func postSettings(_ patch: [String: Any]) async throws {
        guard !offline, let api else { throw APIError.unreachable }
        _ = try await api.json("/api/settings", method: "POST", body: patch.merging(["source_tab": settingsTab]) { _, new in new })
    }

    /// Чьи правки моделей телефона ждут связи.
    private var accountPlace: String { "\(serverURL?.absoluteString ?? "")|\(user?.id ?? 0)" }

    /// Настройки, прочитанные с диска или с ПК, — вместе с правками моделей телефона, которые ПК ещё не получил.
    func withPhoneEdits(_ value: ServerSettings) -> ServerSettings {
        let waiting = PhoneEdits.waiting(accountPlace)
        guard !waiting.isEmpty else { return value }
        var next = value
        next.merge(waiting)
        return next
    }

    /// Правки, сделанные без ПК, уходят на него раньше, чем читаются его настройки.
    private func sendPhoneEdits() async {
        let place = accountPlace, waiting = PhoneEdits.waiting(place)
        guard !waiting.isEmpty else { return }
        do { try await postSettings(waiting) } catch { if !Self.refused(error) { return } }
        // Пока они ехали, могли поменять ещё — тогда уйдут вместе в следующий раз.
        if NSDictionary(dictionary: PhoneEdits.waiting(place)).isEqual(to: waiting) { PhoneEdits.clear(place) }
    }

    /// Выход из аккаунта. `forget` — правки моделей телефона прежнего человека никому не достаются.
    func resetSettings(forget: Bool) {
        if forget { PhoneEdits.clear(accountPlace) }
        settingsKeeping?.cancel()
        settingsEdits = []
        settingsBase = nil
        settingsTail = nil
        settingsRead = UUID()
        settingsKept = nil
        overridesLines = [:]
    }

    func loadSettings() async {
        let read = UUID()
        settingsRead = read
        guard !offline, preview == nil else { return }
        await sendPhoneEdits()
        while settingsRead == read {
            let revision = settingsRevision
            guard !offline, let api, let json = try? await api.json("/api/settings?known=" + APIClient.pathSafe(settingsTag ?? "")),
                  !Task.isCancelled, settingsRead == read, json["unchanged"] as? Bool != true else { return }
            // Пока ответ ехал, настройки поменялись: он мог быть снят раньше.
            if settingsRevision != revision { continue }
            let fresh = withPhoneEdits(ServerSettings(json: json, chatGPT: settings.chatGPT))
            if !settingsEdits.isEmpty {
                settingsBase = fresh
                showSettings()
            } else {
                replaceSettings(fresh)
            }
            let tag = ChatConfig.text(json["tag"])
            if settingsEdits.isEmpty { settingsTag = tag }
            // Снимок входа переписывается вместе с ключами в связке: тот же самый второй раз не нужен.
            guard let user, tag == nil || tag != settingsKept else { return }
            store.saveSession(user: user, settings: json)
            settingsKept = tag
            return
        }
    }

    /// Настройки поменяли на сайте или на другом телефоне: в событии только изменённые поля, перечитывать всё ради них незачем.
    func receiveSettings(_ event: [String: Any]) {
        // Своя правка уже на экране, и после неё могла быть новая.
        if event["source_tab"] as? String == settingsTab { return }
        guard ["settings", "model_configs", "model_profiles"].contains(where: { event[$0] is [String: Any] })
                || !((event["deleted_model_profiles"] as? [String]) ?? []).isEmpty else {
            Task { await loadSettings() }
            return
        }
        settingsRevision += 1
        var next = settingsBase ?? settings
        next.merge(event)
        next.modelProfiles = PhoneProfiles.merged(next.modelProfiles)
        next = withPhoneEdits(next)
        if settingsEdits.isEmpty {
            replaceSettings(next)
        } else {
            settingsBase = next
            showSettings()
        }
        keepSettings()
    }

    /// Снимок входа — с новыми настройками: по нему приложение откроется без ПК. Несколько правок подряд — одна запись.
    private func keepSettings() {
        settingsKept = nil
        settingsKeeping?.cancel()
        settingsKeeping = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, settingsEdits.isEmpty, let user else { return }
            store.saveSession(user: user, settings: settings.json)
        }
    }
}
