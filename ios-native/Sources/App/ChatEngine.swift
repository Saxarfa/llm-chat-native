import Foundation
import UIKit

/// Работа чата: загрузка ленты, отправка, живой ответ по потоку событий, остановка, выбор модели.
/// Сервер ведёт генерацию сам; клиент отправляет вопрос и слушает `/api/sync/events`.
extension AppModel {
    // MARK: - Модель

    var activeModelID: String {
        if let chat = activeChat, !chat.modelID.isEmpty { return chat.modelID }
        if !draftModel.isEmpty { return draftModel }
        let usual = ChatConfig.text(settings.shared["model"]) ?? ChatConfig.fallbackModel
        guard offline, !PhoneModelID.isPhone(usual) else { return usual }
        // Без ПК его модель не ответит: берётся последняя модель телефона.
        let here = phone.options.map(\.id)
        return recentModels.first { here.contains($0) } ?? here.first ?? usual
    }

    /// Имя модели, а в чате с актёром — его имя.
    var activeModelName: String {
        activeActor?.name ?? settings.modelName(activeModelID)
    }

    var activeLive: LiveState? {
        guard let id = activeChatID else { return nil }
        return lives[id]
    }

    /// Дописанный ответ, который ждёт сохранённое сообщение (`settling`).
    var activeSettling: LiveState? {
        guard let id = activeChatID else { return nil }
        return settling[id]
    }

    /// Лента получает сохранённые сообщения: дописанный ответ уходит в том же шаге, без кадра,
    /// где его нет вовсе. Раскрытые во время ответа размышления остаются раскрытыми у сообщения.
    func takeSettled(_ id: String, items: [FeedMessage]) {
        guard let done = settling[id] else { return }
        let answer = items.last.flatMap { !$0.isUser && done.replacingID == nil ? $0.id : nil }
        ReasoningOpen.handOver(chat: id, to: answer)
        settling[id] = nil
    }

    /// Сохранённое сообщение так и не пришло: дописанный ответ всё равно уходит.
    func dropSettled(_ id: String) {
        ReasoningOpen.handOver(chat: id, to: nil)
        settling[id] = nil
    }

    /// После входа: настройки аккаунта, список моделей и поток событий.
    func startSession() {
        guard preview == nil else { return }
        phone.start()
        Task {
            await loadSettings()
            await loadFolders()
            await refreshModels()
            await syncPhoneChats()
            await refreshPhoneMemory()
        }
        restartEvents()
    }

    /// Приложение вернулось на экран: соединение могло умереть, пока оно спало.
    func resumed() {
        guard preview == nil, phase == .ready else { return }
        if offline {
            Task { await tryReconnect() }
            return
        }
        restartEvents()
    }

    func loadSettings() async {
        let read = UUID()
        settingsRead = read
        guard !offline, let api, let json = try? await api.json("/api/settings"), !Task.isCancelled,
              settingsRead == read else { return }
        settings = ServerSettings(json: json, chatGPT: settings.chatGPT)
        if let user { store.saveSession(user: user, settings: json) }
    }

    func refreshModels() async {
        guard preview == nil, let api else { return }
        let read = UUID()
        modelRead = read
        modelsLoading = true
        defer { if modelRead == read { modelsLoading = false } }
        let request = ChatConfig.connection(settings.shared, serverURL: serverURL).merging(["kind": "models"]) { _, new in new }
        async let local = try? await api.json("/api/inference/probe", method: "POST", body: request)
        async let studio = try? await api.json("/api/providers/aistudio")
        // Включённые на сайте облачные сервисы, включая каталог подписки ChatGPT.
        async let hosted = try? await api.json("/api/providers/hosted")
        // Порядок важен: [0] — модели ПК, [1] — AI Studio (её список картинок ниже берётся по индексу 1).
        let answers = await [local, studio, hosted]
        guard !Task.isCancelled, modelRead == read else { return }

        var entries: [[String: Any]] = []
        var catalog: [String: [String: Any]] = [:]
        if let raw = answers[0]?["raw"] as? [String: Any], let data = raw["data"] as? [[String: Any]] {
            entries += data
        }
        for answer in answers.dropFirst() {
            entries += (answer?["models"] as? [[String: Any]]) ?? []
            // Модели картинок AI Studio (Nano Banana) сервер отдаёт отдельным списком.
            for item in (answer?["image_models"] as? [Any]) ?? [] {
                if let entry = item as? [String: Any] {
                    entries.append(entry)
                    if let id = entry["id"] as? String { catalog[id] = entry }
                } else if let id = item as? String {
                    entries.append(["id": id])
                }
            }
        }

        if let hostedModels = answers[2]?["models"] as? [[String: Any]] {
            var metadata: [String: ChatGPTModel] = [:]
            for item in hostedModels {
                if let id = item["id"] as? String, ChatGPTModel.has(id) { metadata[id] = ChatGPTModel(item) }
            }
            settings.chatGPT = metadata
        }
        var specs = catalogSpecs
        var seen = Set<String>()
        var result: [ModelOption] = []
        for entry in entries {
            guard let id = entry["id"] as? String, !id.isEmpty, ChatConfig.selectable(id),
                  !ChatConfig.mediaModels.contains(id), seen.insert(id).inserted else { continue }
            specs[id] = PanelSpecs(entry)
            var state = entry["status"] as? String
            if let status = entry["status"] as? [String: Any] { state = status["value"] as? String }
            result.append(ModelOption(id: id, name: settings.modelName(id),
                                      group: ChatConfig.group(of: id), loaded: state == "loaded"))
        }
        // Таймаут одного из трёх запросов не означает, что сервис отключили. А успешный
        // пустой каталог намеренно убирает старые модели именно этого сервиса.
        let studioLoaded = answers[1]?["models"] is [Any] || answers[1]?["image_models"] is [Any]
        models = ModelOption.refreshed(result, previous: models,
                                       local: ChatConfig.dict(answers[0]?["raw"])["data"] is [Any],
                                       studio: studioLoaded, hosted: answers[2]?["models"] is [Any])
        // Список картинок AI Studio — во втором ответе ([1]); третий — облачные сервисы, у них картинок нет.
        if studioLoaded { imageCatalog = catalog }
        let ids = Set(models.map(\.id))
        catalogSpecs = specs.filter { ids.contains($0.key) }
    }

    func selectModel(_ id: String, level: String? = nil) async {
        // Модель телефона грузится сразу, пока пишется вопрос; после ухода на другую отсчёт до выгрузки короче.
        defer { phone.rearm() }
        phone.preload(id)
        if let chatID = activeChatID, store.chats[chatID]?.isTemporary == true, !PhoneModelID.isPhone(id) {
            sendError = "Эта сессия инкогнито есть только на телефоне. Выберите модель телефона или начните новую сессию."
            Haptics.error()
            return
        }
        let entry = PanelEntry(modelID: id, level: level)
        guard level == nil || panelLevelName(entry) != nil else { return }
        let key = activeChatID ?? ""
        let previousChoice = panelChoices[key]
        panelChoices[key] = level == nil ? nil : entry
        rememberModel(id)
        guard id != activeModelID else { return }
        // Отклик даёт само место выбора (строка списка — `Haptics.selection`): второй подряд не нужен.
        guard let chatID = activeChatID, let index = chats.firstIndex(where: { $0.id == chatID }) else {
            draftModel = id
            draftOverrides = ChatConfig.withoutActor(draftOverrides)
            return
        }
        chatSync.metadataChanged(chatID)
        let previous = chats[index].modelID
        chats[index].modelID = id
        // Без связи модель меняется только в копии на телефоне; на ПК уйдёт со снимком чата.
        let later = offline
        store.settle(chatID) { local in
            local.model = id
            if later, !local.isTemporary { local.dirty = true }
        }
        guard preview == nil, !offline, let api, store.chats[chatID]?.isTemporary != true else { return }
        // Сессии на ПК ещё нет — модель уйдёт вместе с ней.
        if let local = store.chats[chatID], local.serverUpdatedAt == 0 { return }
        do {
            _ = try await api.json("/api/chats/\(APIClient.pathSafe(chatID))/metadata", method: "PATCH",
                                   body: ["model_id": id])
            meetServer(chatID, title: nil, model: id)
            await leaveActor(chatID)
        } catch {
            guard self.api === api, let position = chats.firstIndex(where: { $0.id == chatID }),
                  chats[position].modelID == id else { return }
            panelChoices[chatID] = previousChoice
            chats[position].modelID = previous
            store.settle(chatID) { $0.model = previous }
            if activeChatID == chatID { sendError = (error as? APIError)?.message ?? "Не удалось сменить модель." }
        }
    }

    // MARK: - Лента

    /// Загружает ленту активного чата. Вызывается экраном при смене `activeChatID`.
    func loadThread() async {
        // Лента уходящего чата — в кэш как есть, с только что отправленным вопросом:
        // иначе при возврате показывалась старая копия без него, а ответ уже шёл (баг 13.11.2026).
        if let previous = threadChatID, previous != activeChatID, !thread.isEmpty,
           chats.contains(where: { $0.id == previous }) {
            threadCache[previous] = thread
        }
        guard let id = activeChatID else {
            thread = []
            threadState = .idle
            threadChatID = nil
            return
        }
        rememberOpened(id)
        if preview != nil {
            // Снимки без сети: у сессии со своей лентой в кэше (`longThread`) показывается она.
            if let cached = threadCache[id] { thread = cached }
            threadChatID = id
            threadState = .loaded
            return
        }
        if store.chats[id]?.isTemporary == true {
            showLocal(id)
            return
        }
        if offline {
            if !showLocal(id), lives[id] == nil {
                thread = []
                threadChatID = id
                threadState = .failed("Нет связи с ПК. Эта сессия откроется, когда ПК будет доступен.")
            }
            return
        }
        guard let api else { return }
        prepareLiveBlocks()
        if threadChatID == id, lives[id] != nil || settling[id] != nil, !thread.isEmpty {
            // Только что отправленный вопрос уже в ленте — не сбрасываем её на загрузку.
        } else if let cached = threadCache[id] {
            thread = cached
            threadState = .loaded
        } else {
            thread = []
            threadState = .loading
        }
        threadChatID = id
        // Метку можно предъявить только вместе с тем кэшем, из которого показана лента.
        // У копий с телефона свой источник правды и своя синхронизация.
        let cached = threadCache[id] != nil && rawChats[id] != nil && chatMeta[id] != nil && store.chats[id] == nil
        let read = chatSync.read(id, cached: cached)
        checkingThread[id] = read.ticket
        defer { if checkingThread[id] == read.ticket { checkingThread[id] = nil } }
        do {
            let path = "/api/chat/status/\(APIClient.pathSafe(id))?known=\(APIClient.pathSafe(read.known))"
            let status = try await api.json(path)
            guard !Task.isCancelled, activeChatID == id, chatSync.current(read) else { return }
            guard let snapshot = ChatSnapshot(status: status, id: id, known: read.known) else {
                throw APIError(status: 0, message: "Не удалось получить историю сессии.")
            }
            // Снимок мог быть снят до последнего слова по SSE или до отправки вопроса.
            if chatSync.acceptsStream(read), !phoneRuns.contains(id), pendingFinish[id] == nil,
               lives[id]?.sending != true, lives[id]?.stopping != true {
                if snapshot.generating {
                    applyLive(id, event: snapshot.live, instant: true)
                    watch(id)
                } else if lives[id] != nil {
                    finish(id, chat: snapshot.chat, error: nil, notify: false)
                    threadState = .loaded
                    return
                }
            }
            if let chat = snapshot.chat, chatSync.acceptsHistory(read) {
                await apply(chat: chat, to: id, tag: snapshot.tag, generating: snapshot.generating,
                            metadata: read.metadata)
            }
            guard !Task.isCancelled, activeChatID == id, chatSync.current(read) else { return }
            threadState = .loaded
        } catch {
            guard !Task.isCancelled, chatSync.current(read), activeChatID == id else { return }
            if (error as? APIError)?.status == 401 { await logout(forget: false); return }
            if (error as? APIError)?.status == 404, activeChat?.temporary == true {
                activeChatID = nil
                sendError = "Сессия инкогнито завершена."
                return
            }
            if lives[id] == nil, showLocal(id) { return }
            if queued[id]?.first?.failed == true {
                // Первый вопрос мог не дойти до сервера. Он всё ещё доступен для повтора и правки.
                threadState = .loaded
                return
            }
            // Чат, который только создаётся отправкой, сервер ещё может не знать.
            guard thread.isEmpty, lives[id] == nil else { return }
            threadState = .failed((error as? APIError)?.message ?? "Не удалось загрузить сессию.")
        }
    }

    /// Сколько последних открытых сессий держат в памяти ленту и сырые сообщения.
    static let cachedChats = 12

    /// Сессию открыли: она — самая свежая в кэше, самые давние уходят (`trimCaches`).
    func rememberOpened(_ id: String) {
        recentChatIDs.removeAll { $0 == id }
        recentChatIDs.append(id)
        if recentChatIDs.count > Self.cachedChats * 2 {
            recentChatIDs.removeFirst(recentChatIDs.count - Self.cachedChats * 2)
        }
        trimCaches()
    }

    /// Ленты и сырые сообщения — только последних `cachedChats` открытых сессий (аудит 20.11.2026: сырые
    /// сообщения держат картинки вложений в base64, и память росла с каждой открытой сессией).
    /// Не трогаем открытую сессию, сессии с идущим или дописанным ответом и копии чатов телефона:
    /// их сырые сообщения нужны для работы без ПК. Ушедшая из кэша сессия при открытии загрузится заново.
    func trimCaches() {
        let keep = Set(recentChatIDs.suffix(Self.cachedChats))
        for id in Set(threadCache.keys).union(rawChats.keys) where !keep.contains(id) {
            guard id != activeChatID, lives[id] == nil, settling[id] == nil, !phoneRuns.contains(id) else { continue }
            threadCache[id] = nil
            chatSync.forget(id)
            if store.chats[id] == nil { rawChats[id] = nil }
        }
    }

    /// Принимает чат с сервера: параметры для отправки и сообщения для ленты.
    func apply(chat: [String: Any], to id: String, tag: String? = nil, generating: Bool = false,
               metadata: UInt64? = nil) async {
        guard ((chat["id"] as? String) ?? id) == id, let raw = chat["messages"] as? [[String: Any]] else { return }
        if let pending = lives[id]?.pendingUserID, !raw.contains(where: { ($0["id"] as? String) == pending }) { return }
        // Ответ ПК, снятый раньше последней отправки отсюда, ничего нового не несёт.
        let time = Self.updatedAt(chat)
        if let local = store.chats[id], !local.dirty, time > 0, time < local.serverUpdatedAt {
            showLocal(id)
            return
        }
        // Подтверждение очереди — только по сохранённой истории. Один вопрос без ответа
        // (например после неудачного запуска) ещё не означает успешную обработку.
        if let queue = queued[id], !queue.isEmpty {
            let remaining = queue.filter { item in
                !ChatSnapshot.accepted(message: item.messageID, branch: item.branch, chat: chat, generating: generating)
            }
            if remaining.count != queue.count {
                queued[id] = remaining.isEmpty ? nil : remaining
                if activeChatID == id, !remaining.contains(where: { $0.failed }) { sendError = nil }
            }
        }
        // Выбор, сделанный без связи, на ПК ещё не ушёл — он главнее.
        let staleMetadata = metadata.map { $0 != chatSync.metadata(id) } ?? false
        let kept = store.chats[id].flatMap { $0.overridesDirty ? $0.overrides : nil }
        let latest = staleMetadata ? chatMeta[id]?.overrides : nil
        chatMeta[id] = ChatMeta(overrides: kept ?? latest ?? ChatConfig.dict(chat["overrides"]),
                                branch: ChatConfig.text(chat["active_branch_id"]) ?? "main",
                                branches: ChatBranch.list(chat["branches"]))
        if !staleMetadata { update(summary: id, from: chat) }
        // На телефоне есть ответ, которого ПК ещё не видел, — показываем его и досылаем.
        if let local = store.chats[id], local.dirty {
            if phoneRuns.contains(id) {
                // Модель телефона как раз отвечает: правка и вопрос есть пока только здесь.
                showMessages(id)
            } else {
                showLocal(id)
                Task { await syncPhoneChats() }
            }
            return
        }
        let history = chatSync.change(id)
        let latestSummary = staleMetadata ? chats.first { $0.id == id } : nil
        rawChats[id] = RawChat(messages: raw, updatedAt: Self.updatedAt(chat), title: latestSummary?.title ?? ChatConfig.text(chat["title"]))
        // Копию на телефоне обновляем и если сессию продолжила другая модель.
        if let model = latestSummary?.modelID ?? ChatConfig.text(chat["model_id"]), PhoneModelID.isPhone(model) || store.chats[id] != nil {
            persistPhone(id, dirty: false, model: model)
        }
        // Разбор Markdown длинного чата — вне главного потока, вместе со строчной разметкой последних ответов
        // (лента строит 30 последних сообщений): при первой отрисовке абзацы берутся из кэша готовыми.
        let items = await Task.detached(priority: .userInitiated) { () -> [FeedMessage] in
            let items = FeedMessage.build(from: raw.map { ChatMessage(json: $0) })
            InlineMarkdown.warm(items.suffix(30))
            return items
        }.value
        guard chatSync.matches(id, history: history) else { return }
        // Пока текст разбирался, могли задать вопрос — его в этом ответе ПК ещё нет.
        if let pending = lives[id]?.pendingUserID, !raw.contains(where: { ($0["id"] as? String) == pending }) { return }
        // Ранние сообщения лента достраивает у верха (`MessageFeed.loadEarlier`): их строчная разметка — тоже заранее,
        // уже после показа и с низким приоритетом.
        let older = items.dropLast(30).suffix(90)
        if !older.isEmpty {
            Task.detached(priority: .utility) { InlineMarkdown.warm(older) }
        }
        threadCache[id] = items
        if metadata == chatSync.metadata(id) { chatSync.remember(id, history: history, tag: tag) }
        guard activeChatID == id else {
            dropSettled(id)
            return
        }
        if lives[id]?.pendingUserID != nil { lives[id]?.pendingUserID = nil }
        takeSettled(id, items: items)
        if items != thread { thread = items }
        threadChatID = id
        threadState = .loaded
    }

    private func update(summary id: String, from chat: [String: Any]) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        var item = chats[index]
        if let title = ChatConfig.text(chat["title"]) { item.title = title }
        if let model = ChatConfig.text(chat["model_id"]) { item.modelID = model }
        if let pinned = chat["pinned"] as? Bool { item.pinned = pinned }
        if let folder = chat["folder_id"] { item.folderID = folder as? String }
        if let updated = (chat["updatedAt"] as? Double) ?? (chat["updated_at"] as? Double) { item.updatedAt = updated }
        if item != chats[index] { chats[index] = item }
    }

    // MARK: - Отправка и остановка

    /// Отправляет вопрос. `false` — не ушло (текст нужно вернуть в поле ввода).
    func send(_ rawText: String, attachments: [DraftAttachment] = [], queuedItem: QueuedMessage? = nil) async -> Bool {
        // Набранное уже без крайних пробелов (`LongText.compose`), а у вставленного кода отступы нужны.
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : rawText
        let onPhone = PhoneModelID.isPhone(activeModelID)
        guard !text.isEmpty || !attachments.isEmpty, onPhone || preview == nil, !branchBusy else { return false }
        if !onPhone && (offline || api == nil) {
            sendError = "Нет связи с ПК."
            return false
        }
        if let reason = AttachmentPrep.problem(attachments, model: activeModelID) {
            sendError = reason
            Haptics.error()
            return false
        }
        let fromDraft = activeChatID == nil
        var isNew = fromDraft
        if isNew, incognito {
            // «Инкогнито» — временная сессия сервера, а у модели телефона — только в памяти приложения.
            if onPhone {
                startPhoneTemporary(model: activeModelID)
            } else {
                guard let temporaryID = await startTemporary(model: activeModelID), temporaryID == activeChatID else { return false }
            }
            isNew = false
        }
        var id = activeChatID ?? "chat_" + UUID().uuidString.lowercased()
        guard lives[id] == nil else { return false }
        chatSync.change(id, stream: true)

        let model = activeModelID
        let choice = panelChoiceForSend(chat: id, fromDraft: fromDraft, queuedItem: queuedItem)
        rememberModel(model)
        let now = Date().timeIntervalSince1970 * 1000
        let messageID = queuedItem?.messageID ?? "user_\(Int(now))_\(String(UInt32.random(in: 0...UInt32.max), radix: 36))"
        // Картинки кладём под тем же ключом, под каким их потом пришлёт сервер.
        let files = attachments.enumerated().map { index, item -> FeedAttachment in
            let key = ChatMessage.attachmentKey(message: messageID, index: index)
            if item.kind == .image, let bytes = ImageStore.data(item.storeKey) { ImageStore.put(bytes, key: key) }
            return FeedAttachment(id: key, name: item.name, kind: item.kind)
        }
        let question = FeedMessage(id: "\(thread.count)-\(messageID)", rawID: messageID, isUser: true, text: text,
                                   blocks: [], reasoning: "", model: "", attachments: files, arts: [])
        var live = LiveState()
        live.sending = true
        live.pendingUserID = messageID
        live.panelChoice = choice
        lives[id] = live
        sendError = nil
        if isNew {
            chats.insert(ChatSummary(id: id, title: text.isEmpty ? "Новая сессия" : String(text.prefix(42)),
                                     updatedAt: now, modelID: model), at: 0)
            thread = [question]
            threadChatID = id
            threadState = .loaded
            activeChatID = id
        } else {
            if !thread.contains(where: { $0.rawID == messageID }) { thread.append(question) }
            threadState = .loaded
        }
        threadCache[id] = thread
        Haptics.tap()

        if isNew {
            // Параметры, выбранные до первой отправки, становятся параметрами чата.
            chatMeta[id] = ChatMeta(overrides: draftOverrides, branch: "main")
            draftOverrides = [:]
        }
        if onPhone {
            return await startOnPhone(id, model: model, text: text, messageID: messageID, now: now, isNew: isNew,
                                      attachments: attachments)
        }
        guard let api else {
            lives[id] = nil
            return false
        }
        // Пока вопрос не дошёл, он лежит и на диске: выгрузит iOS приложение — вернётся строкой «Не ушло».
        var item = QueuedMessage(text: text, attachments: attachments, branch: chatMeta[id]?.branch ?? "main", model: model,
                                 messageID: messageID, failed: true, panelChoice: choice)
        outgoing[id] = item
        do {
            try await handOver(id)
            // Разошлась с ПК — сессия теперь под другим именем и на своей ветке.
            id = actualID(id)
            let meta = chatMeta[id]
            item.branch = meta?.branch ?? "main"
            guard lives[id]?.content === live.content, self.api === api else {
                // Ход закрыло событие с сайта, а вопрос ещё не отправляли: он остаётся строкой «Не ушло».
                if outgoing.removeValue(forKey: id) != nil { queued[id, default: []].insert(item, at: 0) }
                return true
            }
            var body = ChatConfig.payload(chatID: id, model: model, settings: choice?.applying(to: settings) ?? settings,
                                          overrides: meta?.overrides, branch: item.branch,
                                          serverURL: serverURL, message: text, messageID: messageID,
                                          attachments: attachments.map { ["name": $0.name, "dataUrl": $0.dataURL] })
            let attempt = UUID().uuidString.lowercased()
            body["attempt"] = attempt
            let request = body
            let link = Task { try await api.json("/api/chat/generate", method: "POST", body: request, timeout: 60) }
            posts[id] = PostLink(attempt: attempt, task: link)
            defer { if posts[id]?.attempt == attempt { posts[id] = nil } }
            let answer = try await link.value
            posts[id] = nil
            outgoing[id] = nil
            guard lives[id]?.content === live.content else { return true }
            sent(id)
            if queuedItem != nil || answer["already_running"] != nil || answer["already_completed"] != nil {
                if activeChatID == id { await loadThread() }
            }
            return true
        } catch {
            id = actualID(id)
            let early = error as? HandOver
            // stream_end/stop, закрытие временной сессии и новый ход важнее опоздавшей ошибки POST.
            guard lives[id]?.content === live.content, self.api === api else {
                if early != nil, outgoing[id] != nil { queued[id, default: []].insert(item, at: 0) }
                outgoing[id] = nil
                return true
            }
            let code = (error as? APIError)?.status ?? 0
            if code == 401 {
                // Вход истёк: вопрос ждёт нового входа в черновике своей сессии.
                outgoing[id] = nil
                if !id.hasPrefix(PhoneService.incognito) {
                    let place = isNew ? ComposerDrafts.fresh : id
                    drafts.setText([text, drafts.text(place)].filter { !$0.isEmpty }.joined(separator: "\n\n"), for: place)
                    drafts.setAttachments(attachments + drafts.attachments(place), for: place)
                }
                await logout(forget: false)
                return true
            }
            var uncertain = early.map { $0 == .offline } ?? (code == 0 || code >= 500 || code == 409)
            if uncertain, early == nil {
                let reached = await recoverSend(id, api: api, turn: live.content, message: messageID, branch: item.branch)
                // Подтвердить мог и stream_start, пока статус не доходил.
                guard reached != .accepted, lives[id]?.content === live.content, lives[id]?.sending == true else {
                    outgoing[id] = nil
                    return true
                }
                // «Стоп» успел раньше вопроса: ПК о нём не знает, вопрос возвращается в поле.
                if lives[id]?.stopping == true, reached == .absent { uncertain = false }
            }
            let stopped = lives[id]?.stopping == true
            chatSync.change(id, stream: true)
            lives[id] = nil
            liveRaw[id] = nil
            threadCache[id]?.removeAll { $0.rawID == messageID }
            if threadChatID == id { thread.removeAll { $0.rawID == messageID } }
            if activeChatID == id, !stopped {
                sendError = early?.message ?? (error as? APIError)?.message ?? "Не удалось отправить сообщение."
                Haptics.error()
            }
            defer { outgoing[id] = nil }
            // При потере связи вопрос остаётся за своей сессией (и своим ID), даже если уже
            // открыта другая. Повтор — только вручную. Вызвавшая очередь сама вернёт свой элемент.
            if queuedItem != nil { return false }
            if uncertain || activeChatID != id || queued[id]?.isEmpty == false {
                queued[id, default: []].insert(item, at: 0)
                return true
            }
            if isNew {
                panelChoices[""] = panelChoices.removeValue(forKey: id)
                draftOverrides = chatMeta.removeValue(forKey: id)?.overrides ?? [:]
                chats.removeAll { $0.id == id }
                // Набранное, пока вопрос уходил, — в поле новой сессии, вместе с ним.
                drafts.join(id, to: ComposerDrafts.fresh)
                forgetChatState(id)
                activeChatID = nil
                draftModel = model
            }
            return false
        }
    }

    /// Почему переписка телефона не дошла до ПК раньше вопроса.
    private enum HandOver: Error, Equatable {
        case stopped, offline, refused(String)

        var message: String {
            switch self {
            case .stopped, .offline: return "Нет связи с ПК."
            case .refused(let reason): return reason
            }
        }
    }

    /// Последний ответ модели телефона уходит на ПК раньше, чем спросят его модель: иначе она отвечает не на ту
    /// переписку, а сессия расходится надвое. Имя сессии при этом может смениться (`actualID`).
    private func handOver(_ session: String) async throws {
        var id = session
        for _ in 0..<3 {
            guard let local = store.chats[id], !local.isTemporary, local.dirty || uploads[id] != nil else { return }
            let now = id, box = PushBox()
            lives[id]?.phase = "Отправляю переписку на ПК…"
            handing.insert(id)
            defer { handing.subtract([now, actualID(now)]) }
            Task { box.result = await push(now) }
            // «Стоп» не ждёт, пока уйдут фотографии: снимок догрузится сам, а вопрос вернётся сразу.
            while box.result == nil {
                if lives[actualID(now)]?.stopping == true { throw HandOver.stopped }
                try await Task.sleep(for: .milliseconds(50))
            }
            id = actualID(now)
            if lives[id]?.stopping == true { throw HandOver.stopped }
            guard let result = box.result, store.chats[id]?.dirty == true else { return }
            switch result.outcome {
            // Пока снимок летел, в сессии что-то поменяли: уходит ещё один.
            case .saved: continue
            case .unreachable: throw HandOver.offline
            case .failed(let reason): throw HandOver.refused("ПК не принял переписку этой сессии: \(reason)")
            case .nothing: throw HandOver.refused(Self.notNow)
            }
        }
        if store.chats[id]?.dirty == true { throw HandOver.refused(Self.notNow) }
    }

    private static let notNow = "ПК сейчас не принимает переписку этой сессии. Повторите через несколько секунд."

    /// Ответ `push` для того, кто ждёт его, не отменяя.
    private final class PushBox {
        var result: PushResult?
    }

    private func sent(_ id: String) {
        lives[id]?.sending = false
        lastEventAt[id] = Date()
        askedHere.insert(id)
        if eventsTask == nil { restartEvents() }
        watch(id)
    }

    /// Дошёл ли вопрос до ПК; `unknown` — спросить не удалось.
    private enum Reached { case accepted, absent, unknown }

    /// Проверяем именно серверный снимок, а не оптимистическую строку в ленте. Не отправляем
    /// вопрос второй раз и не затираем поток, если за время проверки уже пришло новое слово.
    /// Отправку отозвал «Стоп» — сохранённый вопрос засчитывается и без ответа.
    private func recoverSend(_ id: String, api: APIClient, turn: LiveText, message: String, branch: String) async -> Reached {
        let read = chatSync.read(id, cached: false)
        let status: [String: Any]
        do {
            status = try await api.json("/api/chat/status/\(APIClient.pathSafe(id))", timeout: 10)
        } catch {
            return (error as? APIError)?.status == 404 ? .absent : .unknown
        }
        guard let snapshot = ChatSnapshot(status: status, id: id), lives[id]?.content === turn else { return .unknown }
        let stopped = lives[id]?.stopping == true
        guard snapshot.accepted(message: message, branch: branch) || (stopped && snapshot.holds(message: message)) else { return .absent }
        sent(id)
        guard chatSync.acceptsStream(read), !Task.isCancelled else { return .accepted }
        if snapshot.generating {
            applyLive(id, event: snapshot.live, instant: true)
            if stopped { await halt(id) }
        } else {
            finish(id, chat: snapshot.chat, error: nil, notify: false)
        }
        return .accepted
    }

    /// Просит модель ответить заново. Прежний ответ остаётся на сервере вариантом.
    func regenerate(_ message: FeedMessage) async {
        guard let id = activeChatID, lives[id] == nil, preview == nil else { return }
        if PhoneModelID.isPhone(activeModelID) {
            await regenerateOnPhone(message)
            return
        }
        chatSync.change(id, stream: true)
        var live = LiveState()
        live.sending = true
        live.replacingID = message.rawID
        lives[id] = live
        sendError = nil
        Haptics.tap()
        let result = await launch(id, path: "/api/chat/regenerate") { id in
            var body = requestBody(for: id)
            body["message_id"] = message.rawID
            return body
        }
        if result == .expired { await logout(forget: false) }
    }

    /// Меняет текст своего сообщения; всё, что было после него, сервер убирает в отдельную ветку.
    func edit(_ message: FeedMessage, text rawText: String) async -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = activeChatID, lives[id] == nil, preview == nil else { return false }
        guard !text.isEmpty || !message.attachments.isEmpty else { return false }
        if PhoneModelID.isPhone(activeModelID) { return await editOnPhone(message, text: text) }
        chatSync.change(id, stream: true)
        var live = LiveState()
        live.sending = true
        lives[id] = live
        sendError = nil
        Haptics.tap()
        let before = thread
        if let index = thread.firstIndex(where: { $0.rawID == message.rawID }) {
            var kept = Array(thread.prefix(index))
            kept.append(FeedMessage(id: message.id, rawID: message.rawID, isUser: true, text: text, blocks: [],
                                    reasoning: "", model: "", attachments: message.attachments, arts: []))
            thread = kept
        }
        let result = await launch(id, path: "/api/chat/edit") { id in
            var body = requestBody(for: id)
            body["message_id"] = message.rawID
            body["new_content"] = text
            return body
        }
        switch result {
        case .sent: return true
        case .expired:
            // Вход истёк: исправленный текст ждёт нового входа в черновике своей сессии.
            keepText(text, in: actualID(id))
            await logout(forget: false)
            return true
        case .failed:
            // Прежняя переписка возвращается сразу: без связи перечитать её неоткуда.
            let now = actualID(id)
            threadCache[now] = before
            guard activeChatID == now else { return false }
            thread = before
            await loadThread()
            // Ответ на запрос мог потеряться, а сама правка — дойти.
            return activeChatID == now && thread.contains { $0.rawID == message.rawID && $0.text == text }
        }
    }

    /// Правка не ушла: она открывается снова, с исправленным текстом (сайт тоже оставляет её открытой). Если тем
    /// временем открыли другую сессию, текст ждёт в черновике своей.
    func returnEdit(_ message: FeedMessage, text: String, to session: String?) {
        guard let session else { return }
        let id = actualID(session)
        guard activeChatID == id, editing == nil else {
            keepText(text, in: id)
            return
        }
        editing = thread.first { $0.rawID == message.rawID } ?? message
        editingText = text
    }

    /// Текст, который не ушёл, — в черновик своей сессии, перед набранным. У закрытой «Инкогнито» черновика нет.
    private func keepText(_ text: String, in id: String) {
        guard let chat = chats.first(where: { $0.id == id }), !chat.temporary || activeChatID == id else { return }
        let place = chat.temporary ? ComposerDrafts.temporary : id
        drafts.setText([text, drafts.text(place)].filter { !$0.isEmpty }.joined(separator: "\n\n"), for: place)
    }

    /// Параметры генерации открытого чата — те же, что уходят с новым сообщением.
    private func requestBody(for id: String) -> [String: Any] {
        let meta = chatMeta[id]
        var body = ChatConfig.payload(chatID: id, model: activeModelID, settings: panelSettings, overrides: meta?.overrides,
                                      branch: meta?.branch ?? "main", serverURL: serverURL, message: "", messageID: "")
        for key in ["message", "message_id", "attachments"] { body.removeValue(forKey: key) }
        return body
    }

    private enum Launch { case sent, failed, expired }

    /// Запускает на сервере правку или перегенерацию и принимает обновлённую ленту.
    private func launch(_ session: String, path: String, body: (String) -> [String: Any]) async -> Launch {
        guard let api, let turn = lives[session]?.content else { return .failed }
        var id = session
        do {
            // Правят и повторяют и ответ модели телефона, которого ПК ещё не видел.
            try await handOver(id)
            id = actualID(id)
            guard lives[id]?.content === turn else { return .failed }
            let answer = try await api.json(path, method: "POST", body: body(id), timeout: 60)
            guard lives[id]?.content === turn else { return .sent }
            sent(id)
            if let chat = answer["chat"] as? [String: Any] { await apply(chat: chat, to: id) }
            // «Стоп» нажали, пока запрос был в пути.
            if lives[id]?.content === turn, lives[id]?.stopping == true { await halt(id) }
            return .sent
        } catch {
            id = actualID(id)
            let early = error as? HandOver
            guard lives[id]?.content === turn else { return early == nil ? .sent : .failed }
            lives[id] = nil
            liveRaw[id] = nil
            if (error as? APIError)?.status == 401 { return .expired }
            if activeChatID == id, early != .stopped {
                sendError = early?.message ?? (error as? APIError)?.message ?? "Не удалось выполнить запрос."
                Haptics.error()
            }
            return .failed
        }
    }

    func stop() async {
        if let id = activeChatID, phoneRuns.contains(id), lives[id]?.stopping != true {
            stopOnPhone(id)
            return
        }
        // Ответ модели телефона уже написан и только дописывается на экране — показать его сразу.
        if let id = activeChatID, pendingFinish[id]?.here == true {
            lives[id]?.stopping = true
            finish(id, chat: nil, error: nil, notify: true, here: true)
            return
        }
        guard let id = activeChatID, let turn = lives[id]?.content, lives[id]?.stopping != true, let api else { return }
        chatSync.change(id, stream: true)
        lives[id]?.stopping = true
        Haptics.tap()
        guard let link = posts[id] else {
            // Уходит переписка телефона, правка или «ответить заново»: на ПК останавливать ещё нечего. Ход остановит
            // тот, кто его начал, — `handOver`, `launch` или `recoverSend`.
            if handing.contains(id) || lives[id]?.sending == true { return }
            await halt(id)
            return
        }
        // Вопрос ещё в пути — ПК называют именно его: он остановит ответ, даже если вопрос придёт позже «Стопа».
        do {
            _ = try await api.json("/api/chat/stop", method: "POST", body: ["chat_id": id, "attempt": link.attempt], timeout: 10)
        } catch {
            guard lives[id]?.content === turn else { return }
            if posts[id]?.attempt != link.attempt {
                stopFailed(id, error)
                return
            }
        }
        // Вложения всё ещё грузятся или пропала связь: отправка отзывается, вопрос вернёт `send`.
        if posts[id]?.attempt == link.attempt {
            link.task.cancel()
        } else if lives[id]?.content === turn {
            finish(id, chat: nil, error: nil, notify: false)
        }
    }

    /// Останавливает ход, который ПК уже ведёт. Он отвечает, когда сохранил написанную часть ответа.
    private func halt(_ id: String) async {
        guard let api, let turn = lives[id]?.content else { return }
        do {
            _ = try await api.json("/api/chat/stop", method: "POST", body: ["chat_id": id], timeout: 60)
            guard lives[id]?.content === turn else { return }
            finish(id, chat: nil, error: nil, notify: false)
        } catch {
            guard lives[id]?.content === turn else { return }
            stopFailed(id, error)
        }
    }

    private func stopFailed(_ id: String, _ error: Error) {
        lives[id]?.stopping = false
        if activeChatID == id { sendError = (error as? APIError)?.message ?? "Не удалось остановить ответ." }
    }

    /// Страховка от пропущенного события конца ответа: если поток молчит, спросить сервер.
    private func watch(_ id: String) {
        guard watching[id] == nil else { return }
        let token = UUID()
        watching[id] = token
        Task {
            defer { if watching[id] == token { watching[id] = nil } }
            while lives[id] != nil, watching[id] == token, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard watching[id] == token, let live = lives[id], !live.sending, !live.stopping,
                      !phoneRuns.contains(id), pendingFinish[id] == nil, let api else { continue }
                if Date().timeIntervalSince(lastEventAt[id] ?? .distantPast) < 20 { continue }
                lastEventAt[id] = Date()
                if activeChatID == id {
                    await loadThread()
                    continue
                }
                let read = chatSync.read(id, cached: false)
                guard let status = try? await api.json("/api/chat/status/\(APIClient.pathSafe(id))"),
                      let snapshot = ChatSnapshot(status: status, id: id), watching[id] == token,
                      lives[id]?.content === live.content, chatSync.acceptsStream(read), chatSync.acceptsHistory(read),
                      !phoneRuns.contains(id), pendingFinish[id] == nil else { continue }
                if snapshot.generating {
                    applyLive(id, event: snapshot.live, instant: true)
                } else {
                    finish(id, chat: snapshot.chat, error: nil, notify: false)
                }
            }
        }
    }

    /// Больше не принимать отложенные чтения этой сессии, включая разбор длинного ответа.
    func forgetChatState(_ id: String) {
        panelChoices[id] = nil
        chatSync.forget(id)
        checkingThread[id] = nil
        watching[id] = nil
        lastEventAt[id] = nil
        pendingFinish[id] = nil
        settling[id] = nil
        queued[id] = nil
        outgoing[id] = nil
        posts.removeValue(forKey: id)?.task.cancel()
        contextUsage[id] = nil
        chatMeta[id] = nil
        rawChats[id] = nil
        threadCache[id] = nil
        askedHere.remove(id)
        drafts.remove(id)
        contextInfos[id] = nil
    }

    // MARK: - Поток событий

    func restartEvents() {
        eventsTask?.cancel()
        eventsTask = nil
        guard preview == nil, phase == .ready, let api else { return }
        eventsTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    for try await event in api.events() {
                        guard let self, !Task.isCancelled, self.api === api else { return }
                        self.handle(event)
                    }
                } catch let error as APIError where error.status == 401 {
                    guard !Task.isCancelled, self?.api === api else { return }
                    await self?.logout(forget: false)
                    return
                } catch is StreamDeltas.Gap {
                    // Дельта без базы: связь цела, сразу новое соединение — текст придёт целиком.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                } catch {
                    // Обрыв связи: ниже пауза и новая попытка.
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func handle(_ event: [String: Any]) {
        if let owner = event["user_id"], !(owner is NSNull), String(describing: owner) != user.map({ String($0.id) }) { return }
        let type = (event["type"] as? String) ?? ""
        switch type {
        case "connected":
            // Первое соединение идёт сразу после загрузки; догонять нужно только после обрыва.
            if eventsConnectedOnce, let api {
                memoryRevision += 1
                presetRevision += 1
                knowledgeRevision += 1
                summaryRevision += 1
                Task {
                    guard self.api === api, phase == .ready else { return }
                    await syncPhoneChats()
                    guard self.api === api, phase == .ready else { return }
                    await refreshChats()
                    guard self.api === api, phase == .ready else { return }
                    await loadThread()
                }
                Task { await loadSettings(); await refreshModels() }
                // Открытая студия: пока связи не было, черновик могли поменять на ПК.
                if screen == .studio { Task { await studio.refreshSettings() } }
            }
            eventsConnectedOnce = true
            return
        case "auth_expired":
            Task { await logout(forget: false) }
            return
        case "settings_updated":
            Task { await loadSettings() }
            return
        case "user_profile_updated":
            // Имя или фото поменяли на сайте.
            let fresh = ChatConfig.dict(event["user"])
            if !fresh.isEmpty, let data = try? JSONSerialization.data(withJSONObject: fresh),
               let decoded = try? JSONDecoder().decode(User.self, from: data), decoded.id == user?.id {
                user = decoded
            }
            return
        case "provider_models_updated", "model_runtime_updated":
            Task { await refreshModels() }
            return
        case "chat_trash_updated":
            trashRevision += 1
            return
        case "chat_folders_updated":
            Task {
                await loadFolders()
                await refreshChats()
            }
            return
        case "all_chats_cleared", "project_data_restored":
            Task { await refreshChats() }
            return
        case "workspace_presets_updated":
            presetRevision += 1
            return
        case "memory_updated":
            memoryRevision += 1
            Task { await refreshPhoneMemory() }
            return
        case "knowledge_updated":
            knowledgeRevision += 1
            return
        case "image_settings_updated":
            studio.receive(event)
            return
        case "image_completed":
            if screen == .studio { Task { await studio.refreshCompletedJobs() } }
            return
        default:
            break
        }

        guard let id = event["chat_id"] as? String, !id.isEmpty else { return }
        if id.hasPrefix(PhoneService.incognito), !chats.contains(where: { $0.id == id && $0.temporary }) { return }
        if type.hasPrefix("stream_") {
            guard !phoneRuns.contains(id) else { return }
            lastEventAt[id] = Date()
            chatSync.chunk(id)
        }
        switch type {
        case "chat_context_updated":
            contextInfos[id] = nil
            if activeChatID == id { summaryRevision += 1 }
        case "chat_deleted":
            dropPhoneSession(id)
            unread.remove(id)
            chats.removeAll { $0.id == id }
            lives[id] = nil
            liveRaw[id] = nil
            threadCache[id] = nil
            if activeChatID == id { activeChatID = nil }
        case "stream_start":
            chatSync.change(id)
            if pendingFinish[id] != nil {
                // Сайт уже начал следующий ход, пока телефон ещё выводил конец предыдущего.
                pendingFinish[id] = nil
                liveRaw[id] = nil
                lives[id] = nil
            }
            let known = lives[id] != nil
            var live = lives[id] ?? LiveState()
            if let phase = ChatConfig.text(event["phase"]) { live.phase = phase }
            if let message = live.pendingUserID, ChatConfig.dict(event["user_message"])["id"] as? String == message {
                live.sending = false
                askedHere.insert(id)
            }
            if (event["is_regenerate"] as? Bool) == true, let target = ChatConfig.text(event["target_message_id"]) {
                live.replacingID = target
            }
            lives[id] = live
            if !chats.contains(where: { $0.id == id }) {
                Task { await refreshChats() }
            } else {
                update(summary: id, from: ["title": event["title"] ?? NSNull()])
            }
            // Вопрос задан с другого устройства — подтянуть его в открытую ленту.
            if !known, activeChatID == id {
                Task { if activeChatID == id { await loadThread() } }
            }
            watch(id)
        case "stream_chunk", "stream_phase", "stream_tool", "stream_image":
            applyLive(id, event: event)
            watch(id)
        case "stream_end", "stream_stop":
            let message = event["final_message"] as? [String: Any]
            let failure = ChatConfig.text(ChatConfig.dict(message?["metrics"])["error"])
            finish(id, chat: event["chat"] as? [String: Any], error: failure, notify: type == "stream_end")
        case "chat_updated":
            let revision = chatSync.change(id)
            if activeChatID == id, lives[id] == nil {
                Task {
                    guard activeChatID == id, chatSync.matches(id, history: revision) else { return }
                    if let chat = event["chat"] as? [String: Any], chat["messages"] is [[String: Any]] {
                        await apply(chat: chat, to: id)
                    } else { await loadThread() }
                }
            } else {
                threadCache[id] = nil
                // Конец ответа ещё дописывается на экране: закончит его эта копия, а не пришедшая с концом потока.
                if pendingFinish[id]?.here == false {
                    let chat = event["chat"] as? [String: Any]
                    pendingFinish[id]?.chat = chat?["messages"] is [[String: Any]] ? chat : nil
                }
            }
        case "chat_metadata":
            chatSync.metadataChanged(id)
            update(summary: id, from: event)
            meetServer(id, title: ChatConfig.text(event["title"]), model: ChatConfig.text(event["model_id"]))
        case "chat_preferences":
            chatSync.metadataChanged(id)
            if let overrides = event["overrides"] as? [String: Any] { chatMeta[id]?.overrides = overrides }
        default:
            break
        }
    }

    /// Ответ закончен или остановлен: убрать живую строку и показать сохранённые сообщения.
    /// `here` — сообщения уже записаны на самом телефоне (ответ его модели).
    func finish(_ id: String, chat: [String: Any]?, error: String?, notify: Bool, here: Bool = false) {
        let history = chatSync.change(id, stream: true)
        let metadata = chatSync.metadata(id)
        watching[id] = nil
        lastEventAt[id] = nil
        // Последний кусок текста ещё не допоказан — сначала плавно дописать его, потом закончить.
        if error == nil, id == activeChatID, let live = lives[id], !live.stopping,
           let raw = liveRaw[id], raw.text != live.text {
            pendingFinish[id] = (chat: chat, notify: notify, here: here)
            startReveal()
            return
        }
        pendingFinish[id] = nil
        let wasLive = lives[id] != nil
        // Ответ стоит на месте, пока не придёт сохранённое сообщение (`takeSettled`).
        if error == nil, id == activeChatID, var done = lives[id] {
            done.isThinking = false
            done.stopping = false
            settling[id] = done
        } else {
            ReasoningOpen.handOver(chat: id, to: nil)
        }
        lives[id] = nil
        liveRaw[id] = nil
        if notify, wasLive, error == nil {
            markUnreadIfHidden(id)
        } else if !notify {
            askedHere.remove(id)
        }
        if let index = chats.firstIndex(where: { $0.id == id }), index != 0, !chats[index].pinned {
            let item = chats.remove(at: index)
            chats.insert(item, at: 0)
        }
        // Если сообщение так и не пришло (ошибка, ранний выход), дописанный ответ всё равно уходит.
        if here {
            Task {
                await settleMessages(id)
                dropSettled(id)
            }
        } else if chat != nil || activeChatID == id {
            let held = settling[id]?.content
            Task {
                defer { if let held, settling[id]?.content === held { dropSettled(id) } }
                guard chatSync.matches(id, history: history) else { return }
                if let chat, chat["messages"] is [[String: Any]] {
                    await apply(chat: chat, to: id, metadata: metadata)
                } else if activeChatID == id { await loadThread() }
            }
        } else {
            threadCache[id] = nil
        }
        guard activeChatID == id else { return }
        if let error {
            // Ошибка ответа с ПК уже стоит в самом ответе (`metrics.error`); у модели телефона записи о ней нет.
            if here { sendError = error }
            Haptics.error()
        } else if notify, wasLive {
            Haptics.success()
        }
    }

    func applyLive(_ id: String, event: [String: Any], instant: Bool = false) {
        var raw = liveRaw[id] ?? (text: lives[id]?.text ?? "", reasoning: lives[id]?.reasoning ?? "")
        if let text = event["text"] as? String { raw.text = text }
        if let reasoning = event["reasoning"] as? String { raw.reasoning = reasoning }
        liveRaw[id] = raw

        var live = lives[id] ?? LiveState()
        if let phase = ChatConfig.text(event["phase"]) { live.phase = phase }
        if let thinking = event["is_thinking"] as? Bool { live.isThinking = thinking }
        if event["generated_images"] != nil { live.arts = FeedArt.list(event["generated_images"]) }
        if let raw = event["sources"] {
            let sources = FeedSource.list(raw)
            if live.content.sources != sources { live.content.sources = sources }
        }
        if let raw = event["tool_events"] {
            let steps = WebStep.list(raw)
            if live.content.webSteps != steps { live.content.webSteps = steps }
        }
        if let count = (event["contextUsed"] as? NSNumber)?.intValue, count >= 0 {
            let capacity = (event["contextSize"] as? NSNumber).map(\.intValue).flatMap { $0 > 0 ? $0 : nil }
            let usage = ContextUsage(used: count, capacity: capacity ?? live.content.usage?.capacity ?? contextUsage[id]?.capacity,
                                     estimated: (event["contextEstimated"] as? Bool) != false)
            // Живой счётчик обновляет только собственный индикатор, не словарь всех потоков.
            if live.content.usage != usage { live.content.usage = usage }
        }
        if (event["is_regenerate"] as? Bool) == true, let target = ChatConfig.text(event["target_message_id"]) {
            live.replacingID = target
        }
        if instant {
            // Снимок уже идущего ответа показываем целиком, а не печатаем заново.
            live.content.setReasoning(raw.reasoning)
            live.content.show(raw.text, parse: id == activeChatID)
        }
        // Текст живёт в `live.content`: состояние в `lives` меняется только при смене этапа, флагов и картинок.
        if live != lives[id] { lives[id] = live }
        startReveal()
    }

    /// Текст приходит рывками (AI Studio — крупными кусками), а в ленту выводится плавно:
    /// ~30 раз в секунду показывается ещё часть накопленного.
    private func startReveal() {
        guard !liveFlushScheduled else { return }
        liveFlushScheduled = true
        Task {
            while revealStep() {
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
            liveFlushScheduled = false
            settleFlow()
        }
    }

    /// Вывод догнал полученный текст. Если за ~0,4 с новых слов не пришло, мягкий край у конца ответа гаснет;
    /// пришли — край остаётся (следующий конец вывода проверит снова).
    private func settleFlow() {
        let flowing = lives.values.map(\.content).filter(\.flowing)
        guard !flowing.isEmpty else { return }
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            for content in flowing where content.flowing && Date().timeIntervalSince(content.lastReveal) >= 0.4 {
                content.flowing = false
            }
        }
    }

    /// Один шаг вывода. `true` — на экране ещё не весь полученный текст.
    /// Шаг меняет только `live.content` (`LiveText`): перерисовывается строка живого ответа, а не лента и поле
    /// ввода. Разметка разбирается с начала предпоследнего блока, длина текста не пересчитывается на каждом шаге.
    private func revealStep() -> Bool {
        var more = false
        for (id, raw) in liveRaw {
            guard let live = lives[id] else { continue }
            let content = live.content
            let firstText = content.text.isEmpty && !raw.text.isEmpty
            content.setReasoning(raw.reasoning)
            if content.text != raw.text {
                if id == activeChatID {
                    // Длина полученного текста считается раз на событие сервера, показанного — помнится с прошлого шага.
                    if content.source != raw.text {
                        content.source = raw.text
                        content.sourceCount = raw.text.count
                    }
                    let total = content.sourceCount
                    if content.shownCount < 0 { content.shownCount = content.text.count }
                    let shown = min(content.shownCount, total)
                    let next = Self.pacedEnd(content, text: raw.text, shown: shown, total: total,
                                             closing: pendingFinish[id] != nil)
                    content.show(next == total ? raw.text : String(raw.text.prefix(next)), count: next, parse: true)
                    if next < total { more = true }
                    if next > shown {
                        content.lastReveal = Date()
                        if !content.flowing { content.flowing = true }
                        // Лёгкий толчок вместе с новыми словами (как в ChatGPT); первый кусок отмечен нажатием ниже.
                        if !firstText, screen == .chat, UIApplication.shared.applicationState == .active { Haptics.stream() }
                    }
                } else {
                    // Разметку разбираем только для чата на экране.
                    content.show(raw.text, parse: false)
                }
            }
            if firstText, id == activeChatID { Haptics.tap() }
        }
        // Ответы, которые сервер уже закончил, а лента только что допоказала.
        let ready = pendingFinish.keys.filter { id in
            lives[id] == nil || liveRaw[id] == nil || lives[id]?.text == liveRaw[id]?.text
        }
        for id in ready {
            guard let done = pendingFinish.removeValue(forKey: id), lives[id] != nil else { continue }
            finish(id, chat: done.chat, error: nil, notify: done.notify, here: done.here)
        }
        return more
    }

    /// Докуда показать текст на этом шаге. Ровный вывод (выбор пользователя 23.11.2026): вывод держит запас
    /// около секунды и тратит его с плавно меняющимся темпом, поэтому паузы сети и крупные куски AI Studio
    /// не становятся рывками текста; к концу ответа запас тратится быстрее. Раньше шаг брал долю накопленного:
    /// кусок проносился, а потом вывод стоял до следующего.
    static func pacedEnd(_ content: LiveText, text: String, shown: Int, total: Int, closing: Bool) -> Int {
        let now = Date()
        let step = min(0.1, content.lastStep.map { now.timeIntervalSince($0) } ?? 1.0 / 30)
        content.lastStep = now
        let backlog = total - shown
        let target = streamPace(backlog: backlog, closing: closing)
        // Первые слова ответа — сразу, без разгона.
        content.pace = shown == 0 ? target : content.pace + (target - content.pace) * min(1, step * 6)
        content.credit = min(content.credit + content.pace * step, 40)
        guard backlog > 0, content.credit >= 1 else { return shown }
        var next = min(total, shown + Int(content.credit))
        // Текст выходит словами, а не буквами: край показа не останавливается посреди слова
        // (так выводят Claude и ChatGPT; полслова мигало и читалось как набор на клавиатуре).
        if next < total { next = wordEnd(text, from: next, total: total) }
        content.credit -= Double(next - shown)
        return next
    }

    /// Темп, к которому тянется вывод, знаков в секунду: накопленное — за 1,2 с, после конца ответа — за 0,45 с.
    nonisolated static func streamPace(backlog: Int, closing: Bool) -> Double {
        guard backlog > 0 else { return 0 }
        let pace = Double(backlog) / (closing ? 0.45 : 1.2)
        return min(1500, max(closing ? 70 : 40, pace))
    }

    /// Конец слова, на котором остановился вывод (`offset` — в символах `Character`): показ доходит до пробела или
    /// перевода строки. Длинное «слово» (ссылка, код без пробелов) дальше `limit` знаков не ждём — тогда край
    /// остаётся где был. Слово, которое ещё не дописано сервером, показывается целиком до конца полученного.
    nonisolated static func wordEnd(_ text: String, from offset: Int, total: Int, limit: Int = 24) -> Int {
        guard offset > 0, offset < total else { return offset }
        var index = text.index(text.startIndex, offsetBy: offset)
        var position = offset
        while position < total, position - offset < limit {
            if text[index].isWhitespace { return position }
            index = text.index(after: index)
            position += 1
        }
        return position == total ? total : offset
    }

    /// Открыли чат с идущим ответом, разметка которого не разбиралась в фоне.
    func prepareLiveBlocks() {
        guard let id = activeChatID, let live = lives[id], live.blocks.isEmpty, !live.text.isEmpty else { return }
        live.content.show(live.text, parse: true)
    }
}
