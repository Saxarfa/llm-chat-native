import Foundation

/// Ход сжатия: сколько кусков готово из скольких.
struct CompactProgress: Equatable {
    var done = 0
    var total = 0
}

/// Сжатие переписки — для окна «Контекст».
struct CompactInfo: Equatable {
    var auto = true
    /// Сколько сообщений заменила выжимка и сколько их всего.
    var covered = 0
    var total = 0
    var text = ""
    /// Номер состояния на сервере; у моделей телефона не нужен.
    var version = 0
    var busy = false

    init(auto: Bool = true, covered: Int = 0, total: Int = 0, text: String = "") {
        self.auto = auto
        self.covered = covered
        self.total = total
        self.text = text
    }

    /// Ответ `GET /api/chats/{id}/context`.
    init(json: [String: Any]) {
        auto = (json["auto_compact"] as? Bool) ?? true
        covered = (json["covered_count"] as? NSNumber)?.intValue ?? 0
        total = (json["message_count"] as? NSNumber)?.intValue ?? 0
        text = (ChatConfig.dict(json["compression"])["text"] as? String) ?? ""
        version = (json["version"] as? NSNumber)?.intValue ?? 0
        busy = (json["busy"] as? Bool) ?? false
    }
}

/// Сжатие переписки. У модели телефона старые сообщения заменяет выжимка, которую пишет она сама (`PhoneContext`);
/// у моделей ПК и облака это делает сервер. Сами сообщения остаются в сессии.
extension AppModel {
    // MARK: - Модель телефона

    /// Выжимка сессии, если она ещё годится: начало переписки не менялось.
    func phoneSummary(_ id: String) -> PhoneSummary? {
        guard let local = store.chats[id], let summary = local.digest,
              PhoneContext.isValid(summary, for: rawChats[id]?.messages ?? local.messages) else { return nil }
        return summary
    }

    func setSummary(_ id: String, _ summary: PhoneSummary?) {
        guard var local = store.chats[id] else { return }
        local.digest = summary
        store.put(local)
        summaryDrafts[id] = nil
        summaryRevision += 1
    }

    /// Сжимает начало переписки, если она не помещается. `force` — по просьбе, `background` — заранее, пока читают ответ.
    /// `true` — сжали. Модель уже должна быть в памяти.
    @discardableResult
    func compactPhone(_ id: String, model: String, force: Bool = false, background: Bool = false) async throws -> Bool {
        let file = PhoneModelID.file(of: model)
        guard compacting[id] == nil, let raw = rawChats[id]?.messages,
              force || store.chats[id]?.autoCompact != false else { return false }
        guard raw.count >= 4 else {
            if force { throw PhoneEngineError(message: "Пока нечего сжимать: нужны хотя бы два вопроса с ответами.") }
            return false
        }
        let capacity = phone.contextSize
        let maxTokens = PhoneSampling(config: modelConfig(model)).maxTokens
        let old = phoneSummary(id)
        let covered = old?.ids.count ?? 0
        let head = old.map { PhoneContext.head($0, capacity: capacity) } ?? ""
        // Последние два текста — инструкция с инструментами и прежняя выжимка: они займут место вместе с перепиской.
        let instruction = phoneInstruction(id, model: model)
        let system = phoneToolbox(id, model: model).map { $0.format.instruction(instruction, tools: $0.tools) } ?? instruction
        let texts = raw.map { PhoneContext.text($0) + PhoneFiles.block($0, capacity: capacity) } + [system, head]
        guard capacity > 0, let counted = await phone.count(file, texts: texts), counted.count == texts.count,
              background || force || !stopping(id) else { return false }
        let sizes = counted.prefix(raw.count).map { $0 + 8 }
        let extra = counted.suffix(2).reduce(16, +)
        let used = extra + sizes[covered...].reduce(0, +)
        let limit = background ? PhoneBudget.early(capacity: capacity, maxTokens: maxTokens)
                               : PhoneBudget.threshold(capacity: capacity, maxTokens: maxTokens)
        guard force || used >= limit else { return false }
        let roles = raw.map { ($0["role"] as? String) ?? "" }
        guard let start = PhoneContext.cut(roles: roles, sizes: sizes, capacity: capacity, extra: extra, force: force),
              start > covered else {
            if force { throw PhoneEngineError(message: "Старые сообщения уже сжаты. Новую часть пока оставляю целиком.") }
            return false
        }
        let chunks = PhoneContext.chunks(raw.prefix(start), budget: PhoneContext.chunkBudget(capacity)) { message in
            PhoneFiles.block(message, capacity: capacity)
        }
        var ready = summaryDrafts[id] ?? [:]
        for block in old?.blocks ?? [] { ready[block.hash] = block }
        let missing = chunks.filter { ready[$0.hash] == nil }.count
        compacting[id] = CompactProgress(total: missing)
        defer { compacting[id] = nil }
        var blocks: [PhoneSummary.Block] = []
        for chunk in chunks {
            if let block = ready[chunk.hash] {
                blocks.append(block)
                continue
            }
            if !background, !force, stopping(id) { return false }
            if !background, lives[id] != nil {
                let done = compacting[id]?.done ?? 0
                lives[id]?.phase = missing > 1 ? "Сжимаю переписку: блок \(done + 1) из \(missing)…" : "Бережно сжимаю старую переписку…"
            }
            guard let text = await summarize(chunk, file: file, background: background) else {
                if force { throw PhoneEngineError(message: "Модель не завершила выжимку. История осталась целой; попробуйте ещё раз.") }
                return false
            }
            let block = PhoneSummary.Block(hash: chunk.hash, text: text, quotes: PhoneContext.quotes(chunk))
            summaryDrafts[id, default: [:]][block.hash] = block
            blocks.append(block)
            compacting[id]?.done += 1
        }
        // Пока писалась выжимка, переписку могли изменить.
        guard let now = rawChats[id]?.messages, now.count >= start,
              PhoneContext.fingerprint(now.prefix(start)) == PhoneContext.fingerprint(raw.prefix(start)) else { return false }
        let summary = PhoneSummary(ids: now.prefix(start).enumerated().map { PhoneContext.id($1, $0) },
                                   hash: PhoneContext.fingerprint(now.prefix(start)), blocks: blocks,
                                   time: Date().timeIntervalSince1970)
        let after = await phone.count(file, texts: [PhoneContext.head(summary, capacity: capacity)])?.first ?? 0
        guard counted[raw.count] + 16 + after + sizes[start...].reduce(0, +) < used else {
            if force { throw PhoneEngineError(message: "Выжимка не сократила контекст. Старые сообщения оставлены целиком.") }
            return false
        }
        setSummary(id, summary)
        return true
    }

    private func summarize(_ chunk: PhoneContext.Chunk, file: String, background: Bool) async -> String? {
        // Модель, которая рассуждает всегда, сперва потратит токены на рассуждения.
        let limit = PhoneContext.summaryLimit(chunk) + (phone.infos[file]?.thinking == .always ? 1200 : 0)
        guard let answer = await phone.ask(session: PhoneService.compact, messages: PhoneContext.request(chunk),
                                           sampling: .service(maxTokens: limit, temperature: 0.15),
                                           background: background) else { return nil }
        return PhoneContext.clean(answer.text, cutOff: answer.cut)
    }

    // MARK: - Между ответами

    /// Пока человек читает ответ, модель телефона придумывает название и готовит следующий ответ: сжимает переписку заранее
    /// и читает новое начало. Вопрос прерывает работу, готовые куски остаются. `reread` — вопрос шёл со сведениями
    /// (поиск), которых в переписке нет: её конец тоже прочитать заранее.
    func startIdleWork(_ id: String, model: String, reread: Bool = false) {
        phoneIdle?.cancel()
        phoneIdle = Task { [weak self] in
            // Ответ ещё дописывается на экране — живой строки уже не будет.
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if self?.lives[id] == nil { break }
            }
            guard let self, self.canIdle(id, model: model) else { return }
            await self.titleOnPhone(id, model: model)
            guard self.canIdle(id, model: model) else { return }
            let compacted = (try? await self.compactPhone(id, model: model, background: true)) ?? false
            guard compacted || reread, self.canIdle(id, model: model) else { return }
            let thinking = (self.phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
            await self.phone.prime(id, messages: self.phonePrompt(id, model: model).messages, thinking: thinking)
            if self.activeChatID == id { await self.measureContext() }
        }
    }

    /// Работа между ответами ещё уместна: сессия та же, модель в памяти и свободна.
    func canIdle(_ id: String, model: String) -> Bool {
        !Task.isCancelled && lives[id] == nil && rawChats[id] != nil && phone.idleReady
            && phone.loadedFile == PhoneModelID.file(of: model)
            && chats.first { $0.id == id }?.modelID == model
    }

    func stopIdleWork() {
        phoneIdle?.cancel()
        phoneIdle = nil
        phone.cancelBackground()
    }

    // MARK: - Окно «Контекст»

    /// Сжатие открытой сессии. `nil` — неизвестно (нет связи с ПК).
    func compactInfo() async -> CompactInfo? {
        guard let id = activeChatID else { return nil }
        if preview != nil { return PreviewScene.compactSample }
        if PhoneModelID.isPhone(activeModelID) { return phoneCompactInfo(id) }
        guard !offline, let api else { return nil }
        let branch = APIClient.pathSafe(chatMeta[id]?.branch ?? "main")
        guard let json = try? await api.json("/api/chats/\(APIClient.pathSafe(id))/context?expected_branch_id=\(branch)") else { return nil }
        return CompactInfo(json: json)
    }

    private func phoneCompactInfo(_ id: String) -> CompactInfo {
        let summary = phoneSummary(id)
        return CompactInfo(auto: store.chats[id]?.autoCompact ?? true, covered: summary?.ids.count ?? 0,
                           total: rawChats[id]?.messages.count ?? 0, text: summary?.text ?? "")
    }

    func setAutoCompact(_ on: Bool, info: CompactInfo) async throws -> CompactInfo {
        try await changeContext(info, action: "auto_compact", value: on) { id in
            guard var local = store.chats[id] else { return }
            local.autoCompact = on
            store.put(local)
        }
    }

    /// Убирает выжимку: модель снова получит всю переписку.
    func clearSummary(_ info: CompactInfo) async throws -> CompactInfo {
        try await changeContext(info, action: "clear_summary", value: nil) { id in setSummary(id, nil) }
    }

    /// «Сжать сейчас».
    func compactNow() async throws -> CompactInfo {
        guard let id = activeChatID else { return CompactInfo() }
        let model = activeModelID
        if PhoneModelID.isPhone(model) {
            guard lives[id] == nil, !phone.generating else { throw PhoneEngineError(message: "Модель занята. Дождитесь конца ответа.") }
            stopIdleWork()
            let file = PhoneModelID.file(of: model)
            try await phone.acquire(file) { false }
            defer { phone.release(nil) }
            try await phone.ensureLoaded(file)
            try await compactPhone(id, model: model, force: true)
            return phoneCompactInfo(id)
        }
        guard let api, compacting[id] == nil else { throw APIError.unreachable }
        let request = ChatConfig.payload(chatID: id, model: model, settings: panelSettings, overrides: chatMeta[id]?.overrides,
                                         branch: chatMeta[id]?.branch ?? "main", serverURL: serverURL, message: "", messageID: "")
        var body: [String: Any] = ["expected_branch_id": chatMeta[id]?.branch ?? "main", "model": request["model"] ?? model,
                                   "settings": request["settings"] ?? [String: Any]()]
        if let prompt = request["system_prompt"] { body["system_prompt"] = prompt }
        compacting[id] = CompactProgress()
        defer { compacting[id] = nil }
        let json = try await api.json("/api/chats/\(APIClient.pathSafe(id))/context/compress", method: "POST", body: body, timeout: 300)
        return CompactInfo(json: json)
    }

    private func changeContext(_ info: CompactInfo, action: String, value: Bool?,
                               onPhone: (String) -> Void) async throws -> CompactInfo {
        guard let id = activeChatID else { return info }
        if PhoneModelID.isPhone(activeModelID) {
            onPhone(id)
            return phoneCompactInfo(id)
        }
        guard let api else { throw APIError.unreachable }
        var body: [String: Any] = ["expected_branch_id": chatMeta[id]?.branch ?? "main", "version": info.version, "action": action]
        if let value { body["value"] = value }
        return CompactInfo(json: try await api.json("/api/chats/\(APIClient.pathSafe(id))/context", method: "PATCH", body: body))
    }
}
