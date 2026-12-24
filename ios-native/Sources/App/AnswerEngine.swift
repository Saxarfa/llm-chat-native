import Foundation

/// Действия с готовым ответом: статистика, вопрос о выделенном, перевод фрагмента, источник из базы знаний.
extension AppModel {
    /// «Статистика ответа» — по записи сообщения, как её хранит сервер (или телефон).
    func answerStats(_ message: FeedMessage) -> [AnswerStat] {
        guard let id = activeChatID, let raw = rawChats[id]?.messages.last(where: { $0["id"] as? String == message.rawID }) else { return [] }
        return AnswerStats.rows(message: raw)
    }

    /// Вопрос мимо поля ввода. Модель занята — он встаёт в очередь; не ушёл — возвращается в черновик.
    func ask(_ text: String) async {
        if activeLive != nil || activeSettling != nil {
            enqueue(text, attachments: [])
            return
        }
        let start = draftKey
        if await send(text) { return }
        let home = actualID(start)
        drafts.setText([text, drafts.text(home)].filter { !$0.isEmpty }.joined(separator: "\n\n"), for: home)
    }

    /// Перевод фрагмента: русский — на английский, остальное — на русский. Отдельной модели перевода на сервере может не
    /// быть — тогда переводит модель чата, а вместо модели телефона — обычная.
    func translateFragment(_ text: String, toEnglish: Bool) async throws -> String {
        guard !offline, let api else { throw APIError.unreachable }
        let catalog = try await api.json("/api/translation/models")
        let known = ((catalog["models"] as? [[String: Any]]) ?? []).compactMap { ChatConfig.text($0["id"]) }
        let usual = ChatConfig.text(settings.shared["model"]) ?? ChatConfig.fallbackModel
        let model = ChatConfig.text(catalog["default_model"]) ?? known.first
            ?? (PhoneModelID.isPhone(activeModelID) ? usual : activeModelID)
        guard !PhoneModelID.isPhone(model) else { throw APIError(status: 0, message: "Нет модели для перевода.") }
        let json = try await api.json("/api/translate", method: "POST", body: [
            "mode": "text", "source": toEnglish ? "ru" : "en", "target": toEnglish ? "en" : "ru", "model": model, "text": text,
            "settings": ChatConfig.connection(settings.shared, serverURL: serverURL),
        ], timeout: 185)
        guard let result = ChatConfig.text(json["text"]) else { throw APIError(status: 0, message: "Модель вернула пустой перевод.") }
        return result
    }

    /// Источник открытой ленты по фрагменту базы знаний (нажали номер в тексте).
    func source(ofChunk id: String) -> FeedSource? {
        let live = activeLive?.content.sources ?? []
        return (thread.reversed().lazy.flatMap(\.sources).first { $0.chunk == id }) ?? live.first { $0.chunk == id }
    }

    /// Фрагмент базы знаний, на который ссылается ответ.
    func knowledgeChunk(_ id: String) async throws -> String {
        guard !offline, let api else { throw APIError.unreachable }
        let json = try await api.json("/api/knowledge/chunks/\(APIClient.pathSafe(id))")
        guard let text = ChatConfig.text(ChatConfig.dict(json["chunk"])["text"]) else {
            throw APIError(status: 404, message: "Источник больше недоступен.")
        }
        return text
    }

    /// Картинка из веб-поиска: копия на сервере. Байты остаются в `ImageStore` — их же открывает просмотр.
    func webPicture(_ path: String) async -> String? {
        guard WebPicture.isStored(path) else { return nil }
        let key = "web:" + path
        if ImageStore.data(key) != nil { return key }
        guard let api, let data = try? await api.data(path), ImageStore.fileExtension(data) != nil else { return nil }
        ImageStore.put(data, key: key)
        return key
    }
}
