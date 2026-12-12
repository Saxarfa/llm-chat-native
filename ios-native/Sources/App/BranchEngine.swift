import Foundation

/// Ветки сессии и варианты ответа — как `selectBranch`/`forkBranch`/`chooseVariant` в `store.ts`.
/// Сервер принимает изменение, только если клиент знает текущую ветку (`expected_branch_id`),
/// и отвечает чатом целиком; его и показываем.
extension AppModel {
    var activeBranches: [ChatBranch] {
        guard let id = activeChatID else { return [] }
        return chatMeta[id]?.branches ?? []
    }

    var activeBranchID: String {
        guard let id = activeChatID else { return "main" }
        return chatMeta[id]?.branch ?? "main"
    }

    var activeBranchName: String {
        activeBranches.first { $0.id == activeBranchID }?.name ?? "Основная"
    }

    /// Менять историю можно, когда модель не отвечает и не идёт другое изменение.
    var canChangeHistory: Bool {
        guard let id = activeChatID else { return false }
        return lives[id] == nil && !branchBusy
    }

    /// Историю этой сессии меняет сам телефон: связи с ПК нет или ПК о её последних сообщениях ещё не знает.
    func changesHere(_ id: String) -> Bool {
        guard let local = store.chats[id], rawChats[id] != nil else { return false }
        return offline || preview != nil || local.isTemporary || local.serverUpdatedAt == 0 || local.dirty
    }

    /// Меняет сообщения сессии на телефоне и показывает их; на ПК уйдёт снимком. `during` — это часть начатого ответа.
    private func changeHere(_ id: String, during: Bool = false,
                            _ work: (inout PhoneHistory.Tree, [[String: Any]]) -> [[String: Any]]?) -> Bool {
        guard during || lives[id] == nil, !branchBusy, var local = store.chats[id], let messages = rawChats[id]?.messages else { return false }
        var tree = local.tree
        guard let changed = work(&tree, messages) else { return false }
        chatSync.change(id)
        local.tree = tree
        local.messages = changed
        local.dirty = true
        local.changed = Date().timeIntervalSince1970 * 1000
        store.put(local)
        rawChats[id]?.messages = changed
        showBranches(of: local)
        showMessages(id)
        return true
    }

    /// Ветки, сделанные на телефоне, — в списке веток.
    func showBranches(of local: LocalChat) {
        guard !local.branches.isEmpty else { return }
        chatMeta[local.id]?.branch = local.branch
        chatMeta[local.id]?.branches = ChatBranch.list(local.branches.map { branch -> [String: Any] in
            var item = branch
            item["message_count"] = (branch["messages"] as? [Any])?.count ?? 0
            return item
        })
    }

    private var stamp: Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// Новая ветка до этого сообщения включительно — на ПК, а без него на телефоне. `during` — это часть начатого ответа.
    func forkOnPhone(_ session: String, at messageID: String, during: Bool = false) async -> Bool {
        // ПК мог ещё не получить последние сообщения. Разошлась с ним — дальше под новым именем.
        let id = await push(session).id
        if changesHere(id) {
            let now = stamp
            return changeHere(id, during: during) { tree, messages in
                guard let made = PhoneHistory.fork(tree, messages: messages, at: messageID, now: now) else { return nil }
                tree = made.tree
                return made.messages
            }
        }
        return await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/branches", method: "POST", body: ["message_id": messageID],
                            during: during)
    }

    /// Показать другой сохранённый вариант ответа.
    func selectVariant(_ message: FeedMessage, index: Int) async {
        guard index >= 0, index < message.variantCount, index != message.variantIndex,
              let id = activeChatID else { return }
        Haptics.tap()
        if changesHere(id) {
            _ = changeHere(id) { _, messages in
                guard let place = PhoneHistory.index(of: message.rawID, in: messages),
                      let chosen = PhoneHistory.select(index, in: messages[place]) else { return nil }
                var list = messages
                list[place] = chosen
                return list
            }
            return
        }
        await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/variant", method: "PATCH",
                     body: ["message_id": message.rawID, "index": index])
    }

    /// Переключиться на другую ветку диалога.
    func switchBranch(_ branchID: String) async {
        guard let id = activeChatID, branchID != activeBranchID else { return }
        Haptics.tap()
        if changesHere(id), store.chats[id]?.branches.isEmpty == false {
            let now = stamp
            if changeHere(id, { tree, messages in
                guard let opened = PhoneHistory.open(branchID, in: tree, messages: messages, now: now) else { return nil }
                tree = opened.tree
                return opened.messages
            }) { Haptics.success() }
            return
        }
        if await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/branch", method: "PATCH",
                        body: ["branch_id": branchID]) {
            Haptics.success()
        }
    }

    /// Новая ветка от этого сообщения: всё после него остаётся в прежней ветке.
    func forkBranch(at message: FeedMessage) async {
        guard let id = activeChatID else { return }
        Haptics.tap()
        if changesHere(id) {
            if await forkOnPhone(id, at: message.rawID) { Haptics.success() }
            return
        }
        if await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/branches", method: "POST",
                        body: ["message_id": message.rawID]) {
            Haptics.success()
        }
    }

    func deleteBranch(_ branchID: String) async {
        guard let id = activeChatID else { return }
        if changesHere(id), store.chats[id]?.branches.isEmpty == false {
            let now = stamp
            if changeHere(id, { tree, messages in
                guard let left = PhoneHistory.remove(branchID, from: tree, messages: messages, now: now) else { return nil }
                tree = left.tree
                return left.messages
            }) { Haptics.success() }
            return
        }
        if await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/branches/\(APIClient.pathSafe(branchID))",
                        method: "DELETE", body: [:]) {
            Haptics.success()
        }
    }

    func deleteMessage(_ message: FeedMessage) async {
        guard let id = activeChatID else { return }
        if changesHere(id) {
            if changeHere(id, { _, messages in PhoneHistory.delete(message.rawID, from: messages) }) { Haptics.success() }
            return
        }
        if await change(id, path: "/api/chats/\(APIClient.pathSafe(id))/messages/\(APIClient.pathSafe(message.rawID))",
                        method: "DELETE", body: [:]) {
            Haptics.success()
        }
    }

    /// Отправляет изменение истории и показывает чат, который вернул сервер.
    @discardableResult
    private func change(_ id: String, path: String, method: String, body: [String: Any], during: Bool = false) async -> Bool {
        guard during ? !branchBusy : canChangeHistory, let api else { return false }
        branchBusy = true
        defer { branchBusy = false }
        let revision = chatSync.change(id)
        var payload = body
        payload["expected_branch_id"] = chatMeta[id]?.branch ?? "main"
        do {
            let answer = try await api.json(path, method: method, body: payload, timeout: 30)
            guard self.api === api, chats.contains(where: { $0.id == id }) else { return false }
            if chatSync.matches(id, history: revision), let chat = answer["chat"] as? [String: Any] {
                await apply(chat: chat, to: id)
            } else if activeChatID == id {
                await loadThread()
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            if let failure = error as? APIError, failure.status == 401 {
                await logout(forget: false)
                return false
            }
            sendError = (error as? APIError)?.message ?? "Не удалось изменить историю сессии."
            Haptics.error()
            // Ветку поменяли на другом устройстве — показать актуальную.
            if (error as? APIError)?.status == 409, activeChatID == id {
                threadCache[id] = nil
                await loadThread()
            }
            return false
        }
    }
}
