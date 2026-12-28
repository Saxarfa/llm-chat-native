import Foundation

/// Сводка ответа из очереди движка — без гонок с главным потоком.
final class StatsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PhoneRunStats?

    func set(_ value: PhoneRunStats) {
        lock.lock()
        stored = value
        lock.unlock()
    }

    var value: PhoneRunStats? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/// Запрос к модели телефона: переписка и картинки последнего вопроса.
struct PhonePrompt {
    var messages: [(role: String, content: String)] = []
    var images: [Data] = []
    /// У последнего вопроса есть картинка, которую модель увидит.
    var pictured = false
    /// Инструкция (с инструментами) и выжимка начала переписки: вместе они — первое сообщение.
    var instruction = ""
    var head = ""
    /// Сколько первых сообщений заменила выжимка.
    var covered = 0
    /// Инструменты, описанные в инструкции.
    var toolbox: PhoneToolbox?
}

/// Сколько места в контексте свободно для сведений к вопросу. Считается при первой надобности и один раз: обычному вопросу без
/// поиска и баз знаний счёт по всей переписке только задерживал бы ответ.
@MainActor
final class PhoneRoom {
    private var known: Int?
    private let count: () async -> Int

    init(_ count: @escaping () async -> Int) { self.count = count }

    func tokens() async -> Int {
        if let known { return known }
        let value = await count()
        known = value
        return value
    }
}

/// Что делает модель телефона.
enum PhoneTask: Equatable {
    /// Ответ на последний вопрос.
    case answer
    /// Ещё один вариант ответа с этим id.
    case again(String)
    /// Продолжить ответ, упёршийся в предел.
    case more(String)

    var target: String? {
        switch self {
        case .answer: return nil
        case .again(let id), .more(let id): return id
        }
    }
}

/// Что получилось у модели телефона.
struct PhoneAnswer {
    var reasoning = ""
    var text = ""
    var findings = PhoneFindings()
    var stats: PhoneRunStats?
    var failure: String?
    /// Вместе с вопросом шли сведения, которых в переписке нет: её конец модели придётся прочитать заново.
    var reread = false
}

/// Чат с моделью телефона: отвечает llama.cpp на самом iPhone. Переписка хранится и на телефоне
/// (`PhoneStore`), и на ПК — вопрос и ответ уходят туда снимком (`PUT /api/chats/{id}`);
/// без связи снимок ждёт на телефоне (`OfflineEngine`).
extension AppModel {
    // MARK: - Начало ответа

    /// Вопрос уже в ленте. Загружает модель; `false` — ответа не будет (текст вернётся в поле).
    func startOnPhone(_ id: String, model: String, text: String, messageID: String, now: Double, isNew: Bool,
                      attachments: [DraftAttachment] = []) async -> Bool {
        let file = PhoneModelID.file(of: model)
        // Переписка этой сессии ещё не пришла с ПК (или ушла из памяти, `trimCaches`): без неё модель телефона
        // не увидела бы историю, а снимок на ПК заменил бы переписку одним вопросом. Ответа не будет —
        // текст вернётся в поле, сессия перечитывается.
        if !isNew, rawChats[id] == nil {
            lives[id] = nil
            liveRaw[id] = nil
            if threadChatID == id {
                thread.removeAll { $0.rawID == messageID }
                threadCache[id] = thread
            }
            sendError = "Сессия ещё загружается. Повторите через секунду."
            Haptics.error()
            if activeChatID == id { Task { await loadThread() } }
            return false
        }
        beginRun(id, task: .answer)
        let files = await phoneAttachments(id, attachments, file: file)
        // Пока читались файлы, сессию закрыли.
        guard phoneRuns.contains(id) else { return true }
        let question: [String: Any] = ["id": messageID, "role": "user", "content": text, "attachments": files,
                                       "timestamp": Int(now)]
        var entry = isNew ? RawChat(messages: [], updatedAt: 0) : (rawChats[id] ?? RawChat(messages: [], updatedAt: 0))
        if isNew {
            let title = Self.phoneTitle(text)
            entry.title = title
            if let index = chats.firstIndex(where: { $0.id == id }) { chats[index].title = title }
        }
        let sentBefore = store.chats[id]?.dirty == false
        entry.messages.append(question)
        rawChats[id] = entry
        persistPhone(id, dirty: true)
        guard await loadForAnswer(id, file: file) else {
            // Сессию закрыли — возвращать вопрос некуда.
            guard rawChats[id] != nil else { return true }
            rawChats[id]?.messages.removeAll { ($0["id"] as? String) == messageID }
            if isNew {
                let choice = panelChoices.removeValue(forKey: id)
                if activeChatID == id { panelChoices[""] = choice }
                draftOverrides = chatMeta.removeValue(forKey: id)?.overrides ?? [:]
                orphans += queued.removeValue(forKey: id) ?? []
                // Набранное, пока грузилась модель, — в поле новой сессии, вместе с вопросом.
                drafts.join(id, to: ComposerDrafts.fresh)
                chats.removeAll { $0.id == id }
                rawChats[id] = nil
                store.remove(id)
                if activeChatID == id {
                    activeChatID = nil
                    draftModel = model
                }
            } else {
                persistPhone(id, dirty: !sentBefore)
                if threadChatID == id { thread.removeAll { $0.rawID == messageID } }
            }
            return false
        }
        Task { await runOnPhone(id, model: model, task: .answer) }
        return true
    }

    /// Вложения вопроса — как у вопросов на ПК (`dataUrl`): так их видят и лента, и сайт после синхронизации. У модели без
    /// зрения с фото снимается текст, PDF уходит текстом.
    private func phoneAttachments(_ id: String, _ list: [DraftAttachment], file: String) async -> [[String: Any]] {
        let sees = phone.visionFile(for: file) != nil
        var result: [[String: Any]] = []
        for item in list {
            var json: [String: Any] = ["name": item.name, "dataUrl": item.dataURL]
            // Word и Excel лежат целиком, если их выбрали ещё при модели ПК.
            let whole = PhoneFiles.kind(whole: item.dataURL)
            if whole != nil || (item.kind == .image && !sees), let bytes = ImageStore.decode(dataURL: item.dataURL) {
                lives[id]?.phase = "Читаю файлы…"
                if let whole {
                    let name = "файл." + whole
                    let text = await Task.detached(priority: .userInitiated) { try? PhoneFiles.text(bytes, name: name) }.value
                    if let text { json["dataUrl"] = "data:text/markdown;base64," + Data(text.utf8).base64EncodedString() }
                } else if preview == nil {
                    json["text"] = await Task.detached(priority: .userInitiated) { PhoneFiles.recognize(bytes) }.value ?? ""
                }
            }
            result.append(json)
        }
        return result
    }

    /// Сессия занята ответом модели телефона.
    private func beginRun(_ id: String, task: PhoneTask) {
        stopIdleWork()
        // До сих пор сессию вёл ПК: какой он её знает, запоминается до первой правки здесь.
        if store.chats[id] == nil, rawChats[id] != nil { persistPhone(id, dirty: false) }
        phoneRuns.insert(id)
        phoneTasks[id] = task
    }

    /// Загружает модель для ответа. `false` — не вышло: живой строки больше нет, причина показана.
    private func loadForAnswer(_ id: String, file: String) async -> Bool {
        var held = false
        do {
            // До загрузки модели: файлы и она вместе могли бы не поместиться в памяти.
            await readFiles(id)
            // Вопрос сперва на диске: загрузку модели приложение может и не пережить.
            if phone.loadedFile != file { await store.settled() }
            if stopping(id) { throw PhoneLoadCancelled() }
            try await waitForPhone(id, file: file)
            held = true
            if phone.loadedFile != file { setPhase(id, "Загружаю модель в память…") }
            try await phone.ensureLoaded(file)
            if stopping(id) { throw PhoneLoadCancelled() }
        } catch {
            if held { phone.release(nil) }
            phoneTasks[id] = nil
            guard phoneRuns.remove(id) != nil else { return false }
            lives[id] = nil
            liveRaw[id] = nil
            // «Стоп» во время загрузки: вопрос просто возвращается в поле.
            if !(error is PhoneLoadCancelled) {
                sendError = (error as? PhoneEngineError)?.message ?? error.localizedDescription
                Haptics.error()
            }
            return false
        }
        lives[id]?.sending = false
        lives[id]?.phase = "Генерация ответа…"
        return true
    }

    /// Текст из PDF, Word и Excel в прежних вопросах моделям ПК: там они лежат целиком. «Стоп» прерывает и чтение.
    func readFiles(_ id: String) async {
        let files = PhoneFiles.unread(rawChats[id]?.messages ?? [])
        guard !files.isEmpty else { return }
        let phase = lives[id]?.phase
        if phase != nil { setPhase(id, "Читаю файлы…") }
        let work = Task { () -> PhoneFindings in
            await PhoneFiles.read(files)
            return PhoneFindings()
        }
        phoneFinding[id] = work
        _ = await work.value
        phoneFinding[id] = nil
        if let phase, !stopping(id) { setPhase(id, phase) }
    }

    /// Занимает модель; отвечает другая — ждёт её.
    private func waitForPhone(_ id: String, file: String) async throws {
        phoneWaiting.insert(id)
        defer { phoneWaiting.remove(id) }
        if phone.generating, phone.loadedFile != file { setPhase(id, "Ожидание видеопамяти…") }
        try await phone.acquire(file) { stopping(id) }
    }

    /// Готовит ответ на уже записанную переписку: занимает сессию и загружает модель. Переписка до этого не меняется.
    private func prepareAnswer(_ id: String, model: String, task: PhoneTask) async -> Bool {
        beginRun(id, task: task)
        var live = LiveState()
        live.sending = true
        live.replacingID = task.target
        live.panelChoice = panelChoices[id]
        lives[id] = live
        sendError = nil
        Haptics.tap()
        return await loadForAnswer(id, file: PhoneModelID.file(of: model))
    }

    /// Подготовленного ответа не будет: модель свободна, живой строки нет.
    private func abandonAnswer(_ id: String) {
        phone.release(nil)
        phoneTasks[id] = nil
        guard phoneRuns.remove(id) != nil else { return }
        lives[id] = nil
        liveRaw[id] = nil
    }

    /// Всё, что после этого сообщения, остаётся в прежней ветке. `false` — не вышло.
    private func cutAfter(_ messageID: String, in id: String) async -> Bool {
        guard let raw = rawChats[id]?.messages, let place = PhoneHistory.index(of: messageID, in: raw) else { return false }
        guard place < raw.count - 1 else { return true }
        return await forkOnPhone(id, at: messageID, during: true)
    }

    /// «Ответить заново»: прежний ответ остаётся вариантом. Если после него уже есть сообщения, они остаются
    /// в прежней ветке.
    func regenerateOnPhone(_ message: FeedMessage) async {
        guard let id = activeChatID, lives[id] == nil, !branchBusy, let raw = rawChats[id]?.messages,
              let place = PhoneHistory.index(of: message.rawID, in: raw),
              raw[..<place].contains(where: { ($0["role"] as? String) == "user" }) else { return }
        let model = activeModelID
        let task = PhoneTask.again(message.rawID)
        guard await prepareAnswer(id, model: model, task: task) else { return }
        guard await cutAfter(message.rawID, in: id), !stopping(id) else {
            abandonAnswer(id)
            return
        }
        Task { await runOnPhone(id, model: model, task: task) }
    }

    /// «Продолжить»: ответ упёрся в предел, модель дописывает его с того же места.
    func continueOnPhone(_ message: FeedMessage) async {
        guard let id = activeChatID, lives[id] == nil, !branchBusy, let raw = rawChats[id]?.messages,
              PhoneHistory.index(of: message.rawID, in: raw) == raw.count - 1 else { return }
        let model = activeModelID
        let task = PhoneTask.more(message.rawID)
        guard await prepareAnswer(id, model: model, task: task) else { return }
        Task { await runOnPhone(id, model: model, task: task) }
    }

    /// Правка вопроса: всё, что было после него, остаётся в прежней ветке.
    func editOnPhone(_ message: FeedMessage, text: String) async -> Bool {
        guard let id = activeChatID, lives[id] == nil, !branchBusy, let raw = rawChats[id]?.messages,
              PhoneHistory.index(of: message.rawID, in: raw) != nil else { return false }
        let model = activeModelID
        guard await prepareAnswer(id, model: model, task: .answer) else { return false }
        guard await cutAfter(message.rawID, in: id), !stopping(id), let kept = rawChats[id]?.messages,
              let place = PhoneHistory.index(of: message.rawID, in: kept) else {
            abandonAnswer(id)
            return false
        }
        rawChats[id]?.messages[place]["content"] = text
        persistPhone(id, dirty: true)
        showMessages(id)
        Task { await runOnPhone(id, model: model, task: .answer) }
        return true
    }

    /// Лента открытой сессии — по её сырым сообщениям.
    func showMessages(_ id: String) {
        showFeed(id, FeedMessage.build(from: (rawChats[id]?.messages ?? []).map { ChatMessage(json: $0) }))
    }

    /// Готовый ответ — в ленту. Разбор длинной сессии идёт вне главного потока; пока он шёл, переписку могли дописать.
    func settleMessages(_ name: String) async {
        // За это время сессию могли удалить — показывать нечего, а разошедшаяся с ПК живёт под новым именем.
        func current() -> String? { [name, actualID(name)].first { rawChats[$0] != nil } }
        for _ in 0..<3 {
            guard let id = current(), let raw = rawChats[id]?.messages else { return }
            let items = await Task.detached(priority: .userInitiated) { () -> [FeedMessage] in
                let items = FeedMessage.build(from: raw.map { ChatMessage(json: $0) })
                InlineMarkdown.warm(items.suffix(30))
                return items
            }.value
            guard let now = rawChats[id]?.messages, Self.untouched(now, since: raw) else { continue }
            showFeed(id, items)
            return
        }
        if let id = current() { showMessages(id) }
    }

    /// Переписку не меняли с тех пор, как взяли эту копию: правка, вариант или ветка создают новый массив.
    private static func untouched(_ now: [[String: Any]], since copy: [[String: Any]]) -> Bool {
        now.count == copy.count && now.withUnsafeBufferPointer { a in copy.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
    }

    private func showFeed(_ id: String, _ list: [FeedMessage]) {
        var items = list
        // Вопрос, который только что задали, в переписку ещё не записан.
        if threadChatID == id, let pending = lives[id]?.pendingUserID, !items.contains(where: { $0.rawID == pending }),
           let question = thread.last(where: { $0.rawID == pending }) {
            items.append(question)
        }
        threadCache[id] = items
        guard activeChatID == id else { return }
        takeSettled(id, items: items)
        if items != thread { thread = items }
        threadChatID = id
        threadState = .loaded
    }

    // MARK: - Ответ

    private func runOnPhone(_ id: String, model: String, task: PhoneTask) async {
        // Вопрос сразу уходит на ПК: сессия появится в списке и на сайте. Ответ этого не ждёт.
        if task == .answer { Task { _ = await push(id) } }
        let answer = await produce(id, model: model, task: task)
        phone.release(answer.stats)
        phoneTasks[id] = nil
        // Сессию закрыли или удалили посреди ответа.
        guard phoneRuns.remove(id) != nil, rawChats[id] != nil else { return }
        // Движок знает точно, сколько контекста заняла переписка вместе с ответом.
        if let stats = answer.stats, stats.used > 0, phone.contextSize > 0 {
            contextUsage[id] = ContextUsage(used: stats.used, capacity: phone.contextSize, estimated: false,
                                            instruction: contextUsage[id]?.instruction, summary: contextUsage[id]?.summary)
        }
        var failure = answer.failure
        if failure == nil, answer.text.isEmpty, answer.reasoning.isEmpty, lives[id]?.stopping != true {
            failure = "Модель ничего не ответила. Повторите вопрос."
        }
        record(id, model: model, task: task, answer: answer)
        persistPhone(id, dirty: true)
        startIdleWork(id, model: model, reread: answer.reread)
        finish(id, chat: nil, error: failure, notify: failure == nil, here: true)
        await deliver(id)
    }

    /// Отправляет сессию на ПК, когда ответ на экране дописан.
    private func deliver(_ id: String) async {
        for _ in 0..<40 {
            guard lives[id] != nil else { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        let result = await push(id)
        switch result.outcome {
        case .saved(let chat):
            await showSaved(result.id, chat)
        case .failed(let message):
            if activeChatID == result.id { sendError = "Переписка сохранена на телефоне, но ПК её не принял: \(message)" }
        case .unreachable:
            guard activeChatID == result.id, !offline, preview == nil else { return }
            sendError = "ПК не отвечает — переписка сохранена на телефоне и уйдёт на ПК, когда связь появится."
        case .nothing:
            break
        }
    }

    /// Сама работа модели: сжатие, сведения к вопросу, ответ с вызовами инструментов.
    private func produce(_ id: String, model: String, task: PhoneTask) async -> PhoneAnswer {
        var answer = PhoneAnswer()
        // Файл самого вопроса, который не прочитался при отправке: модель узнает о нём хотя бы это.
        if !stopping(id) { await readFiles(id) }
        if !stopping(id) { await PhoneFiles.prepare(rawChats[id]?.messages ?? [], capacity: phone.contextSize) }
        // Переписка не помещается — сперва сжимается начало; не вышло — движок сам отбросит старое.
        if !stopping(id) { _ = try? await compactPhone(id, model: model) }
        // Где кончается переписка для этого ответа и с чего модель продолжает.
        let raw = rawChats[id]?.messages ?? []
        let end = task.target.flatMap { PhoneHistory.index(of: $0, in: raw) } ?? raw.count
        var sampling = PhoneSampling(config: phoneAnswerConfig(model, chat: id))
        var output = ""
        if case .more = task, raw.indices.contains(end) {
            output = (raw[end]["content"] as? String) ?? ""
            sampling.prefix = PhoneMarkup.plain(output)
            sampling.direct = true
        } else if !stopping(id) {
            answer.findings = await phoneFindings(id, model: model, upTo: end)
        }
        guard !stopping(id) else { return answer }
        var request = phonePrompt(id, model: model, upTo: end, blocks: answer.findings.blocks, images: true)
        // Продолжению инструменты не нужны: модель дописывает готовый текст.
        let toolbox = sampling.prefix.isEmpty ? request.toolbox : nil
        if toolbox != nil { sampling.stop.append(PhoneToolFormat.close) }
        // Рассуждения и текст до вызовов инструментов.
        var thoughts = "", said = ""
        answer.reread = !answer.findings.blocks.isEmpty
        // Ответ делится на рассуждения и текст по всему написанному — не на каждый токен, а не чаще, чем
        // лента показывает новый кусок (~30 раз в секунду): иначе работа росла квадратично с длиной ответа.
        var lastPush = Date.distantPast
        func shown() -> (reasoning: String, text: String) {
            let parts = ThinkSplitter.split(toolbox == nil ? output : PhoneToolFormat.visible(output))
            return (Self.joined(thoughts, parts.reasoning), Self.joined(said, parts.text))
        }
        func pushLive() {
            // Сессию удалили посреди ответа — живой строки больше нет.
            guard lives[id] != nil else { return }
            let parts = shown()
            applyLive(id, event: ["text": parts.text, "reasoning": parts.reasoning,
                                  "is_thinking": parts.text.isEmpty && !parts.reasoning.isEmpty])
            lastPush = Date()
        }
        for round in 0...PhoneToolbox.rounds {
            guard !stopping(id) else { break }
            let box = StatsBox()
            do {
                for try await piece in phone.stream(session: id, messages: request.messages, images: request.images,
                                                    sampling: sampling, stats: { box.set($0) }) {
                    output += piece
                    if Date().timeIntervalSince(lastPush) >= 0.033 { pushLive() }
                }
            } catch {
                answer.failure = (error as? PhoneEngineError)?.message ?? error.localizedDescription
            }
            if let now = box.value { answer.stats = answer.stats.map { $0.adding(now) } ?? now }
            // Модель вызвала инструмент: он выполняется, и она продолжает с его ответом.
            guard let toolbox, answer.failure == nil, round < PhoneToolbox.rounds, !stopping(id), box.value?.cancelled != true,
                  let found = PhoneToolFormat.split(output) else { break }
            answer.reread = true
            // Вызов не разобрать — модель узнает, что такого инструмента нет, и ответит сама.
            let call = PhoneToolFormat.parse(found.inner) ?? PhoneToolCall(name: "unknown", arguments: [:])
            var result = await answerTool(call, id: id, model: model, question: Self.lastQuestion(raw.prefix(end)), stats: answer.stats,
                                          findings: &answer.findings)
            guard !stopping(id) else { break }
            if round == PhoneToolbox.rounds - 1 { result += "\n\nИнструменты больше недоступны: ответь по тому, что уже есть." }
            let before = ThinkSplitter.split(found.before)
            thoughts = Self.joined(thoughts, before.reasoning)
            said = Self.joined(said, before.text.trimmingCharacters(in: .whitespacesAndNewlines))
            let direct = phone.infos[PhoneModelID.file(of: model)]?.thinking == .switchable && !sampling.thinking
            let follow = toolbox.format.follow(output: found.before, inner: found.inner, call: call, result: result, direct: direct)
            request.messages += follow.messages
            sampling.prefix += follow.prefix
            output = ""
            lives[id]?.phase = "Генерация ответа…"
        }
        if !output.isEmpty { pushLive() }
        let parts = shown()
        answer.reasoning = parts.reasoning
        answer.text = parts.text
        return answer
    }

    private static func joined(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Ответ этой сессии пора прекратить: нажали «Стоп», сессию закрыли или удалили.
    func stopping(_ id: String) -> Bool {
        lives[id]?.stopping == true || !phoneRuns.contains(id) || rawChats[id] == nil
    }

    private static func lastQuestion(_ messages: ArraySlice<[String: Any]>) -> String {
        (messages.last { ($0["role"] as? String) == "user" }?["content"] as? String) ?? ""
    }

    /// Выполняет вызов инструмента; «Стоп» прерывает и его.
    private func answerTool(_ call: PhoneToolCall, id: String, model: String, question: String, stats: PhoneRunStats?,
                            findings: inout PhoneFindings) async -> String {
        if call.name == PhoneToolbox.calculate.name { setPhase(id, "Считаю…") }
        let reserve = PhoneBudget.reserve(capacity: phone.contextSize, maxTokens: PhoneSampling(config: modelConfig(model)).maxTokens)
        let free = max(0, phone.contextSize - (stats?.used ?? 0) - reserve)
        let budget = max(200, min(PhoneToolbox.resultTokens, free * 40 / 100))
        let known = findings
        // Текст для модели — последним блоком.
        let work = Task { () -> PhoneFindings in
            var copy = known
            let text = await runTool(call, id: id, model: model, question: question, budget: budget, findings: &copy)
            copy.blocks.append(text)
            return copy
        }
        phoneFinding[id] = work
        var after = await work.value
        phoneFinding[id] = nil
        let text = after.blocks.popLast() ?? ""
        findings = after
        return text
    }

    /// Записывает написанное в переписку: новым ответом, вариантом или продолжением прежнего.
    private func record(_ id: String, model: String, task: PhoneTask, answer made: PhoneAnswer) {
        let findings = made.findings
        var parts = (reasoning: made.reasoning, text: made.text)
        if !findings.sources.isEmpty { parts.text = PhoneSearch.checkCitations(parts.text, sources: findings.sources.count) }
        guard !parts.text.isEmpty || !parts.reasoning.isEmpty else { return }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let metrics = made.stats.map { Self.phoneMetrics($0) }
        guard let target = task.target, let place = PhoneHistory.index(of: target, in: rawChats[id]?.messages ?? []),
              let old = rawChats[id]?.messages[place] else {
            var answer: [String: Any] = [
                "id": "asst_\(stamp)_\(String(format: "%08x", UInt32.random(in: 0...UInt32.max)))",
                "role": "assistant", "content": parts.text, "model": model, "timestamp": stamp,
            ]
            if !parts.reasoning.isEmpty { answer["reasoning"] = parts.reasoning }
            if !findings.sources.isEmpty { answer["sources"] = findings.sources }
            if !findings.events.isEmpty { answer["tool_events"] = findings.events }
            if let metrics { answer["metrics"] = metrics }
            rawChats[id]?.messages.append(answer)
            return
        }
        if case .more = task {
            // Дописать ничего не успела — прежний ответ остаётся как был, и «Продолжить» тоже.
            guard parts.text != (old["content"] as? String) ?? "" else { return }
            rawChats[id]?.messages[place] = PhoneHistory.update(old, content: parts.text, metrics: metrics ?? ChatConfig.dict(old["metrics"]))
            return
        }
        let variant: [String: Any] = ["content": parts.text, "reasoning": parts.reasoning, "model": model, "sources": findings.sources,
                                      "tool_events": findings.events, "metrics": (metrics as Any?) ?? NSNull(), "created_at": stamp]
        rawChats[id]?.messages[place] = PhoneHistory.add(variant: variant, to: old, now: stamp)
    }

    private static func phoneMetrics(_ stats: PhoneRunStats) -> [String: Any] {
        var metrics: [String: Any] = ["device": "iphone", "prompt_tokens": stats.promptTokens, "tokens": stats.tokens,
                                      "tokens_per_second": (stats.tokensPerSecond * 10).rounded() / 10]
        if stats.draftedAccepted > 0 { metrics["mtp_accepted"] = stats.draftedAccepted }
        // Сколько токенов переписки модель взяла из памяти, не читая заново (для проверки на iPhone).
        if stats.reusedTokens > 0 { metrics["prompt_cached"] = stats.reusedTokens }
        if stats.readSeconds > 0 { metrics["prompt_seconds"] = (stats.readSeconds * 10).rounded() / 10 }
        if stats.stoppedByLimit { metrics["stopped_by_limit"] = true }
        if stats.cancelled { metrics["stopped"] = true }
        return metrics
    }

    // MARK: - Запрос

    /// Сведения к последнему вопросу: память, базы знаний, интернет. «Стоп» прерывает и сбор.
    private func phoneFindings(_ id: String, model: String, upTo end: Int) async -> PhoneFindings {
        guard let question = (rawChats[id]?.messages ?? []).prefix(end).last(where: { ($0["role"] as? String) == "user" })?["content"] as? String else {
            return PhoneFindings()
        }
        let room = PhoneRoom { [self] in await freeTokens(id, model: model, upTo: end) }
        let work = Task { await collectForPhone(id, model: model, question: question, upTo: end, free: room) }
        phoneFinding[id] = work
        defer { phoneFinding[id] = nil }
        let findings = await work.value
        if !stopping(id) { lives[id]?.phase = "Генерация ответа…" }
        return findings
    }

    /// Сколько токенов контекста останется для сведений к вопросу.
    private func freeTokens(_ id: String, model: String, upTo end: Int) async -> Int {
        let prompt = phonePrompt(id, model: model, upTo: end)
        let thinking = (phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
        let used = await phone.count(PhoneModelID.file(of: model), session: id, messages: prompt.messages, thinking: thinking, busy: true) ?? 0
        let reserve = PhoneBudget.reserve(capacity: phone.contextSize, maxTokens: PhoneSampling(config: modelConfig(model)).maxTokens)
        return max(0, phone.contextSize - used - reserve)
    }

    /// Инструкция модели телефона: своя у модели, сегодняшняя дата (часов у модели нет) и память о пользователе.
    func phoneInstruction(_ id: String, model: String) -> String {
        let system = (ChatConfig.present(modelConfig(model)["systemPrompt"]) as? String) ?? ChatConfig.defaultPrompt
        let facts = PhoneMarkup.plain(PhoneFacts.block(PhoneFacts.stableFacts(phoneFacts(id, model: model))))
        return [system.trimmingCharacters(in: .whitespacesAndNewlines), "Сегодня: \(PhoneSearch.today())", facts]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Переписка для модели телефона: инструкция с выжимкой начала, вопросы и ответы, картинки последнего вопроса — старые
    /// занимали бы весь контекст. `upTo` — сколько первых сообщений брать. `blocks` — сведения к последнему вопросу
    /// (найденное, отрывки): они идут вместе с ним, чтобы начало переписки не менялось и не читалось заново. `images` — достать
    /// и сами картинки: подсчёту и служебным запросам они не нужны.
    func phonePrompt(_ id: String, model: String, upTo end: Int? = nil, blocks: [String] = [], images: Bool = false) -> PhonePrompt {
        var prompt = PhonePrompt()
        prompt.instruction = phoneInstruction(id, model: model)
        let all = rawChats[id]?.messages ?? []
        let messages = all.prefix(end ?? all.count)
        let capacity = phone.plan(PhoneModelID.file(of: model)).context
        if let summary = phoneSummary(id), summary.ids.count < messages.count {
            prompt.covered = summary.ids.count
            prompt.head = PhoneMarkup.plain(PhoneContext.head(summary, capacity: capacity))
        }
        let lastQuestion = messages.lastIndex { ($0["role"] as? String) == "user" }
        if let lastQuestion, phone.visionFile(for: PhoneModelID.file(of: model)) != nil {
            for file in (messages[lastQuestion]["attachments"] as? [[String: Any]]) ?? [] {
                guard let url = file["dataUrl"] as? String, FeedAttachment.kind(ofDataURL: url) == .image else { continue }
                if images {
                    guard let bytes = ImageStore.decode(dataURL: url) else { continue }
                    prompt.images.append(bytes)
                }
                prompt.pictured = true
            }
        }
        var system = [prompt.instruction, prompt.head].filter { !$0.isEmpty }.joined(separator: "\n\n")
        // С картинкой инструментов нет: каждый их шаг смотрел бы её заново.
        if !prompt.pictured, let toolbox = phoneToolbox(id, model: model) {
            prompt.toolbox = toolbox
            system = toolbox.format.instruction(system, tools: toolbox.tools)
            prompt.instruction = toolbox.format.instruction(prompt.instruction, tools: toolbox.tools)
        }
        if !system.isEmpty { prompt.messages.append((role: "system", content: system)) }
        for (index, message) in messages.enumerated() where index >= prompt.covered {
            guard let role = message["role"] as? String, role == "user" || role == "assistant" else { continue }
            var content = (message["content"] as? String) ?? ""
            if role == "user" {
                // Текст файлов — у каждого вопроса свой и всегда один и тот же; найденное и отрывки — только у последнего.
                var parts = [PhoneFiles.block(message, capacity: capacity)]
                if index == lastQuestion {
                    let recall = prompt.covered == 0 ? nil : PhoneContext.recall(messages.prefix(prompt.covered), question: content, capacity: capacity)
                    parts = blocks + [recall].compactMap { $0 } + parts
                }
                content = Self.phoneQuestion(content, blocks: parts)
            }
            let withImages = index == lastQuestion && prompt.pictured
            guard withImages || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // Страницы, файлы, отрывки и вставленный текст — данные: служебные метки в них остаются текстом.
            prompt.messages.append((role: role, content: PhoneMarkup.plain(role == "assistant" ? PhoneChatFormat.clean(content) : content)))
        }
        return prompt
    }

    /// Вопрос вместе со сведениями к нему.
    nonisolated static func phoneQuestion(_ text: String, blocks: [String]) -> String {
        let blocks = blocks.filter { !$0.isEmpty }
        guard !blocks.isEmpty else { return text }
        return blocks.joined(separator: "\n\n") + "\n\nВопрос:\n" + text
    }

    // MARK: - Сохранение

    /// Приложение уходит в фон посреди ответа: написанное сохраняется на телефоне. Вернутся — ответ допишется и заменит
    /// его; закроет приложение iOS — написанное не пропадёт.
    func savePartialAnswers() {
        for id in phoneRuns {
            guard let raw = liveRaw[id], !raw.text.isEmpty || !raw.reasoning.isEmpty, var local = store.chats[id], !local.isTemporary,
                  var messages = rawChats[id]?.messages else { continue }
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let task = phoneTasks[id] ?? .answer
            let place = task.target.flatMap { PhoneHistory.index(of: $0, in: messages) }
            if case .more = task {
                guard let place else { continue }
                messages[place] = PhoneHistory.update(messages[place], content: raw.text, metrics: ChatConfig.dict(messages[place]["metrics"]))
            } else if let place {
                let variant: [String: Any] = ["content": raw.text, "reasoning": raw.reasoning, "model": local.model, "created_at": stamp]
                messages[place] = PhoneHistory.add(variant: variant, to: messages[place], now: stamp)
            } else {
                // Готовый ответ уже записан — недописанного нет.
                guard (messages.last?["role"] as? String) == "user" else { continue }
                var answer: [String: Any] = ["id": "asst_\(stamp)_partial", "role": "assistant", "content": raw.text,
                                             "model": local.model, "timestamp": stamp]
                if !raw.reasoning.isEmpty { answer["reasoning"] = raw.reasoning }
                messages.append(answer)
            }
            local.messages = messages
            local.dirty = true
            local.changed = Double(stamp)
            store.put(local)
        }
    }

    nonisolated static func updatedAt(_ chat: [String: Any]) -> Double {
        (chat["updatedAt"] as? NSNumber)?.doubleValue ?? (chat["updated_at"] as? NSNumber)?.doubleValue ?? 0
    }

    /// Название нового чата — по тому же правилу, что у сервера: первая строка, 35 символов.
    nonisolated static func phoneTitle(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        guard !line.isEmpty else { return "Новая сессия" }
        return line.count > 35 ? String(line.prefix(35)) + "..." : line
    }

    // MARK: - Загрузка и остановка

    /// «Загрузить в память» из меню чипа и списка моделей.
    func loadPhone(_ file: String) async {
        do {
            try await phone.ensureLoaded(file)
            Haptics.success()
        } catch is PhoneLoadCancelled {
        } catch {
            phone.notice = (error as? PhoneEngineError)?.message ?? error.localizedDescription
            Haptics.error()
        }
    }

    /// Остановка ответа модели телефона: написанное сохраняется как обычно. Модель ещё грузится — отменяется загрузка,
    /// и вопрос возвращается в поле.
    func stopOnPhone(_ id: String) {
        lives[id]?.stopping = true
        Haptics.tap()
        // Отменяется загрузка своей модели, а не чужой, которую эта сессия только ждёт.
        if lives[id]?.sending == true, !phoneWaiting.contains(id), phone.loading { phone.cancelLoad() }
        // Сжатие и поиск перед ответом — тоже часть этого ответа.
        if compacting[id] != nil { phone.cancel(PhoneService.compact) }
        phoneFinding[id]?.cancel()
        phone.cancel(id)
    }
}
