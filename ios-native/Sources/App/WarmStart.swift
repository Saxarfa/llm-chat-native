import Foundation

/// Быстрый вход: сохранённое с прошлого раза видно сразу, ПК сверяет его следом (`SiteCache`).
extension AppModel {
    /// Переписка с диска, уже разобранная для ленты.
    private struct SavedThread {
        let chat: [String: Any]
        let tag: String
        let messages: [[String: Any]]
        let items: [FeedMessage]
    }

    /// Копия — своя у каждого адреса и аккаунта.
    func openCache() {
        guard preview == nil, let user, let serverURL else {
            cache.open(nil)
            return
        }
        let legacy = "\(serverURL.scheme ?? "")-\(serverURL.host ?? "")-\(serverURL.port ?? 0)-\(user.id)"
        let place = store.accountFolder(legacy, userID: user.id)
        cache.open(place)
        UserDefaults.standard.set(place, forKey: Self.placeKey)
    }

    /// То, что покажет `showRemembered`, читается уже во время запуска, в стороне от главного потока.
    func warmCache(_ place: String) {
        var readers: [String: (Data) -> Any?] = [SiteCache.list: { APIClient.chats($0) }]
        for name in ["folders", "models-local", "models-hosted"] { readers[name] = { SiteCache.object($0) } }
        cache.warm(place, readers)
    }

    // MARK: - Запуск

    /// Вход, настройки и списки прошлого раза. `false` — на этом телефоне ещё не входили.
    func showRemembered() -> Bool {
        guard preview == nil, let session = store.loadSession() else { return false }
        user = session.user
        settings = withPhoneEdits(ServerSettings(json: session.settings))
        settingsTag = ChatConfig.text(session.settings["tag"])
        settingsKept = settingsTag
        if let saved = cache.early(SiteCache.list) as? [ChatSummary] ?? cache.data(SiteCache.list).flatMap(APIClient.chats) {
            // Не `mergeLocal`: по давнему списку нельзя судить, какие сессии на ПК удалили.
            let known = Set(saved.map(\.id))
            let here = store.summaries.filter { !known.contains($0.id) }
            chats = unsentSessions(besides: known.union(here.map(\.id))) + here + saved
        } else {
            chatsLoading = true
        }
        if let list = cache.json("folders")?["folders"] as? [[String: Any]] { folders = list.compactMap(ChatFolder.init(json:)) }
        take(models: cache.json("models-local"), local: true)
        take(models: cache.json("models-hosted"), local: false)
        agent.remember(cache)
        cache.cool()
        phase = .ready
        return true
    }

    // MARK: - Модели

    /// Каталог одного источника: моделей ПК или облачных сервисов. Они приходят порознь, и медленный не держит быстрый.
    func take(models answer: [String: Any]?, local: Bool) {
        guard let answer else { return }
        let entries: [[String: Any]]
        if local {
            guard let data = ChatConfig.dict(answer["raw"])["data"] as? [[String: Any]] else { return }
            entries = data
        } else {
            guard let data = answer["models"] as? [[String: Any]] else { return }
            entries = data
            var metadata: [String: ChatGPTModel] = [:]
            for item in data {
                if let id = item["id"] as? String, ChatGPTModel.has(id) { metadata[id] = ChatGPTModel(item) }
            }
            // Каталог приходит при каждом возврате и при выборе модели: такой же не присваивается — `settings` читает каждый
            // экран. Метку настроек он не снимает: на ПК он в них не входит.
            if settings.chatGPT != metadata {
                let tag = settingsTag
                settings.chatGPT = metadata
                settingsTag = tag
            }
        }
        var specs = catalogSpecs
        var seen = Set<String>()
        var result: [ModelOption] = []
        for entry in entries {
            guard let id = entry["id"] as? String, !id.isEmpty, ChatConfig.selectable(id), seen.insert(id).inserted else { continue }
            specs[id] = PanelSpecs(entry)
            var state = entry["status"] as? String
            if let status = entry["status"] as? [String: Any] { state = status["value"] as? String }
            result.append(ModelOption(id: id, name: settings.modelName(id), group: ChatConfig.group(of: id), loaded: state == "loaded"))
        }
        // Успешный пустой каталог намеренно убирает старые модели именно этого источника; второй остаётся как был.
        let merged = ModelOption.refreshed(result, previous: models, local: local, hosted: !local)
        // Порядок не зависит от того, кто ответил первым: модели ПК, затем сервисы.
        let next = merged.filter { $0.group == .local } + merged.filter { $0.group != .local }
        if next != models { models = next }
        let ids = Set(next.map(\.id))
        let kept = specs.filter { ids.contains($0.key) }
        if !kept.elementsEqual(catalogSpecs, by: { $0.key == $1.key && $0.value.capacity == $1.value.capacity && $0.value.quant == $1.value.quant }) {
            catalogSpecs = kept
        }
    }

    /// Имена в списке моделей — по профилям: переименовали здесь или на сайте, а каталог ещё прежний.
    func renameOptions() {
        let next = models.map { ModelOption(id: $0.id, name: settings.modelName($0.id), group: $0.group, loaded: $0.loaded) }
        if next != models { models = next }
    }

    // MARK: - Сессии

    /// Сессия модели телефона лежит здесь целиком: она видна сразу, а сверка с ПК идёт следом. `false` — копии нет или она не нужна.
    @discardableResult
    func showPhoneCopy(_ id: String) async -> Bool {
        func free() -> Bool {
            preview == nil && threadCache[id] == nil && lives[id] == nil && settling[id] == nil && !phoneRuns.contains(id)
        }
        guard let before = store.chats[id], free() else { return false }
        let account = user?.id, source = api
        let items = await Task.detached(priority: .userInitiated) { () -> [FeedMessage] in
            let items = FeedMessage.build(from: before.messages.map { ChatMessage(json: $0) })
            InlineMarkdown.warm(items.suffix(30))
            return items
        }.value
        if activeChatID == id { await drawerSettled() }
        guard free(), api === source, user?.id == account, let local = store.chats[id], local.changed == before.changed else { return false }
        // На ПК сессию продолжили: копия видна, но вопрос по ней не уйдёт, пока не придёт новая переписка.
        let behind = !offline && !local.dirty && local.serverUpdatedAt > 0
            && (chats.first { $0.id == id }?.updatedAt ?? 0) > max(local.serverUpdatedAt, local.changed)
        if !behind { rawChats[id] = RawChat(messages: local.messages, updatedAt: local.serverUpdatedAt, title: local.title) }
        if chatMeta[id] == nil {
            // Выбор на ПК мог смениться: до сверки этот не уходит (`ChatMeta.sendable`).
            chatMeta[id] = ChatMeta(overrides: local.overrides, branch: local.serverBranch ?? "main",
                                    checked: offline || local.serverUpdatedAt == 0 || local.dirty || local.overridesDirty)
        }
        showBranches(of: local)
        threadCache[id] = items
        guard activeChatID == id else { return true }
        thread = items
        threadChatID = id
        threadState = .loaded
        return true
    }

    /// Переписка прошлого раза, пока ПК сверяет её. `false` — копии нет или она уже не нужна.
    @discardableResult
    func showSaved(_ id: String) async -> Bool {
        func free() -> Bool {
            preview == nil && store.chats[id] == nil && threadCache[id] == nil && rawChats[id] == nil
                && lives[id] == nil && settling[id] == nil && queued[id] == nil
        }
        guard free(), !id.hasPrefix("temp_") else { return false }
        let cache = cache, account = user?.id, source = api
        let saved = await Task.detached(priority: .userInitiated) { () -> SavedThread? in
            guard let json = cache.json(SiteCache.chat(id)), let tag = json["tag"] as? String,
                  let chat = json["chat"] as? [String: Any], chat["id"] as? String == id,
                  let raw = chat["messages"] as? [[String: Any]] else { return nil }
            let items = FeedMessage.build(from: raw.map { ChatMessage(json: $0) })
            InlineMarkdown.warm(items.suffix(30))
            return SavedThread(chat: chat, tag: tag, messages: raw, items: items)
        }.value
        if activeChatID == id { await drawerSettled() }
        // Пока файл читался, сессию могли удалить, начать в ней ответ или выйти из аккаунта.
        guard let saved, free(), api === source, user?.id == account, chats.contains(where: { $0.id == id }) else { return false }
        let history = chatSync.change(id)
        rawChats[id] = RawChat(messages: saved.messages, updatedAt: Self.updatedAt(saved.chat), title: ChatConfig.text(saved.chat["title"]))
        chatMeta[id] = ChatMeta(overrides: ChatConfig.dict(saved.chat["overrides"]), branch: ChatConfig.text(saved.chat["active_branch_id"]) ?? "main",
                                branches: ChatBranch.list(saved.chat["branches"]), checked: false)
        threadCache[id] = saved.items
        chatSync.remember(id, history: history, tag: saved.tag)
        guard activeChatID == id else { return true }
        thread = saved.items
        threadChatID = id
        threadState = .loaded
        return true
    }

    /// Сверенная с ПК переписка — на диск. Конец ответа приходит без метки: такую копию ПК в следующий раз пришлёт целиком.
    func keepThread(_ id: String, chat: [String: Any], tag: String?) {
        guard preview == nil, !id.hasPrefix("temp_"), store.chats[id] == nil else { return }
        cache.put(["tag": tag ?? "", "chat": chat], as: SiteCache.chat(id))
    }

    /// Сколько последних сессий готовится заранее.
    static let warmedChats = 8

    /// Последние сессии читаются и сверяются заранее, по одной: их первое открытие тоже идёт без ожидания.
    /// Не изменившуюся сессию сервер отдаёт одной меткой.
    func warmThreads() async {
        let account = user?.id
        for chat in listedChats.sorted(by: { $0.updatedAt > $1.updatedAt }).prefix(Self.warmedChats) {
            let id = chat.id
            guard !Task.isCancelled, !offline, phase == .ready, user?.id == account, let api else { return }
            guard id != activeChatID, threadCache[id] == nil, lives[id] == nil else { continue }
            let here = store.chats[id] != nil
            if here { await showPhoneCopy(id) } else { await showSaved(id) }
            // Готовая заранее — самая давняя в кэше: открытые руками она не вытесняет.
            if !recentChatIDs.contains(id) { recentChatIDs.insert(id, at: 0) }
            // Сессию телефона сверяет её открытие.
            guard !here, id != activeChatID, lives[id] == nil, checkingThread[id] == nil else { continue }
            let read = chatSync.read(id, cached: threadCache[id] != nil && rawChats[id] != nil)
            guard let status = try? await api.json("/api/chat/status/\(APIClient.pathSafe(id))?known=\(APIClient.pathSafe(read.known))"),
                  self.api === api, chatSync.acceptsHistory(read), lives[id] == nil,
                  let snapshot = ChatSnapshot(status: status, id: id, known: read.known), !snapshot.generating else { continue }
            if let chat = snapshot.chat {
                await apply(chat: chat, to: id, tag: snapshot.tag, metadata: read.metadata)
            } else if chatMeta[id]?.checked == false {
                chatMeta[id]?.checked = true
            }
        }
    }

    /// Список после открытия шторки: сама она в это время ещё едет, а события сервера и так держат список свежим.
    func refreshChatsSoon() {
        guard Date().timeIntervalSince(chatsCheckedAt) > 15 else { return }
        chatsCheckedAt = Date()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            await refreshChats()
        }
    }
}
