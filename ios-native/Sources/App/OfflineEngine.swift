import Foundation

/// Работа без ПК (этап 8.2): чаты с моделями телефона хранятся на телефоне (`PhoneStore`),
/// приложение запускается по снимку входа, а когда ПК снова отвечает — неотправленное
/// уходит туда (`PUT /api/chats/{id}`).
extension AppModel {
    /// Чем закончилась отправка сессии на ПК. `id` — под каким именем она теперь: разошлась с ПК — стала отдельной.
    struct PushResult {
        enum Outcome {
            case saved([String: Any])
            case failed(String)
            /// ПК не отвечает — ничего страшного, сессия ждёт на телефоне.
            case unreachable
            /// Отправлять нечего, или сейчас нельзя.
            case nothing
        }

        var id: String
        var outcome: Outcome
    }

    // MARK: - Запуск без ПК

    /// ПК не ответил при запуске. `false` — входа на этом телефоне ещё не было.
    func enterOffline() -> Bool {
        guard let session = store.loadSession() else { return false }
        eventsTask?.cancel()
        eventsTask = nil
        eventsConnectedOnce = false
        sessionStarted = false
        user = session.user
        settings = ServerSettings(json: session.settings)
        chats = unsentSessions(besides: Set(store.chats.keys)) + store.summaries
        chatsError = nil
        offline = true
        phase = .ready
        phone.start()
        scheduleReconnect()
        return true
    }

    /// Раз в 10 секунд проверяет, не появился ли ПК.
    func scheduleReconnect(every pause: Duration = .seconds(10)) {
        guard reconnectTask == nil, preview == nil else { return }
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard let self, self.offline else { return }
                // Своей задачей: вернувшаяся связь отменяет этот цикл, а с ним отменились бы и запросы, которые
                // заново открывают сессию, — лента навсегда оставалась на загрузке.
                if await Task(operation: { await self.tryReconnect() }).value { return }
            }
        }
    }

    /// `true` — связь с ПК вернулась и сессия запущена как обычно.
    @discardableResult
    func tryReconnect() async -> Bool {
        guard offline else { return true }
        guard preview == nil, let api else { return false }
        do {
            let auth = try await api.me(known: user, timeout: 8)
            // Ответа ждали и цикл, и возвращение в приложение: связь восстанавливает первый.
            guard offline, phase == .ready, self.api === api else { return true }
            reconnectTask?.cancel()
            reconnectTask = nil
            offline = false
            store.computerSeen = nil
            accept(auth)
            await refreshChats()
            guard self.api === api, phase == .ready else { return true }
            startSession()
            // Показанная лента остаётся на месте, пока ПК её сверяет.
            await loadThread()
            return true
        } catch let error as APIError where error.status == 401 {
            guard offline, self.api === api, phase == .ready else { return true }
            await logout(forget: false)
            return false
        } catch {
            return false
        }
    }

    // MARK: - Локальная копия

    /// Сохраняет переписку чата телефона на телефоне. `dirty` — на ПК её ещё нет. `model` — модель сессии, если она
    /// известна точно (её прислал ПК); иначе берётся выбранная сейчас.
    func persistPhone(_ id: String, dirty: Bool, model: String? = nil) {
        guard let entry = rawChats[id] else { return }
        let old = store.chats[id]
        let chat = chats.first { $0.id == id }
        let now = Date().timeIntervalSince1970 * 1000
        // Какой переписку знает ПК: по этому потом видно, менял ли её там кто-то ещё.
        var synced = old?.synced
        if !dirty {
            synced = PhoneHistory.stamp(entry.messages)
        } else if synced == nil, let old, !old.dirty, old.serverUpdatedAt > 0 {
            synced = PhoneHistory.stamp(old.messages)
        }
        let chosen = chat.flatMap { $0.modelID.isEmpty ? nil : $0.modelID }
        let title = chat?.title ?? entry.title ?? old?.title ?? "Новая сессия"
        let used = model ?? chosen ?? old?.model ?? ""
        let next = LocalChat(id: id, title: title, model: used, messages: entry.messages,
                            overrides: chatMeta[id]?.overrides ?? old?.overrides ?? [:],
                            created: old?.created ?? now, serverUpdatedAt: entry.updatedAt,
                            changed: dirty ? now : max(entry.updatedAt, old?.changed ?? 0), dirty: dirty,
                            pinned: chat?.pinned ?? old?.pinned ?? false,
                            digest: old?.digest, autoCompact: old?.autoCompact ?? true, tree: old?.tree,
                            overridesDirty: old?.overridesDirty ?? false, synced: synced, sent: dirty ? old?.sent : nil,
                            unconfirmed: dirty ? old?.unconfirmed ?? [] : [], serverBranch: dirty ? old?.serverBranch : chatMeta[id]?.branch,
                            serverTitle: dirty ? old?.serverTitle : title, serverModel: dirty ? old?.serverModel : used)
        store.put(next, written: !dirty && old.map { Self.sameRecord($0, next) } == true)
    }

    /// Записано то же самое: переписка — по отпечатку и времени ПК, остальное — по полям. Открытая сессия с фото файл не переписывает.
    private static func sameRecord(_ old: LocalChat, _ new: LocalChat) -> Bool {
        guard !old.dirty, new.serverUpdatedAt > 0, old.serverUpdatedAt == new.serverUpdatedAt, old.synced == new.synced,
              old.sent == new.sent, old.unconfirmed == new.unconfirmed, old.changed == new.changed else { return false }
        guard old.title == new.title, old.model == new.model, old.pinned == new.pinned, old.serverBranch == new.serverBranch,
              old.serverTitle == new.serverTitle, old.serverModel == new.serverModel else { return false }
        return NSDictionary(dictionary: old.overrides).isEqual(to: new.overrides)
    }

    // MARK: - На месте ли ПК

    /// ПК для запросов модели телефона; `nil` — не отвечает. Пропал он уже после запуска — `offline` этого не знает, и каждый запрос
    /// ждал бы его десятки секунд: сперва уходит короткий вопрос, ответ на него помнится полминуты.
    func liveComputer() async -> APIClient? {
        guard !offline, let api else { return nil }
        let store = store
        if let seen = store.computerSeen, Date().timeIntervalSince(seen.date) < 30 { return seen.alive ? api : nil }
        do {
            _ = try await api.json("/api/auth/me?avatar=" + APIClient.pathSafe(user?.avatarTag ?? ""), timeout: 5)
        } catch is CancellationError {
            return nil
        } catch let error as APIError where error.status == 0 {
            store.computerSeen = (Date(), false)
            return nil
        } catch {
            // Отказал — значит, на месте.
        }
        store.computerSeen = (Date(), true)
        return self.api === api && !offline ? api : nil
    }

    /// ПК сообщил название и модель сессии, у которой есть копия на телефоне.
    func meetServer(_ id: String, title: String?, model: String?) {
        guard let local = store.chats[id], !local.isTemporary, local.serverUpdatedAt > 0 || local.serverTitle != nil else { return }
        var next = local
        next.meetServer(title: title, model: model)
        guard next.title != local.title || next.model != local.model || next.serverTitle != local.serverTitle
                || next.serverModel != local.serverModel else { return }
        store.put(next)
    }

    /// Название и модель сессии в списке — как в её копии, сверенной с ПК.
    private func showName(_ id: String) {
        guard let local = store.chats[id], let index = chats.firstIndex(where: { $0.id == id }) else { return }
        rawChats[id]?.title = local.title
        if chats[index].title != local.title { chats[index].title = local.title }
        if !local.model.isEmpty, chats[index].modelID != local.model { chats[index].modelID = local.model }
    }

    /// Показывает чат из локальной копии. `false` — её нет.
    @discardableResult
    func showLocal(_ id: String) -> Bool {
        guard let local = store.chats[id] else { return false }
        // Модель телефона отвечает: в памяти переписка новее записанной (в записанной бывает и недописанный ответ).
        if phoneRuns.contains(id), rawChats[id] != nil {
            showMessages(id)
            return true
        }
        rawChats[id] = RawChat(messages: local.messages, updatedAt: local.serverUpdatedAt, title: local.title)
        if chatMeta[id] == nil { chatMeta[id] = ChatMeta(overrides: local.overrides, branch: local.serverBranch ?? "main") }
        if !local.branches.isEmpty { showBranches(of: local) }
        // Длинная переписка разбирается в стороне, иначе шторка встаёт посреди хода. До тех пор — прежняя лента или загрузка.
        if local.messages.count >= 20, activeChatID == id, lives[id] == nil, settling[id] == nil, preview == nil, !local.isTemporary {
            if threadChatID != id || thread.isEmpty {
                thread = threadCache[id] ?? []
                threadChatID = id
                threadState = thread.isEmpty ? .loading : .loaded
            }
            Task { await settleMessages(id) }
            return true
        }
        let items = FeedMessage.build(from: local.messages.map { ChatMessage(json: $0) })
        threadCache[id] = items
        guard activeChatID == id else { return true }
        takeSettled(id, items: items)
        if items != thread { thread = items }
        threadChatID = id
        threadState = .loaded
        return true
    }

    /// Чаты с ПК плюс те, что есть только на телефоне (ещё не дошли до ПК).
    /// Чат, который ПК уже видел, а теперь в списке его нет, удалён на ПК — убираем и копию. Только что отправленный —
    /// не трогаем: список мог собраться раньше.
    func mergeLocal(_ server: [ChatSummary]) -> [ChatSummary] {
        let known = Set(server.map(\.id))
        let recent = Date().timeIntervalSince1970 * 1000 - 120_000
        var extra: [ChatSummary] = []
        for local in store.chats.values where !known.contains(local.id) && !local.isTemporary {
            if local.dirty || local.serverUpdatedAt == 0 || local.changed > recent {
                extra.append(local.summary)
            } else {
                store.remove(local.id)
                phone.forget(local.id)
            }
        }
        return extra.sorted { $0.updatedAt > $1.updatedAt } + server
    }

    /// Сессию удалили: ответ в ней останавливается, копия и память модели уходят.
    func dropPhoneSession(_ id: String) {
        stopRun(id)
        forgetChatState(id)
        if uploads[id] != nil { dropped.insert(id) }
        store.remove(id)
        cache.remove(SiteCache.chat(id))
        phone.forget(id)
        rawChats[id] = nil
        summaryDrafts[id] = nil
    }

    /// Сессии больше нет: её ответ, сжатие и поиск прерываются.
    func stopRun(_ id: String) {
        phoneTasks[id] = nil
        if compacting[id] != nil {
            phone.cancel(PhoneService.compact)
            phone.forget(PhoneService.compact)
        }
        guard phoneRuns.remove(id) != nil else { return }
        phoneFinding[id]?.cancel()
        phone.cancel(id)
    }

    // MARK: - Отправка на ПК

    /// Отправляет сессию на ПК снимком. Отправки одной сессии идут по одной: каждая следующая — с тем, что ответила прошлая.
    func push(_ id: String) async -> PushResult {
        while let running = uploads[id] { _ = await running.value }
        guard let local = store.chats[id], !local.isTemporary, local.dirty else { return PushResult(id: id, outcome: .nothing) }
        // Без входа (`user`) сессия ждёт на телефоне: ответ модели мог закончиться уже на экране входа.
        guard preview == nil, !offline, api != nil, user != nil else { return PushResult(id: id, outcome: .unreachable) }
        let task = Task { () -> PushResult in
            let result = await self.upload(id)
            self.uploads[id] = nil
            self.uploads[result.id] = nil
            return result
        }
        uploads[id] = task
        return await task.value
    }

    private func upload(_ id: String) async -> PushResult {
        func done(_ outcome: PushResult.Outcome) -> PushResult { PushResult(id: id, outcome: outcome) }
        let path = "/api/chats/\(APIClient.pathSafe(id))"
        for _ in 0..<3 {
            let token = api?.token
            guard let api, var local = store.chats[id], local.dirty else { return done(.nothing) }
            // Прошлая отправка могла дойти, а ответ на неё — нет: сперва видно, что там.
            if local.serverUpdatedAt == 0, local.sent != nil {
                switch await meet(local) {
                case .absent:
                    // Пока ПК отвечал, сессию могли дописать: уходит то, что есть сейчас, а не взятая до запроса копия.
                    guard let fresh = store.chats[id], fresh.dirty else { return done(.nothing) }
                    local = fresh
                case .ours(let chat):
                    recognize(id, chat)
                    continue
                case .changed: return await part(id)
                case .stopped(let outcome): return done(outcome)
                }
            }
            // Ветки сделаны без ПК, а сессия там уже есть: такое ПК не примет.
            if local.serverUpdatedAt > 0, !local.branches.isEmpty { return await part(id) }
            local.willSend(PhoneHistory.stamp(local.messages))
            // Новая сессия будет на ПК под этим названием, даже если его ответ не дойдёт.
            if local.serverUpdatedAt == 0 {
                local.serverTitle = local.title
                local.serverModel = local.model
            }
            store.put(local)
            do {
                let answer = try await api.json(path, method: "PUT", body: snapshot(local), timeout: 30)
                // На ПК в этой сессии отвечает его модель: переписку он сейчас не меняет.
                if (answer["locked_by_generation"] as? Bool) == true { return done(.nothing) }
                guard var chat = answer["chat"] as? [String: Any] else { return done(.failed("ПК не вернул сохранённую сессию.")) }
                guard let current = store.chats[id] else {
                    // Сессию удалили, пока она отправлялась.
                    if dropped.remove(id) != nil { _ = try? await api.json(path, method: "DELETE") }
                    return done(.nothing)
                }
                if current.overridesDirty, let taken = try? await sendOverrides(id) { chat["overrides"] = taken }
                return absorb(id, chat, sent: local) ? done(.saved(chat)) : done(.nothing)
            } catch let error as APIError where error.status == 401 {
                await expired(token)
                return done(.unreachable)
            } catch let error as APIError where error.status == 404 {
                // На ПК сессию удалили, а здесь в ней есть новое.
                return await part(id)
            } catch let error as APIError where error.status == 409 {
                switch await meet(local) {
                case .ours(let chat): recognize(id, chat)
                case .absent, .changed: return await part(id)
                case .stopped(let outcome): return done(outcome)
                }
            } catch let error as APIError where error.status == 0 {
                return done(.unreachable)
            } catch is CancellationError {
                return done(.unreachable)
            } catch {
                return done(.failed((error as? APIError)?.message ?? "Не удалось сохранить сессию на ПК."))
            }
        }
        return done(.nothing)
    }

    /// Выбор поиска и баз, сделанный без связи, — на ПК; дальше действует последний, где бы его ни сменили. Вернёт принятый;
    /// `nil` — ПК его не принял, и повторять нечего.
    private func sendOverrides(_ id: String) async throws -> [String: Any]? {
        guard let api, let local = store.chats[id], local.overridesDirty else { return nil }
        let chosen = local.overrides
        var taken = true
        do {
            _ = try await api.json("/api/chats/\(APIClient.pathSafe(id))/overrides", method: "PUT", body: ["overrides": chosen])
        } catch let error as APIError where (400..<500).contains(error.status) && ![401, 408, 429].contains(error.status) {
            taken = false
        }
        // Пока выбор шёл, его могли сменить ещё раз.
        store.settle(id) { if NSDictionary(dictionary: $0.overrides).isEqual(to: chosen) { $0.overridesDirty = false } }
        return taken ? chosen : nil
    }

    /// Вход перестал действовать. Опоздавший отказ прежнего входа новый не отменяет.
    private func expired(_ token: String?) async {
        guard user != nil, api?.token == token else { return }
        await logout(forget: false)
    }

    /// Снимок сессии для ПК: новая уходит вместе с ветками и выбором поиска, известная — только перепиской.
    private func snapshot(_ local: LocalChat) -> [String: Any] {
        var body: [String: Any] = ["id": local.id, "title": local.titleForServer, "messages": local.messages, "model_id": local.model]
        guard local.serverUpdatedAt == 0 else {
            body["updatedAt"] = Int(local.serverUpdatedAt)
            body["expected_branch_id"] = local.serverBranch ?? chatMeta[local.id]?.branch ?? "main"
            return body
        }
        body["createdAt"] = Int(local.created)
        body["overrides"] = local.overrides
        body["pinned"] = local.pinned
        body["expected_branch_id"] = local.branch
        if !local.branches.isEmpty {
            body["branches"] = PhoneHistory.saved(local.tree, messages: local.messages, now: Int(local.created)).branches
            body["active_branch_id"] = local.branch
        }
        return body
    }

    /// Что с этой сессией на ПК.
    private enum Meeting {
        case absent
        /// Там то, что телефон уже видел или сам отправил: можно дописывать.
        case ours([String: Any])
        /// Её поменяли с другого устройства.
        case changed
        case stopped(PushResult.Outcome)
    }

    private func meet(_ local: LocalChat) async -> Meeting {
        guard let api else { return .stopped(.unreachable) }
        let token = api.token
        do {
            let answer = try await api.json("/api/chats/\(APIClient.pathSafe(local.id))")
            guard let chat = answer["chat"] as? [String: Any] else { return .stopped(.failed("ПК не вернул сессию.")) }
            let stamp = PhoneHistory.stamp((chat["messages"] as? [[String: Any]]) ?? [])
            let known = [local.synced, local.sent, PhoneHistory.stamp(local.messages)] + local.unconfirmed
            return known.contains(stamp) ? .ours(chat) : .changed
        } catch let error as APIError where error.status == 404 {
            return .absent
        } catch let error as APIError where error.status == 401 {
            await expired(token)
            return .stopped(.unreachable)
        } catch let error as APIError where error.status != 0 {
            return .stopped(.failed(error.message))
        } catch {
            return .stopped(.unreachable)
        }
    }

    /// ПК знает ровно эту переписку: дальше — с его временем и веткой.
    private func recognize(_ id: String, _ chat: [String: Any]) {
        let time = Self.updatedAt(chat)
        let branch = ChatConfig.text(chat["active_branch_id"]) ?? "main"
        store.settle(id) { local in
            local.serverUpdatedAt = time
            local.serverBranch = branch
            local.synced = PhoneHistory.stamp((chat["messages"] as? [[String: Any]]) ?? [])
            local.sent = nil
            local.unconfirmed = []
            if Self.holds(chat, local.branches) { local.tree = PhoneHistory.Tree() }
            local.meetServer(title: ChatConfig.text(chat["title"]), model: ChatConfig.text(chat["model_id"]))
        }
        showName(id)
        rawChats[id]?.updatedAt = time
        guard store.chats[id]?.branches.isEmpty == true else { return }
        chatMeta[id]?.branch = branch
        chatMeta[id]?.branches = ChatBranch.list(chat["branches"])
    }

    /// Все эти ветки уже есть на ПК.
    private static func holds(_ chat: [String: Any], _ branches: [[String: Any]]) -> Bool {
        let known = Set(ChatBranch.list(chat["branches"]).map(\.id))
        return branches.allSatisfy { known.contains(($0["id"] as? String) ?? "") }
    }

    /// ПК сохранил снимок. Что на телефоне поменяли, пока он летел, остаётся в силе и уйдёт следующим.
    /// `false` — ПК сохранил не то, что отправили.
    private func absorb(_ id: String, _ chat: [String: Any], sent: LocalChat) -> Bool {
        guard let messages = chat["messages"] as? [[String: Any]], PhoneHistory.stamp(messages) == sent.sent else { return false }
        let time = Self.updatedAt(chat)
        let branch = ChatConfig.text(chat["active_branch_id"]) ?? "main"
        store.settle(id) { local in
            local.serverUpdatedAt = time
            local.serverBranch = branch
            local.synced = sent.sent
            local.sent = nil
            local.unconfirmed = []
            if local.changed == sent.changed, local.title == sent.title, local.model == sent.model {
                local.messages = messages
                local.dirty = false
            }
            local.meetServer(title: ChatConfig.text(chat["title"]), model: ChatConfig.text(chat["model_id"]))
            // Ветки теперь на ПК.
            if local.branch == sent.branch, local.branches.count == sent.branches.count, Self.holds(chat, local.branches) {
                local.tree = PhoneHistory.Tree()
            }
        }
        guard let local = store.chats[id] else { return false }
        showName(id)
        rawChats[id]?.updatedAt = time
        // Модель телефона отвечает: её переписка в памяти новее отправленной и заменится сама, когда ответ допишется.
        if !local.dirty, !phoneRuns.contains(id) { rawChats[id] = RawChat(messages: messages, updatedAt: time, title: local.title) }
        if !sent.branches.isEmpty, local.branches.isEmpty {
            chatMeta[id]?.branch = branch
            chatMeta[id]?.branches = ChatBranch.list(chat["branches"])
        }
        return true
    }

    /// Сессию поменяли и на ПК, и на телефоне: переписка телефона становится отдельной сессией «… (с телефона)», чтобы ничего не
    /// потерялось, прежнюю показывает ПК. Пока модель отвечает, имя сессии не меняется — они разойдутся после ответа.
    private func part(_ id: String) async -> PushResult {
        guard !phoneRuns.contains(id), var copy = store.chats[id] else { return PushResult(id: id, outcome: .nothing) }
        let mark = " (с телефона)"
        copy.id = "chat_" + UUID().uuidString.lowercased()
        if !copy.title.hasSuffix(mark) { copy.title += mark }
        copy.serverUpdatedAt = 0
        copy.synced = nil
        copy.sent = nil
        copy.unconfirmed = []
        copy.serverBranch = nil
        copy.serverTitle = nil
        copy.serverModel = nil
        copy.dirty = true
        store.remove(id)
        store.put(copy)
        uploads[copy.id] = uploads[id]
        move(id, to: copy)
        return await upload(copy.id)
    }

    /// Под каким именем сессия сейчас: она могла разойтись с ПК, пока начатое в ней ещё шло.
    func actualID(_ id: String) -> String {
        renamed[id].map(actualID) ?? id
    }

    /// Всё, что приложение помнит о сессии, — под новым именем. Прежнюю сессию оно перечитает с ПК.
    private func move(_ old: String, to copy: LocalChat) {
        let new = copy.id
        renamed[old] = new
        chatSync.forget(old)
        rawChats[new] = rawChats.removeValue(forKey: old)
        rawChats[new]?.updatedAt = 0
        rawChats[new]?.title = copy.title
        drafts.rename(old, to: new)
        let branch = chatMeta[old]?.branch ?? "main"
        chatMeta[old] = nil
        chatMeta[new] = ChatMeta(overrides: copy.overrides, branch: copy.branch)
        showBranches(of: copy)
        threadCache[new] = threadCache.removeValue(forKey: old)
        panelChoices[new] = panelChoices.removeValue(forKey: old)
        // Вопросы открытой ветки остаются отправляемыми: ветка у новой сессии своя.
        queued[new] = queued.removeValue(forKey: old)?.map { item in
            var item = item
            if item.branch == branch { item.branch = copy.branch }
            return item
        }
        outgoing[new] = outgoing.removeValue(forKey: old)
        delivered[new] = delivered.removeValue(forKey: old)
        posts[new] = posts.removeValue(forKey: old)
        if handing.remove(old) != nil { handing.insert(new) }
        contextUsage[new] = contextUsage.removeValue(forKey: old)
        summaryDrafts[new] = summaryDrafts.removeValue(forKey: old)
        lives[new] = lives.removeValue(forKey: old)
        liveRaw[new] = liveRaw.removeValue(forKey: old)
        pendingFinish[new] = pendingFinish.removeValue(forKey: old)
        settling[new] = settling.removeValue(forKey: old)
        phone.rename(old, to: new)
        if !chats.contains(where: { $0.id == new }) { chats.insert(copy.summary, at: 0) }
        if threadChatID == old { threadChatID = new }
        if activeChatID == old { activeChatID = new }
    }

    /// Отправляет на ПК всё, что накопилось без связи. `true` — что-то ушло, и список сессий обновлён; нечего было отправлять —
    /// он и так только что загружен.
    @discardableResult
    func syncPhoneChats() async -> Bool {
        guard preview == nil, !offline, !syncing, user != nil else { return false }
        syncing = true
        defer { syncing = false }
        var sent = false
        for id in store.dirty.map(\.id) where !phoneRuns.contains(id) {
            let result = await push(id)
            // Разошлась с ПК: в списке нужны обе.
            if result.id != id { sent = true }
            switch result.outcome {
            case .saved(let chat):
                sent = true
                await showSaved(result.id, chat)
            case .unreachable: return false
            case .failed, .nothing: continue
            }
        }
        // Переписка уже на ПК, а поиск или базы сменили без связи: уходит только этот выбор.
        for id in store.chats.values.filter({ $0.overridesDirty && !$0.dirty && $0.serverUpdatedAt > 0 }).map(\.id) {
            do { if try await sendOverrides(id) != nil { sent = true } } catch { break }
        }
        if sent { await refreshChats() }
        return sent
    }

    /// Сессия сохранена на ПК: открытая показывается в том виде, в каком он её записал.
    func showSaved(_ id: String, _ chat: [String: Any]) async {
        guard activeChatID == id, lives[id] == nil, store.chats[id]?.dirty == false else { return }
        await apply(chat: chat, to: id)
    }
}
