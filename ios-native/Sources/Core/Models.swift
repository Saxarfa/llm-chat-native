import Foundation

struct User: Codable, Equatable {
    let id: Int
    let username: String
    var avatar: String?
    let displayName: String?
    /// Метка фото: с ней сервер не пересылает то, что на телефоне уже есть (сотни КБ при каждом запуске).
    var avatarTag: String?

    enum CodingKeys: String, CodingKey {
        case id, username, avatar
        case displayName = "display_name"
        case avatarTag = "avatar_tag"
    }

    /// Имя для приветствия: отображаемое, иначе логин.
    var shownName: String {
        let name = (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? username : name
    }
}

struct AuthResponse: Decodable {
    let token: String
    var user: User

    /// Сервер не прислал фото, потому что оно то же самое.
    mutating func keepAvatar(of known: User?) {
        guard user.avatar == nil, let known, let tag = user.avatarTag, tag == known.avatarTag else { return }
        user.avatar = known.avatar
    }
}

/// Строка списка диалогов. Сервер отдаёт больше полей — здесь только нужные списку.
struct ChatSummary: Decodable, Identifiable, Equatable {
    let id: String
    var title: String
    var pinned: Bool
    var updatedAt: Double
    var modelID: String
    /// Сессия «Инкогнито» (временный чат сервера `temp_…`): живёт только в памяти сервера,
    /// в списки шторки, «Недавних» и поиска не попадает.
    var temporary = false
    /// Папка сессии; у закреплённой она тоже есть, но показана сессия среди закреплённых.
    var folderID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, pinned, updatedAt
        case folderID = "folder_id"
        case updatedAtSnake = "updated_at"
        case modelID = "model_id"
    }

    init(id: String, title: String, pinned: Bool = false, updatedAt: Double = 0, modelID: String = "") {
        self.id = id
        self.title = title
        self.pinned = pinned
        self.updatedAt = updatedAt
        self.modelID = modelID
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? box.decode(String.self, forKey: .id) {
            id = text
        } else {
            id = String(try box.decode(Int.self, forKey: .id))
        }
        let rawTitle = (try? box.decodeIfPresent(String.self, forKey: .title)) ?? nil
        let cleaned = (rawTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Сервер называет пустой чат «Новый чат» (и сайт показывает так же); в приложении это «Новая сессия».
        title = cleaned.isEmpty || cleaned == "Новый чат" ? "Новая сессия" : cleaned
        pinned = ((try? box.decodeIfPresent(Bool.self, forKey: .pinned)) ?? nil) ?? false
        let camel = (try? box.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? nil
        let snake = (try? box.decodeIfPresent(Double.self, forKey: .updatedAtSnake)) ?? nil
        updatedAt = camel ?? snake ?? 0
        modelID = ((try? box.decodeIfPresent(String.self, forKey: .modelID)) ?? nil) ?? ""
        temporary = id.hasPrefix("temp_")
        folderID = (try? box.decodeIfPresent(String.self, forKey: .folderID)) ?? nil
    }
}

struct ChatListResponse: Decodable {
    let chats: [ChatSummary]
}

/// Сообщение в том виде, в каком его хранит сервер. Читаются только поля, нужные ленте.
/// Байты вложений-картинок уходят в `ImageStore`, в самом сообщении остаётся только ключ.
struct ChatMessage {
    let id: String
    let role: String
    let content: String
    let model: String?
    let reasoning: String?
    let attachments: [FeedAttachment]
    let arts: [FeedArt]
    /// Варианты ответа (после «Ответить заново»): сколько их и какой показан.
    var variantCount = 0
    var variantIndex = 0
    /// Источники веб-поиска и баз знаний (`sources` сообщения, как «Источники ответа» на сайте).
    var sources: [FeedSource] = []
    var webSteps: [WebStep] = []
    var contextLevel = ContextLevel.normal
    /// Варианты продолжения разговора (`suggestions`, сервер пишет их последнему ответу).
    var suggestions: [String] = []
    /// Ошибка генерации (`metrics.error`): одна красная строка под ответом, как `inline-error` на сайте.
    var error = ""
    /// Ответ модели телефона упёрся в предел: его можно продолжить.
    var truncated = false
    /// Ответ не дописан: «Ответ остановлен» или «Достигнут лимит ответа» (`responseOutcome` сайта).
    var outcome = ""
    /// Картинки из веб-поиска, стоящие в тексте ответа.
    var webPictures: [WebPicture] = []

    init(id: String, role: String, content: String, model: String? = nil, reasoning: String? = nil,
         attachments: [FeedAttachment] = [], arts: [FeedArt] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.model = model
        self.reasoning = reasoning
        self.attachments = attachments
        self.arts = arts
    }

    init(json: [String: Any]) {
        let messageID = (json["id"] as? String) ?? UUID().uuidString
        id = messageID
        role = (json["role"] as? String) ?? "assistant"
        content = (json["content"] as? String) ?? ""
        model = json["model"] as? String
        reasoning = json["reasoning"] as? String
        let files = (json["attachments"] as? [[String: Any]]) ?? []
        attachments = files.enumerated().map { index, file in
            let name = (file["name"] as? String) ?? ""
            let url = (file["dataUrl"] as? String) ?? ""
            let key = ChatMessage.attachmentKey(message: messageID, index: index)
            // Картинку раскодирует показ (`ImageStore.attachmentImage`), а не разбор всей переписки.
            return FeedAttachment(id: key, name: name.isEmpty ? "Файл" : name, kind: FeedAttachment.kind(ofDataURL: url))
        }
        arts = FeedArt.list(json["generated_images"])
        let variants = (json["variants"] as? [Any])?.count ?? 0
        variantCount = variants
        let chosen = (json["current_variant_index"] as? NSNumber)?.intValue ?? (variants - 1)
        variantIndex = max(0, min(chosen, variants - 1))
        sources = FeedSource.list(json["sources"])
        webSteps = WebStep.list(json["tool_events"])
        webPictures = WebPicture.list(json["web_images"])
        suggestions = ((json["suggestions"] as? [Any]) ?? []).compactMap { item in
            guard let text = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let metrics = (json["metrics"] as? [String: Any]) ?? [:]
        error = ((metrics["error"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        truncated = (metrics["stopped_by_limit"] as? Bool) == true
        contextLevel = ContextLevel(metrics: metrics)
        outcome = Self.outcome(metrics)
    }

    /// Ошибка показывается своей строкой, а у предела модели телефона есть «Продолжить».
    static func outcome(_ metrics: [String: Any]) -> String {
        guard ChatConfig.text(metrics["error"]) == nil else { return "" }
        if (metrics["stopped"] as? Bool) == true { return "Ответ остановлен" }
        switch metrics["finishReason"] as? String {
        case "length": return "Достигнут лимит ответа"
        case "content_filter": return "Ответ оборван фильтром сервиса"
        default: return ""
        }
    }

    static func attachmentKey(message: String, index: Int) -> String {
        "att:\(message):\(index)"
    }

    /// Файл сообщения по ключу вложения и имя, под которым его можно открыть.
    static func attachment(_ key: String, in messages: [[String: Any]]) -> (name: String, dataURL: String)? {
        for message in messages.reversed() {
            guard let id = message["id"] as? String, key.hasPrefix("att:\(id):") else { continue }
            let files = (message["attachments"] as? [[String: Any]]) ?? []
            guard let index = files.indices.first(where: { attachmentKey(message: id, index: $0) == key }),
                  let url = files[index]["dataUrl"] as? String else { return nil }
            let raw = ((files[index]["name"] as? String) ?? "").replacingOccurrences(of: "/", with: "_")
            var name = raw.isEmpty || raw.hasPrefix(".") ? "Файл" + raw : raw
            // PDF и документы модель телефона получает текстом: под прежним расширением он не откроется.
            let kind = (name as NSString).pathExtension.lowercased()
            if url.hasPrefix("data:text/markdown"), !["md", "markdown", "txt"].contains(kind) { name += ".txt" }
            return (name, url)
        }
        return nil
    }
}

/// Сообщение, подготовленное для ленты: Markdown разобран один раз при загрузке.
struct FeedMessage: Identifiable, Equatable {
    let id: String
    /// Идентификатор сообщения на сервере (в `id` к повтору добавлен номер).
    let rawID: String
    let isUser: Bool
    let text: String
    let blocks: [MarkdownBlock]
    let reasoning: String
    let model: String
    let attachments: [FeedAttachment]
    let arts: [FeedArt]
    var variantCount = 0
    var variantIndex = 0
    var sources: [FeedSource] = []
    var webSteps: [WebStep] = []
    var contextLevel = ContextLevel.normal
    var suggestions: [String] = []
    var error = ""
    var truncated = false
    var outcome = ""
    var webPictures: [WebPicture] = []

    /// Текст для «Скопировать» и «Поделиться»: без внутренних ссылок на картинки.
    var copyText: String { WebPicture.copyText(text, webPictures) }

    /// `reusing` — прежняя лента: разметка ответа, текст которого не изменился, берётся из неё.
    static func build(from messages: [ChatMessage], reusing old: [FeedMessage] = []) -> [FeedMessage] {
        var result: [FeedMessage] = []
        var seen = Set<String>()
        let known = Dictionary(old.map { ($0.rawID, $0) }, uniquingKeysWith: { first, _ in first })
        for message in messages where message.role == "user" || message.role == "assistant" {
            let isUser = message.role == "user"
            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let same = known[message.id].flatMap { $0.isUser == isUser && $0.text == text ? $0.blocks : nil }
            result.append(FeedMessage(
                // В старых чатах id повторяются: номер — только у повтора, иначе удаление сообщения пересоздавало бы все следующие.
                id: seen.insert(message.id).inserted ? message.id : "\(result.count)-\(message.id)",
                rawID: message.id,
                isUser: isUser,
                text: text,
                blocks: isUser ? [] : same ?? MarkdownParser.parse(text),
                reasoning: (message.reasoning ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                model: message.model ?? "",
                attachments: message.attachments,
                arts: message.arts,
                variantCount: message.variantCount,
                variantIndex: message.variantIndex,
                sources: isUser ? [] : message.sources,
                webSteps: isUser ? [] : message.webSteps,
                contextLevel: message.contextLevel,
                suggestions: isUser ? [] : message.suggestions,
                error: isUser ? "" : message.error,
                truncated: !isUser && message.truncated,
                outcome: isUser ? "" : message.outcome,
                webPictures: isUser ? [] : message.webPictures
            ))
        }
        return result
    }
}

/// Источник ответа — перенос `webSources.ts` сайта: настоящий сайт (у ссылок Google Search он только
/// в названии), заголовок, адрес для открытия. Источник из базы знаний открывается фрагментом.
struct FeedSource: Identifiable, Equatable {
    let id: Int
    let title: String
    let host: String
    let url: URL?
    let note: String?
    let knowledge: Bool
    /// Фрагмент базы знаний: открывается внутри приложения.
    var chunk: String?

    /// Короткое имя для сноски, как `sourceSiteName` сайта: "en.wikipedia.org" → "wikipedia", "site.co.uk" → "site".
    var siteName: String {
        let labels = host.split(separator: ".").map(String.init)
        if knowledge || labels.count < 2 { return host.isEmpty ? title : host }
        let suffix = labels.count > 2 && labels[labels.count - 2].count <= 3 && labels[labels.count - 1].count == 2 ? 2 : 1
        return labels[labels.count - suffix - 1]
    }

    /// Источники одного сайта (или документа базы знаний) в сноске считаются одним.
    var siteKey: String { knowledge ? "knowledge:" + (host.isEmpty ? title : host) : (host.isEmpty ? url?.absoluteString ?? title : host) }

    /// Ссылка источника в тексте: у базы знаний — своя, её ловит лента (`KnowledgeLinks`).
    var link: URL? { url ?? chunk.flatMap { URL(string: Self.chunkScheme + "://" + $0) } }
    static let chunkScheme = "llmchat-chunk"

    private static let googleRedirect = "vertexaisearch.cloud.google.com"

    static func list(_ value: Any?) -> [FeedSource] {
        ((value as? [Any]) ?? []).enumerated().compactMap { index, item in
            guard let raw = item as? [String: Any] else { return nil }
            let knowledge = (raw["kind"] as? String) == "knowledge"
            let link = web(raw["resolved_url"]).flatMap { isRedirect($0) ? nil : $0 } ?? web(raw["url"])
            let siteName = ((raw["site_name"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            let title = ((raw["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var host = ""
            if knowledge {
                host = siteName
            } else {
                let resolved = bare(raw["resolved_host"] as? String ?? "")
                let direct = link.flatMap { isRedirect($0) ? nil : $0.host }.map(bare)
                host = [resolved, direct ?? "", bare(title), bare(siteName)].first(where: domainLike) ?? ""
            }
            let resolved = (raw["resolved_title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let display = knowledge || resolved.isEmpty ? title : resolved
            guard knowledge || link != nil || !display.isEmpty else { return nil }
            var note: String?
            if knowledge {
                let heading = ((raw["heading"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                let page = (raw["page"] as? NSNumber).map { "стр. \($0.intValue)" }
                let parts = [heading.isEmpty ? nil : heading, page].compactMap { $0 }
                note = parts.isEmpty ? nil : parts.joined(separator: " · ")
            } else {
                note = ChatConfig.text(raw["published_date"])
            }
            return FeedSource(id: index, title: display.isEmpty ? (host.isEmpty ? "Источник" : host) : display,
                              host: host, url: knowledge ? nil : link, note: note, knowledge: knowledge,
                              chunk: knowledge ? chunkID(raw["chunk_id"]) : nil)
        }
    }

    private static func chunkID(_ raw: Any?) -> String? {
        guard let id = raw as? String, id.count == 36, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return id
    }

    /// Значок сайта — `/favicon.ico` на самом сайте (как у сайта Selene); у переадресаций — по имени.
    var favicon: URL? {
        guard !knowledge, !host.isEmpty else { return nil }
        if let url, let scheme = url.scheme, let name = url.host, !Self.isRedirect(url) {
            return URL(string: "\(scheme)://\(name)/favicon.ico")
        }
        return URL(string: "https://\(host)/favicon.ico")
    }

    static func web(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    private static func isRedirect(_ url: URL) -> Bool {
        let name = (url.host ?? "").lowercased()
        return name == googleRedirect || name.hasSuffix("." + googleRedirect)
    }

    private static func bare(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespaces).lowercased()
        return text.hasPrefix("www.") ? String(text.dropFirst(4)) : text
    }

    private static func domainLike(_ value: String) -> Bool {
        value.range(of: "^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", options: .regularExpression) != nil
    }
}
