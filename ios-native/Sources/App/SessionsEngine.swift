import Foundation

/// Папка сессий (`/api/folders`).
struct ChatFolder: Identifiable, Equatable {
    let id: String
    var name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init?(json: [String: Any]) {
        guard let id = ChatConfig.text(json["id"]), let name = ChatConfig.text(json["name"]) else { return nil }
        self.init(id: id, name: name)
    }
}

/// Найденное в переписке (`/api/chats/search`): сообщение и ветка, где оно лежит.
struct ChatMatch: Identifiable, Equatable {
    let chatID: String
    let title: String
    var branchID = "main"
    var branchName: String?
    /// nil — совпало название.
    var messageID: String?
    var snippet = ""

    var id: String { [chatID, branchID, messageID ?? "title"].joined(separator: "|") }

    init(chatID: String, title: String, branchID: String = "main", messageID: String?, snippet: String) {
        self.chatID = chatID
        self.title = title
        self.branchID = branchID
        self.messageID = messageID
        self.snippet = snippet
    }

    init?(json: [String: Any]) {
        guard let chat = ChatConfig.text(json["chat_id"]) else { return nil }
        chatID = chat
        title = LocalChat.shown(ChatConfig.text(json["title"]) ?? "Новая сессия")
        branchID = ChatConfig.text(json["branch_id"]) ?? "main"
        branchName = ChatConfig.text(json["branch_name"])
        messageID = ChatConfig.text(json["message_id"])
        snippet = Self.line(ChatConfig.text(json["snippet"]) ?? "")
    }

    static func fold(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "ё", with: "е") }

    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Поиск по копиям на телефоне: без ПК и в том, чего он ещё не видел. Регистр и «ё» не важны, как у сервера.
    static func local(_ query: String, in chats: [LocalChat], limit: Int = 80) -> [ChatMatch] {
        let wanted = fold(query)
        guard !wanted.isEmpty else { return [] }
        var found: [ChatMatch] = []
        for chat in chats.sorted(by: { $0.changed > $1.changed }) where !chat.isTemporary {
            for message in chat.messages.reversed() {
                if Task.isCancelled { return found }
                guard let id = message["id"] as? String, let role = message["role"] as? String, role == "user" || role == "assistant",
                      let text = message["content"] as? String else { continue }
                let flat = line(text)
                let low = fold(flat)
                guard let place = low.range(of: wanted) else { continue }
                // Замены не меняют длину строки, поэтому место в исходном тексте то же.
                let start = low.distance(from: low.startIndex, to: place.lowerBound)
                let from = max(0, start - 60)
                let part = String(flat.dropFirst(from).prefix(180))
                found.append(ChatMatch(chatID: chat.id, title: chat.title, branchID: chat.serverBranch ?? chat.branch, messageID: id,
                                       snippet: (from > 0 ? "…" : "") + part + (from + 180 < flat.count ? "…" : "")))
                if found.count == limit { return found }
            }
        }
        return found
    }
}

/// К какому сообщению подвести ленту после открытия найденного.
struct SearchTarget: Equatable {
    let chatID: String
    let messageID: String
    let nonce = UUID()
}

/// Сессия в корзине (`/api/chats/trash?summary=1`).
struct TrashedChat: Identifiable, Equatable {
    let id: String
    let title: String
    let deletedAt: Double
    let count: Int

    init?(json: [String: Any]) {
        guard let id = ChatConfig.text(json["id"]) else { return nil }
        self.id = id
        title = LocalChat.shown(ChatConfig.text(json["title"]) ?? "Новая сессия")
        deletedAt = (json["deletedAt"] as? NSNumber)?.doubleValue ?? 0
        count = (json["message_count"] as? NSNumber)?.intValue ?? 0
    }
}

/// Что вводят в окне «Название папки».
enum FolderEdit: Equatable {
    /// Новая папка; сессия, если она есть, сразу переезжает в неё.
    case create(ChatSummary?)
    case rename(ChatFolder)
}

/// Поиск по переписке, корзина, папки и название от модели — как шторка сайта (`Sidebar.tsx`, `ChatLibrary.tsx`).
extension AppModel {
    // MARK: - Поиск

    func searchChats(_ query: String) async throws -> [ChatMatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        if offline || preview != nil { return await searchHere(text, in: Array(store.chats.values)) }
        // Пропавший ПК поиск не держит: ищется в том, что лежит на телефоне.
        guard let api = await liveComputer() else { return await searchHere(text, in: Array(store.chats.values)) }
        let json = try await api.json("/api/chats/search?q=\(APIClient.pathSafe(text))", timeout: 30)
        let remote = ((json["results"] as? [[String: Any]]) ?? []).compactMap(ChatMatch.init(json:))
        // Чего ПК ещё не видел, он не найдёт.
        let here = await searchHere(text, in: store.dirty).filter { item in !remote.contains { $0.id == item.id } }
        return here + remote
    }

    /// Перебор переписки — в стороне от главного потока; новая буква запроса прерывает его.
    private func searchHere(_ text: String, in chats: [LocalChat]) async -> [ChatMatch] {
        guard !chats.isEmpty else { return [] }
        let work = Task.detached(priority: .userInitiated) { ChatMatch.local(text, in: chats) }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// Открывает найденное: сессия, её ветка, затем лента подходит к сообщению. Сессию уже выбрал экран поиска.
    func reveal(_ match: ChatMatch) async {
        searchTarget = nil
        guard let message = match.messageID else { return }
        for _ in 0..<300 {
            guard activeChatID == match.chatID else { return }
            if case .failed = threadState { return }
            // Сообщение уже на экране — сверку с ПК ждать незачем.
            if threadChatID == match.chatID, threadState == .loaded, chatMeta[match.chatID] != nil, activeBranchID == match.branchID,
               thread.contains(where: { $0.rawID == message }) { break }
            if threadChatID == match.chatID, threadState == .loaded, checkingThread[match.chatID] == nil,
               chatMeta[match.chatID] != nil { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard activeChatID == match.chatID else { return }
        if !thread.contains(where: { $0.rawID == message }), activeBranchID != match.branchID {
            await switchBranch(match.branchID)
        }
        guard activeChatID == match.chatID, thread.contains(where: { $0.rawID == message }) else { return }
        searchTarget = SearchTarget(chatID: match.chatID, messageID: message)
    }

    // MARK: - Корзина

    func loadTrash() async throws -> [TrashedChat] {
        guard preview == nil else {
            return [["id": "t1", "title": "Рецепт хлеба на закваске", "deletedAt": 1_700_000_000_000, "message_count": 12],
                    ["id": "t2", "title": "Черновик письма", "deletedAt": 1_699_900_000_000, "message_count": 4]].compactMap(TrashedChat.init(json:))
        }
        guard !offline, let api else { throw APIError.unreachable }
        let json = try await api.json("/api/chats/trash?summary=1")
        return ((json["chats"] as? [[String: Any]]) ?? []).compactMap(TrashedChat.init(json:))
    }

    func restoreChat(_ id: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/chats/\(APIClient.pathSafe(id))/restore", method: "POST", body: [:])
        if undoDelete?.id == id { undoDelete = nil }
        await refreshChats()
    }

    /// Удаляет из корзины навсегда. Уже удалённая — не ошибка.
    func purgeChat(_ id: String) async throws {
        guard let api else { throw APIError.unreachable }
        do {
            _ = try await api.json("/api/chats/trash/\(APIClient.pathSafe(id))", method: "DELETE")
        } catch let error as APIError where error.status == 404 {
        }
        if undoDelete?.id == id { undoDelete = nil }
    }

    /// Сессию удалили — восемь секунд её можно вернуть сразу, потом — из корзины.
    func offerUndo(_ chat: ChatSummary) {
        undoDelete = chat
        undoTask?.cancel()
        undoTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            if undoDelete?.id == chat.id { undoDelete = nil }
        }
    }

    func undoLastDelete() async {
        guard let chat = undoDelete else { return }
        undoDelete = nil
        do {
            try await restoreChat(chat.id)
            Haptics.success()
        } catch {
            chatsNotice = (error as? APIError)?.message ?? "Не удалось восстановить сессию."
            Haptics.error()
        }
    }

    // MARK: - Папки

    func loadFolders() async {
        guard preview == nil, !offline, let api, let json = try? await api.json("/api/folders"), self.api === api else { return }
        let fresh = ((json["folders"] as? [[String: Any]]) ?? []).compactMap(ChatFolder.init(json:))
        if fresh != folders { folders = fresh }
        cache.put(json, as: "folders")
    }

    /// Сохраняет то, что ввели в окне «Название папки».
    func saveFolder(_ edit: FolderEdit, name raw: String) async {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty, let api else { return }
        do {
            switch edit {
            case .rename(let folder):
                guard folder.name != name else { return }
                _ = try await api.json("/api/folders/\(APIClient.pathSafe(folder.id))", method: "PATCH", body: ["name": name])
                await loadFolders()
            case .create(let chat):
                let json = try await api.json("/api/folders", method: "POST", body: ["name": name])
                await loadFolders()
                if let chat, let folder = (json["folder"] as? [String: Any]).flatMap(ChatFolder.init(json:)) { await move(chat, to: folder.id) }
            }
            Haptics.success()
        } catch {
            chatsNotice = (error as? APIError)?.message ?? "Не удалось сохранить папку."
            Haptics.error()
        }
    }

    /// Папка удаляется, её сессии остаются.
    func deleteFolder(_ folder: ChatFolder) async {
        guard let api else { return }
        do {
            _ = try await api.json("/api/folders/\(APIClient.pathSafe(folder.id))", method: "DELETE")
            await loadFolders()
            await refreshChats()
            Haptics.success()
        } catch {
            chatsNotice = (error as? APIError)?.message ?? "Не удалось удалить папку."
            Haptics.error()
        }
    }

    private static let needsComputer = "Нет связи с ПК. Изменить эту сессию можно, когда ПК будет доступен."

    /// `nil` — убрать из папки.
    func move(_ chat: ChatSummary, to folder: String?) async {
        guard preview == nil, let api, let index = chats.firstIndex(where: { $0.id == chat.id }), chats[index].folderID != folder else { return }
        guard !offline else {
            chatsNotice = Self.needsComputer
            return
        }
        guard store.chats[chat.id].map({ $0.serverUpdatedAt > 0 }) ?? true else {
            chatsNotice = "Сессия ещё не сохранена на ПК."
            return
        }
        let previous = chats[index].folderID
        chats[index].folderID = folder
        Haptics.tap()
        do {
            _ = try await api.json("/api/chats/\(APIClient.pathSafe(chat.id))/metadata", method: "PATCH",
                                   body: ["folder_id": (folder as Any?) ?? NSNull()])
        } catch {
            if let place = chats.firstIndex(where: { $0.id == chat.id }) { chats[place].folderID = previous }
            chatsNotice = (error as? APIError)?.message ?? "Не удалось переместить сессию."
            Haptics.error()
        }
    }

    /// Сессии папки: закреплённые стоят в своём разделе, как на сайте (`chatGroups.ts`).
    func chats(in folder: ChatFolder) -> [ChatSummary] {
        listedChats.filter { !$0.pinned && $0.folderID == folder.id }
    }

    /// Сессии без папки. Папку могли удалить на сайте — её сессии снова здесь.
    var looseChats: [ChatSummary] {
        let known = Set(folders.map(\.id))
        return listedChats.filter { chat in !chat.pinned && !(chat.folderID.map(known.contains) ?? false) }
    }

    // MARK: - Название

    /// «Придумать название»: придумывает сервер по первому вопросу и ответу.
    func generateTitle(_ chat: ChatSummary) async {
        guard preview == nil, let api else { return }
        guard !offline else {
            chatsNotice = Self.needsComputer
            return
        }
        guard store.chats[chat.id].map({ $0.serverUpdatedAt > 0 }) ?? true else {
            chatsNotice = "Сессия ещё не сохранена на ПК."
            return
        }
        let own = chat.modelID.isEmpty ? activeModelID : chat.modelID
        // Модели телефона на ПК нет: называет обычная.
        let model = PhoneModelID.isPhone(own) ? settings.usualModel : own
        let body = ChatConfig.payload(chatID: chat.id, model: model, settings: settings, overrides: chatMeta[chat.id]?.overrides,
                                      branch: "main", serverURL: serverURL, message: "", messageID: "")
        do {
            let json = try await api.json("/api/chats/\(APIClient.pathSafe(chat.id))/title", method: "POST",
                                          body: ["model": model, "settings": body["settings"] ?? [String: Any]()], timeout: 60)
            let title = ChatConfig.text(ChatConfig.dict(json["chat"])["title"]) ?? ChatConfig.text(json["title"])
            if let title, let index = chats.firstIndex(where: { $0.id == chat.id }) {
                chats[index].title = title
                rawChats[chat.id]?.title = title
                meetServer(chat.id, title: title, model: nil)
            } else {
                await refreshChats()
            }
            Haptics.success()
        } catch {
            chatsNotice = (error as? APIError)?.message ?? "Не удалось придумать название."
            Haptics.error()
        }
    }
}
