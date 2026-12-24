import Foundation

/// Аналог readChatSnapshot/publishChatSnapshot сайта. История и поток меняются независимо:
/// слово, пришедшее по SSE, не отменяет загрузку переписки, но старый снимок ответа уже не нужен.
struct ChatSync {
    struct Read {
        let id: String
        let ticket: UUID
        let history: UUID
        let metadata: UInt64
        let stream: UInt64
        let known: String
    }

    private struct State {
        var ticket = UUID()
        var history = UUID()
        var metadata: UInt64 = 0
        var stream: UInt64 = 0
        var tag = ""
    }
    private var states: [String: State] = [:]

    mutating func read(_ id: String, cached: Bool) -> Read {
        var state = states[id] ?? State()
        state.ticket = UUID()
        states[id] = state
        return Read(id: id, ticket: state.ticket, history: state.history, metadata: state.metadata,
                    stream: state.stream, known: cached ? state.tag : "")
    }

    func current(_ read: Read) -> Bool { states[read.id]?.ticket == read.ticket }
    func acceptsHistory(_ read: Read) -> Bool { current(read) && states[read.id]?.history == read.history }
    func acceptsStream(_ read: Read) -> Bool { current(read) && states[read.id]?.stream == read.stream }

    /// Смена названия, модели или настроек не должна отбрасывать пришедшие сообщения.
    mutating func metadataChanged(_ id: String) {
        states[id, default: State()].metadata &+= 1
        states[id]?.tag = ""
    }

    func metadata(_ id: String) -> UInt64 { states[id]?.metadata ?? 0 }

    /// До разбора Markdown помечаем именно эту историю новой. Запоздалый разбор предыдущей
    /// версии больше не сможет заполнить кэш или заменить сообщения на экране.
    @discardableResult
    mutating func change(_ id: String, stream: Bool = false) -> UUID {
        var state = states[id] ?? State()
        state.history = UUID()
        state.tag = ""
        if stream { state.stream &+= 1 }
        states[id] = state
        return state.history
    }

    mutating func chunk(_ id: String) { states[id, default: State()].stream &+= 1 }
    func matches(_ id: String, history: UUID) -> Bool { states[id]?.history == history }
    mutating func remember(_ id: String, history: UUID, tag: String?) {
        guard matches(id, history: history) else { return }
        states[id]?.tag = tag ?? ""
    }
    mutating func forget(_ id: String) { states[id] = nil }
}

/// `known=` запрашивает первую метку. Старый сервер всегда возвращает всю историю без метки.
struct ChatSnapshot {
    let chat: [String: Any]?
    let tag: String?
    let generating: Bool
    let live: [String: Any]

    init?(status: [String: Any], id: String, known: String = "") {
        guard (status["chat_id"] as? String ?? id) == id, let running = status["is_generating"] as? Bool else { return nil }
        tag = ChatConfig.text(status["tag"])
        if let full = status["chat"] as? [String: Any] {
            guard full["id"] as? String == id, full["messages"] is [[String: Any]] else { return nil }
            chat = full
        } else {
            guard status["unchanged"] as? Bool == true, !known.isEmpty, tag == known else { return nil }
            chat = nil
        }
        generating = running
        live = ChatConfig.dict(status["snapshot"])
    }

    /// Локальной строки вопроса недостаточно для подтверждения потерянного ответа на POST.
    func accepted(message: String, branch: String) -> Bool {
        guard let chat else { return false }
        return Self.accepted(message: message, branch: branch, chat: chat, generating: generating)
    }

    /// Вопрос записан, даже если ответа на него нет.
    func holds(message: String) -> Bool {
        ((chat?["messages"] as? [[String: Any]]) ?? []).contains { $0["id"] as? String == message }
    }

    static func accepted(message: String, branch: String, chat: [String: Any], generating: Bool) -> Bool {
        guard (ChatConfig.text(chat["active_branch_id"]) ?? "main") == branch,
              let items = chat["messages"] as? [[String: Any]],
              let index = items.firstIndex(where: { $0["id"] as? String == message && $0["role"] as? String == "user" }) else { return false }
        return generating || items[(index + 1)...].contains { $0["role"] as? String == "assistant" }
    }
}

/// Идентификатор вопроса один и тот же при повторе: сервер распознаёт уже принятый запрос.
struct QueuedMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let attachments: [DraftAttachment]
    var branch = "main"
    var model = ""
    var messageID = "user_" + UUID().uuidString.lowercased()
    var failed = false
    var panelChoice: PanelEntry?
}
