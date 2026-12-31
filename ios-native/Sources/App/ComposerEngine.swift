import Foundation

/// Сколько контекста модели занимает чат.
struct ContextUsage: Equatable {
    var used: Int
    /// `nil` — лимит неизвестен.
    var capacity: Int?
    /// Оценка по длине текста, а не подсчёт токенизатором модели.
    var estimated: Bool
    /// Сколько из занятого — инструкция и выжимка старой переписки (известно у моделей телефона).
    var instruction: Int?
    var summary: Int?

    var fraction: Double? {
        guard let capacity, capacity > 0 else { return nil }
        return min(1, Double(used) / Double(capacity))
    }

    /// Грубая оценка без токенизатора — как `estimate_tokens` на сервере: ~3 символа на токен.
    static func estimate(_ texts: [String]) -> Int {
        texts.reduce(0) { $0 + ($1.count + 2) / 3 }
    }
}

/// Капсула ввода: контекст модели и очередь вопросов (`ContextIndicator.tsx`, `runQueue` в `store.ts`).
extension AppModel {
    // MARK: - Контекст

    var activeContext: ContextUsage? {
        guard let id = activeChatID else { return nil }
        return lives[id]?.content.usage ?? contextUsage[id]
    }

    /// Пересчитывает контекст открытого чата для кружка в капсуле. Сервер считает токенизатором модели
    /// (`POST /api/chats/{id}/context/usage`, без поиска и загрузки модели); модель телефона — своим словарём,
    /// а пока она не в памяти — по длине переписки.
    func measureContext() async {
        guard let id = activeChatID, lives[id] == nil, threadChatID == id else { return }
        let model = activeModelID
        let branch = activeBranchID
        let revision = summaryRevision
        func current() -> Bool {
            !Task.isCancelled && activeChatID == id && activeBranchID == branch && activeModelID == model
                && summaryRevision == revision && lives[id] == nil
        }
        // В режиме снимков занятость задаёт сама сцена.
        if preview != nil { return }
        if PhoneModelID.isPhone(model) {
            let file = PhoneModelID.file(of: model)
            await phone.loadInfo(file)
            await PhoneFiles.prepare(rawChats[id]?.messages ?? [], capacity: phone.plan(file).context)
            guard current() else { return }
            let request = phonePrompt(id, model: model)
            let thinking = (phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
            // Модель в памяти — считает её словарь, нет — по длине текста.
            let exact = await phone.count(file, messages: request.messages, thinking: thinking)
            let parts = [request.instruction, request.head]
            let counted = exact == nil ? nil : await phone.count(file, texts: parts)
            guard current() else { return }
            let sizes = counted ?? parts.map { PhoneContext.tokens($0) }
            contextUsage[id] = ContextUsage(used: exact ?? PhoneContext.tokens(request.messages.map { $0.content }.joined()),
                                            capacity: phone.plan(file).context, estimated: exact == nil,
                                            instruction: request.instruction.isEmpty ? nil : sizes[0],
                                            summary: request.head.isEmpty ? nil : sizes[1])
            return
        }
        guard !offline, let api, let meta = chatMeta[id] else { return }
        // Заодно — заметки и закрепления: по ним меню сообщения знает, закреплено ли оно.
        if canPin, contextInfos[id]?.branch != meta.branch { _ = await compactInfo() }
        let body = ChatConfig.payload(chatID: id, model: model, settings: panelSettings, overrides: meta.sendable,
                                      branch: meta.branch, serverURL: serverURL, message: "", messageID: "")
        guard let json = try? await api.json("/api/chats/\(APIClient.pathSafe(id))/context/usage", method: "POST",
                                             body: body, timeout: 20),
              let used = (json["used"] as? NSNumber)?.intValue, used >= 0 else { return }
        var capacity = (json["capacity"] as? NSNumber)?.intValue
        if ChatConfig.group(of: model) == .local, capacity == nil || capacity == 0, current() {
            let settingsBody = ChatConfig.dict(body["settings"])
            let probe = try? await api.json("/api/inference/probe", method: "POST", body: [
                "kind": "props", "model": model,
                "endpoint": settingsBody["endpoint"] ?? "", "apiKey": settingsBody["apiKey"] ?? "",
            ], timeout: 10)
            capacity = (probe?["n_ctx"] as? NSNumber)?.intValue
        }
        // Пока шёл запрос, пользователь мог открыть другой чат, сменить модель или начать новый ответ.
        guard current() else { return }
        contextUsage[id] = ContextUsage(used: used, capacity: capacity.flatMap { $0 > 0 ? $0 : nil },
                                        estimated: (json["estimated"] as? Bool) == true)
    }

    // MARK: - Очередь

    var activeQueue: [QueuedMessage] {
        guard let id = activeChatID else { return [] }
        return queued[id] ?? []
    }

    /// Не запускать очередь на предыдущей ленте или пока новый ответ ещё заменяется сохранённым.
    var queueDestination: String? {
        guard let id = activeChatID, threadChatID == id, threadState == .loaded, !branchBusy,
              checkingThread[id] == nil, settling[id] == nil, lives[id] == nil,
              !phoneRuns.contains(id), chatMeta[id] != nil,
              !offline || PhoneModelID.isPhone(activeModelID) else { return nil }
        return id
    }

    /// Вопросы, которых ПК ещё не получил, — на диск. «Инкогнито» туда не пишется.
    func keepQuestions(_ ids: Set<String>) {
        guard preview == nil else { return }
        for id in ids where !id.hasPrefix(PhoneService.incognito) {
            let waiting = (outgoing[id].map { [$0] } ?? []) + (queued[id] ?? [])
            drafts.setQueue(waiting, for: id, title: chats.first { $0.id == id }?.title, overrides: chatMeta[id]?.overrides ?? [:])
        }
    }

    /// Вопросы прошлого запуска или входа: «Не ушло», повторяет их сам пользователь.
    func restoreQuestions() {
        for (id, draft) in drafts.items where !draft.queue.isEmpty { queued[id] = draft.queue }
    }

    /// Новые сессии, первого вопроса которых ПК так и не получил: кроме этого телефона, о них не знает никто.
    func unsentSessions(besides known: Set<String>) -> [ChatSummary] {
        var result: [ChatSummary] = []
        for (id, items) in queued where !known.contains(id) {
            guard let first = items.first else { continue }
            let draft = drafts.items[id]
            if chatMeta[id] == nil {
                let saved = draft?.overrides.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                chatMeta[id] = ChatMeta(overrides: saved ?? [:], branch: first.branch)
            }
            result.append(ChatSummary(id: id, title: draft?.title ?? (first.text.isEmpty ? "Новая сессия" : String(SelectedText.title(first.text).prefix(42))),
                                      updatedAt: (draft?.changed ?? Date()).timeIntervalSince1970 * 1000, modelID: first.model))
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    func enqueue(_ text: String, attachments: [DraftAttachment]) {
        guard let id = activeChatID else { return }
        queued[id, default: []].append(QueuedMessage(text: text, attachments: attachments,
                                                     branch: activeBranchID, model: activeModelID, panelChoice: panelChoice))
        Haptics.tap()
    }

    func cancelQueued(_ item: QueuedMessage) {
        guard let id = activeChatID else { return }
        queued[id]?.removeAll { $0.id == item.id }
        if queued[id]?.isEmpty == true { queued[id] = nil }
        runQueue()
    }

    func retryQueued(_ item: QueuedMessage) {
        guard let id = activeChatID, item.branch == activeBranchID,
              let index = queued[id]?.firstIndex(where: { $0.id == item.id }) else { return }
        queued[id]?[index].failed = false
        queued[id]?[index].model = activeModelID
        queued[id]?[index].panelChoice = panelChoice
        runQueue()
    }

    /// Между созданием Task и её стартом могли сменить чат, начать ответ или отменить вопрос.
    /// Снимаем с очереди только внутри самой задачи, непосредственно перед send на MainActor.
    func runQueue() {
        guard let id = queueDestination, let first = queued[id]?.first, !first.failed else { return }
        Task {
            guard queueDestination == id, let next = queued[id]?.first, next.id == first.id, !next.failed else { return }
            if next.branch != activeBranchID || next.model != activeModelID {
                queued[id]?[0].failed = true
                return
            }
            queued[id]?.removeFirst()
            if queued[id]?.isEmpty == true { queued[id] = nil }
            let sent = await send(next.text, attachments: next.attachments, queuedItem: next)
            let place = actualID(id)
            if !sent, chats.contains(where: { $0.id == place }) {
                var failed = next
                failed.failed = true
                if place != id { failed.branch = chatMeta[place]?.branch ?? "main" }
                queued[place, default: []].insert(failed, at: 0)
            }
        }
    }
}
