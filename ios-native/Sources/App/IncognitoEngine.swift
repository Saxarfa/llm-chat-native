import Foundation

/// «Инкогнито» и непрочитанные ответы — как у приложения Claude.
///
/// «Инкогнито» — временный чат сервера (как «Временный чат» на сайте, `temporary_chats.py`): он живёт
/// в памяти сервера, не попадает в историю и поиск, модель в нём не пишет память и не создаёт картинки.
/// Доступ к нему есть только у того, кто прислал тот же заголовок `X-Temporary-Session`
/// (`APIClient.temporarySession`, один на запуск приложения), — в том числе к его событиям в потоке.
/// Сервер сам забывает такой чат через 6 часов без запросов.
extension AppModel {
    /// Призрак в шапке: в новой сессии включает и выключает режим, в открытой временной — закрывает её.
    func toggleIncognito() {
        Haptics.tap()
        if activeChat?.temporary == true {
            incognito = false
            activeChatID = nil
            return
        }
        // Набранное остаётся в поле: режим переключают и посреди вопроса.
        let from = draftKey
        incognito.toggle()
        if from != draftKey, drafts.text(draftKey).isEmpty, drafts.attachments(draftKey).isEmpty, drafts.pastes(draftKey).isEmpty { drafts.move(from, to: draftKey) }
    }

    /// Создаёт временную сессию на сервере перед первым вопросом и открывает её.
    /// `nil` — не получилось (текст ошибки уже в `sendError`).
    func startTemporary(model: String) async -> String? {
        guard let api else { return nil }
        do {
            let answer = try await api.json("/api/temporary-chats", method: "POST", body: ["model": model], timeout: 30)
            guard let chat = answer["chat"] as? [String: Any], let id = ChatConfig.text(chat["id"]) else {
                throw APIError(status: 0, message: "Сервер не создал временную сессию.")
            }
            guard self.api === api, activeChatID == nil, incognito, model == activeModelID else {
                _ = try? await api.json("/api/temporary-chats/\(APIClient.pathSafe(id))/close", method: "POST", timeout: 45)
                return nil
            }
            var summary = ChatSummary(id: id, title: "Инкогнито", updatedAt: Date().timeIntervalSince1970 * 1000,
                                      modelID: ChatConfig.text(chat["model_id"]) ?? model)
            summary.temporary = true
            chats.insert(summary, at: 0)
            chatMeta[id] = ChatMeta(overrides: draftOverrides, branch: "main")
            draftOverrides = [:]
            thread = []
            threadChatID = id
            threadState = .loaded
            activeChatID = id
            return id
        } catch let error as APIError where error.status == 401 {
            await logout(forget: false)
            return nil
        } catch {
            sendError = (error as? APIError)?.message ?? "Не удалось начать сессию инкогнито."
            Haptics.error()
            return nil
        }
    }

    /// Сессия «Инкогнито» с моделью телефона: живёт только в памяти приложения, ПК о ней не знает.
    func startPhoneTemporary(model: String) {
        let id = PhoneService.incognito + "phone_" + UUID().uuidString.lowercased()
        var summary = ChatSummary(id: id, title: "Инкогнито", updatedAt: Date().timeIntervalSince1970 * 1000, modelID: model)
        summary.temporary = true
        chats.insert(summary, at: 0)
        chatMeta[id] = ChatMeta(overrides: draftOverrides, branch: "main")
        draftOverrides = [:]
        rawChats[id] = RawChat(messages: [], updatedAt: 0, title: "Инкогнито")
        thread = []
        threadChatID = id
        threadState = .loaded
        activeChatID = id
        persistPhone(id, dirty: false)
    }

    /// Закрывает временную сессию на сервере и забывает её на телефоне.
    func closeTemporary(_ id: String) {
        let here = store.chats[id]?.isTemporary == true
        if here {
            stopRun(id)
            stopIdleWork()
            phone.forget(id)
            store.remove(id)
            rawChats[id] = nil
            summaryDrafts[id] = nil
        }
        chats.removeAll { $0.id == id }
        lives[id] = nil
        liveRaw[id] = nil
        forgetChatState(id)
        drafts.remove(ComposerDrafts.temporary)
        unread.remove(id)
        guard preview == nil, !here, let api else { return }
        Task {
            _ = try? await api.json("/api/temporary-chats/\(APIClient.pathSafe(id))/close", method: "POST", timeout: 45)
        }
    }

    /// Ответ закончен: если он запрошен с этого телефона, а сессия сейчас не на экране — точка в списке.
    func markUnreadIfHidden(_ id: String) {
        guard askedHere.remove(id) != nil else { return }
        let visible = activeChatID == id && screen == .chat
        if !visible, chats.contains(where: { $0.id == id && !$0.temporary }) {
            unread.insert(id)
        }
    }

    /// Открытая на экране сессия прочитана.
    func markSeen() {
        guard screen == .chat, let id = activeChatID, unread.contains(id) else { return }
        unread.remove(id)
    }
}
