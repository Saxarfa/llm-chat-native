import Foundation

/// Название сессии придумывает сама модель телефона после первого ответа (у моделей ПК и облака — сервер, `chattitles.rs`).
enum PhoneTitle {
    static let request = "(Служебное задание приложения, на вопрос больше не отвечай.) Придумай название этой сессии: 3–6 слов, не длиннее 72 знаков, на языке вопроса пользователя. Называй тему разговора, без кавычек, пояснений и точки в конце. Ответь только названием."

    /// Одна строка без разметки.
    static let grammar = #"root ::= [^\n\r<>{}\[\]`"\x00-\x1F]{3,72}"# + "\n"

    private static func replace(_ text: String, _ pattern: String) -> String {
        text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Правила `clean_title` сервера: короткая строка без разметки и ссылок.
    static func clean(_ raw: String) -> String? {
        var text = ThinkSplitter.split(raw).text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = replace(text, #"^(?:название|title)\s*:\s*"#)
        let marks = CharacterSet(charactersIn: " \t\"'«»“”.。")
        text = text.trimmingCharacters(in: marks)
        guard !text.isEmpty, text.count <= 72, !text.contains(where: \.isNewline), !text.contains(where: { "<>{}[]`".contains($0) }),
              text.range(of: #"https?://|tool_call"#, options: [.regularExpression, .caseInsensitive]) == nil,
              text.split(separator: " ").count <= 8, text.contains(where: \.isLetter) else { return nil }
        return text
    }

    /// По чему называть: первый вопрос и законченный ответ на него.
    static func isReady(_ messages: [[String: Any]]) -> Bool {
        let answers = messages.filter { ($0["role"] as? String) == "assistant" }
        guard answers.count == 1, let answer = answers.first, let text = answer["content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let metrics = ChatConfig.dict(answer["metrics"])
        return metrics["error"] == nil && (metrics["stopped"] as? Bool) != true
    }
}

extension AppModel {
    /// Придумывает название, если сессия всё ещё названа первой строкой вопроса. Переименованную вручную не трогает.
    func titleOnPhone(_ id: String, model: String) async {
        guard (settings.shared["autoTitle"] as? Bool) != false, store.chats[id]?.isTemporary == false,
              let messages = rawChats[id]?.messages, PhoneTitle.isReady(messages), hasPlainTitle(id, messages) else { return }
        var prompt = phonePrompt(id, model: model).messages
        prompt.append((role: "user", content: PhoneTitle.request))
        let thinking = (phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
        let sampling = PhoneSampling.service(maxTokens: 32, temperature: 0.2, thinking: thinking, grammar: PhoneTitle.grammar)
        guard let answer = await phone.ask(session: id, messages: prompt, sampling: sampling, background: true), !answer.cut,
              let title = PhoneTitle.clean(answer.text), hasPlainTitle(id, rawChats[id]?.messages ?? []) else { return }
        await setTitle(id, title)
    }

    /// Название — всё ещё начало первого вопроса.
    private func hasPlainTitle(_ id: String, _ messages: [[String: Any]]) -> Bool {
        guard let question = messages.first(where: { ($0["role"] as? String) == "user" })?["content"] as? String,
              let chat = chats.first(where: { $0.id == id }) else { return false }
        let plain = Self.phoneTitle(question)
        return chat.title == plain || chat.title == String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(42))
    }

    private func setTitle(_ id: String, _ title: String) async {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[index].title = title
        rawChats[id]?.title = title
        guard var local = store.chats[id] else { return }
        local.title = title
        // ПК ещё не знает — название уйдёт со снимком.
        let later = offline || local.serverUpdatedAt == 0
        if later { local.dirty = true }
        store.put(local)
        guard !later, preview == nil, let api else { return }
        do {
            _ = try await api.json("/api/chats/\(APIClient.pathSafe(id))/metadata", method: "PATCH", body: ["title": title])
        } catch {
            guard var copy = store.chats[id] else { return }
            copy.dirty = true
            store.put(copy)
        }
    }
}
