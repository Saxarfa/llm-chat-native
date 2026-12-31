import Foundation

/// «Агент» ПК: что прислал поток `/api/agent/events` — перенос `agentStream.ts`. Менять вместе с сайтом.
struct AgentFile: Equatable, Identifiable {
    struct Row: Equatable {
        let number: Int
        let mark: String
        let text: String
    }

    let path: String
    let what: String
    let added: Int
    let removed: Int
    /// Строки правки; `nil` внутри — пропуск между участками.
    let rows: [Row?]
    let more: Int
    let binary: Bool

    var id: String { path }
    var name: String { AgentText.fileName(path) }

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let path = json["path"] as? String else { return nil }
        self.path = path
        what = json["what"] as? String ?? "changed"
        added = AgentText.int(json["added"]) ?? 0
        removed = AgentText.int(json["removed"]) ?? 0
        more = AgentText.int(json["more"]) ?? 0
        binary = json["binary"] as? Bool ?? false
        rows = ((json["rows"] as? [Any]) ?? []).map { item in
            guard let row = item as? [Any], row.count == 3, let number = AgentText.int(row[0]) else { return nil }
            return Row(number: number, mark: row[1] as? String ?? "", text: AgentText.native(row[2]))
        }
    }

    static func list(_ raw: Any?) -> [AgentFile] {
        let diff = ChatConfig.dict(raw)
        return ((diff["files"] as? [Any]) ?? []).compactMap(AgentFile.init)
    }
}

/// Вопрос модели человеку: до четырёх в одном вызове.
struct AgentAsk: Equatable {
    let question: String
    let options: [String]
    let details: [String]
    let multiple: Bool
}

struct AgentReply: Equatable {
    var choices: [Int] = []
    var words = ""

    var isEmpty: Bool { choices.isEmpty && words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var json: [String: Any] { ["choices": choices.sorted(), "words": words.trimmingCharacters(in: .whitespacesAndNewlines)] }
}

struct AgentGiven: Equatable, Identifiable {
    let id: String
    let name: String
}

/// Находка проверки изменений.
struct AgentFinding: Equatable {
    let place: String
    let severity: String
    let summary: String
    let scenario: String

    init(_ json: [String: Any]) {
        place = (json["file"] as? String ?? "") + (AgentText.int(json["line"]).map { ":" + String($0) } ?? "")
        severity = json["severity"] as? String ?? ""
        summary = json["summary"] as? String ?? ""
        scenario = json["scenario"] as? String ?? ""
    }

    var words: String { [place, summary, scenario].filter { !$0.isEmpty }.joined(separator: "\n") }
    var level: String? { ["important": "Важно", "pre_existing": "Было раньше", "nit": "Мелочь"][severity] }
}

struct AgentItem: Equatable, Identifiable {
    let id: String
    let kind: String
    var text = ""
    var name = ""
    var target = ""
    var note = ""
    var command = ""
    var state = ""
    var output = ""
    var files: [AgentFile] = []
    var moved: [String] = []
    var pictures: [String] = []
    var attachments: [AgentGiven] = []
    var findings: [AgentFinding] = []
    var rewind = false
    var editable = false
    var isHelper: Bool { ["task", "task_work", "Agent", "Task"].contains(name) }
    var questions: [AgentAsk] = []
    var answer = ""
    var time = ""
    var bad = false
    var undone = false
    /// Заметка об очистке контекста.
    var cleared = false
    var turn: Int?
    /// Идущая задача плана.
    var stage = ""

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let id = json["id"] as? String, let kind = json["kind"] as? String else { return nil }
        func text(_ key: String) -> String { AgentText.native(json[key]) }
        self.id = id
        self.kind = kind
        self.text = text("text")
        name = text("name")
        target = text("target")
        note = text("note").trimmingCharacters(in: .whitespacesAndNewlines)
        command = text("command")
        state = text("state")
        output = text("output")
        // У конца хода файлы лежат в `changes`, у шага — в `diff`.
        files = AgentFile.list(json[kind == "end" ? "changes" : "diff"])
        moved = ChatConfig.dict(json["diff"])["moved"] as? [String] ?? []
        pictures = ((json["pictures"] as? [[String: Any]]) ?? []).compactMap { $0["blob"] as? String }
        rewind = json["rewind"] as? Bool ?? false
        editable = json["editable"] as? Bool ?? false
        attachments = (json["files"] as? [[String: Any]] ?? []).compactMap {
            guard let name = $0["name"] as? String else { return nil }
            return AgentGiven(id: $0["id"] as? String ?? "", name: name)
        }
        findings = (json["findings"] as? [[String: Any]] ?? []).map(AgentFinding.init)
        questions = ((json["questions"] as? [[String: Any]]) ?? []).map { item in
            let options = (item["options"] as? [[String: Any]]) ?? []
            return AgentAsk(question: item["question"] as? String ?? "", options: options.map { $0["label"] as? String ?? "" },
                            details: options.map { $0["description"] as? String ?? "" }, multiple: item["multiSelect"] as? Bool ?? false)
        }
        answer = text("answer")
        time = text("time")
        bad = json["bad"] as? Bool ?? false
        undone = json["undone"] as? Bool ?? false
        cleared = json["cleared"] as? Bool ?? false
        turn = AgentText.int(json["turn"])
        stage = ((json["todos"] as? [[String: Any]]) ?? []).first { $0["status"] as? String == "in_progress" }?["content"] as? String ?? ""
    }

    var isCall: Bool { kind == "call" }
    /// Чтение навыка визуализаций (`visualSkill` сайта).
    var isVisualSkill: Bool {
        guard name == "read_file", isCall else { return false }
        let parts = target.lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.suffix(2).elementsEqual(["visualize", "skill.md"])
    }
    var running: Bool { ["run", "wait", "ask", "review"].contains(state) }
    /// `u12` → 12: номер сообщения или конца хода в журнале.
    var number: Int { Int(id.dropFirst()) ?? 0 }
    /// `c8.0` → вызов харнеса.
    var call: (reply: Int, index: Int) {
        let parts = id.dropFirst().split(separator: ".").compactMap { Int($0) }
        return (parts.first ?? 0, parts.count > 1 ? parts[1] : 0)
    }

    /// Код выхода команды или отказ инструмента.
    var failure: String? {
        if name == "run_command", output.hasPrefix("Код выхода: ") {
            let code = output.dropFirst(12).prefix { $0 == "-" || $0.isNumber }
            if code != "0" { return "код \(code)" }
        }
        switch state {
        case "error", "unknown": return "Ошибка"
        case "denied": return "Запрещено"
        case "rejected": return "Отклонено"
        case "cancelled": return "Не выполнено"
        default: return nil
        }
    }

    /// Вывод команды без первой строки «Код выхода: 0 · 2,1 с».
    var printed: String {
        guard name == "run_command" else { return output }
        let first = output.prefix { $0 != "\n" }
        guard ["Код выхода", "Остановлено", "Прервано"].contains(where: { first.hasPrefix($0) }) else { return output }
        return String(output.dropFirst(first.count + 1))
    }

    /// Чем занят шаг: пояснение модели, файл или команда.
    var title: String {
        if isVisualSkill { return "Навык визуализации" }
        if name == "run_command" || ["edit_file", "write_file", "apply_patch"].contains(name), !note.isEmpty {
            return note.prefix(1).uppercased() + note.dropFirst()
        }
        if !command.isEmpty { return AgentText.shortCommand(command) }
        if AgentText.edits.contains(name) || name == "read_file" { return AgentText.fileName(target) }
        if let own = AgentText.tools[name] { return target.isEmpty ? own : target }
        // Чужой инструмент: одна цель без его имени ничего не говорит.
        return [AgentToolNames.name(name, running: state == "run"), target].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var symbol: String {
        switch name {
        case "run_command", "command_output", "stop_command": return "terminal"
        case "edit_file", "apply_patch", "move_file", "take_files": return "pencil"
        case "write_file": return "doc.badge.plus"
        case "delete_file": return "trash"
        case "read_file": return "doc.text"
        case "list_files": return "folder"
        case "search": return "magnifyingglass"
        case "web_search", "web_fetch": return "globe"
        case "browser": return "macwindow"
        case "screenshot", "computer": return "display"
        case "make_image": return "photo"
        case "task", "task_work", "Agent", "Task": return "person.2"
        default: return AgentToolNames.symbol(name) ?? "wrench"
        }
    }

    static func list(_ raw: Any?) -> [AgentItem] { ((raw as? [Any]) ?? []).compactMap(AgentItem.init) }
}

struct AgentStatus: Equatable {
    var folder = ""
    var session = ""
    var busy = false
    var model = ""
    var effort = ""
    var models: [String] = []
    var efforts: [String] = []
    var providers: [String: String] = [:]
    var branch: String?
    var parent: String?
    var used = 0
    var limit = 0
    var compacting = false
    var compactAt = 0
    /// Какая доля последнего запроса прочитана из кеша.
    var cacheRate: Double?
    var estimated = false
    var parts: [String: Int] = [:]
    var servers: [String] = []
    var queued: [AgentItem] = []
    var jobs: [AgentJob] = []
    /// Ход, правки которого можно откатить.
    var undoTurn: Int?
    var style: String?
    var styleChosen: String?
    var provider = ""
    /// Лимиты, о которых сообщил последний ответ модели ChatGPT.
    var limits: [AgentLimitRow] = []

    init(_ raw: Any?) {
        let json = ChatConfig.dict(raw)
        func text(_ key: String) -> String { json[key] as? String ?? "" }
        folder = text("folder")
        session = text("session")
        busy = json["busy"] as? Bool ?? false
        model = text("model")
        effort = text("effort")
        models = json["models"] as? [String] ?? []
        efforts = json["efforts"] as? [String] ?? []
        providers = json["providers"] as? [String: String] ?? [:]
        provider = ChatConfig.text(json["provider"]) ?? providers[model] ?? ""
        if provider == "chatgpt" { limits = AgentLimits.plan(ChatConfig.dict(json["chatgpt"])["limits"]) }
        branch = ChatConfig.text(json["branch"])
        parent = ChatConfig.text(json["parentSession"])
        compacting = json["compacting"] as? Bool ?? false
        queued = AgentItem.list(json["queued"])
        jobs = ((json["background"] as? [Any]) ?? []).compactMap(AgentJob.init).filter(\.running)
        undoTurn = AgentText.int(ChatConfig.dict(json["undo"])["turn"])
        style = ChatConfig.text(json["style"])
        styleChosen = ChatConfig.text(json["styleChosen"])
        // Замер, а до первого ответа — оценка постоянной части.
        let usage = ChatConfig.dict(json["contextUsage"])
        let parts = ChatConfig.dict(json["contextParts"])
        func sum(_ values: [String: Any], _ keys: [String]) -> Int { keys.reduce(0) { $0 + (AgentText.int(values[$1]) ?? 0) } }
        let asked = sum(usage, ["input", "cache_read", "cache_write"])
        if asked > 0 { cacheRate = Double(sum(usage, ["cache_read"])) / Double(asked) }
        let measured = AgentText.int(json["context"]) ?? 0
        let spent = sum(usage, ["input", "cache_read", "cache_write", "output"])
        estimated = measured <= 0
        used = measured > 0 ? measured : spent > 0 ? spent : sum(parts, ["system", "tools", "project", "messages"])
        if text("provider") != "claude_code" {
            servers = (json["mcp"] as? [[String: Any]] ?? []).compactMap {
                guard let name = ChatConfig.text($0["name"]) else { return nil }
                let tools = AgentText.int($0["tools"]) ?? 0
                let total = AgentText.int($0["of"]) ?? tools
                let summary = ChatConfig.text($0["error"]) ?? "инструментов \(tools) из \(total)"
                return name + " · " + summary
            }
        }
        self.parts = parts.compactMapValues { AgentText.int($0) }
        compactAt = AgentText.int(json["compactAt"]) ?? 0
        let window = AgentText.int(json["contextWindow"]) ?? 0
        limit = window > 0 ? window : AgentText.int(json["compactAt"]) ?? 0
    }

    var share: Double? { limit > 0 && used > 0 ? min(1, Double(used) / Double(limit)) : nil }

    /// Сессия работает не в обычном стиле харнеса: перед ходом её возвращают в него, как сайт.
    func needsStyle(started: Bool) -> Bool {
        guard let style, !busy else { return false }
        return style != "classic" || (!started && styleChosen == nil)
    }

    /// Модель идёт по ключу API, а не по подписке и не на ПК.
    var byKey: Bool { providers[model] == "claude" }

    /// Модели по источникам, как в меню сайта. Показ и порядок моделей Claude Code — из «Порядка и видимости» (`order`).
    func groups(_ order: ([String]) -> [String] = { $0 }) -> [(source: String, title: String, models: [String])] {
        let all = models.isEmpty ? [model] : models
        guard !providers.isEmpty else { return [("", "", all)] }
        return [("chatgpt", "ChatGPT · подписка"), ("claude_code", "Claude Code · подписка"), ("claude", "Claude API"), ("local", "Локальные")].compactMap { id, title in
            var list = all.filter { (providers[$0] ?? "claude") == id }
            if id == "claude_code" {
                let shown = order(list)
                list = shown.contains(model) || !list.contains(model) ? shown : shown + [model]
            }
            return list.isEmpty ? nil : (id, title, list)
        }
    }
}

/// Команда, оставленная в фоне (сервер разработки).
struct AgentJob: Equatable, Identifiable {
    let id: Int
    let command: String
    let running: Bool

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let id = AgentText.int(json["id"]) else { return nil }
        self.id = id
        command = json["command"] as? String ?? ""
        running = json["running"] as? Bool ?? false
    }
}

/// Действие, которое ждёт разрешения.
struct AgentCard: Equatable, Identifiable {
    let id: String
    let reply: Int
    let index: Int
    let title: String
    let command: String
    let files: [AgentFile]

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let id = json["id"] as? String else { return nil }
        let call = ChatConfig.dict(json["call"])
        self.id = id
        reply = AgentText.int(call["reply"]) ?? 0
        index = AgentText.int(call["index"]) ?? 0
        let lines = json["lines"] as? [String] ?? []
        title = lines.isEmpty ? json["op"] as? String ?? "" : lines.joined(separator: " · ")
        command = ChatConfig.dict(json["command"])["text"] as? String ?? ""
        files = AgentFile.list(json["diff"])
    }
}

/// Вопрос о папке: доверять ли ей и передавать ли AGENTS.md модели.
struct AgentQuestion: Equatable, Identifiable {
    let folder: String
    let trusted: Bool
    let instructions: String?
    /// Что изменилось в AGENTS.md с прошлого раза.
    let files: [AgentFile]
    var id: String { folder }

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let folder = json["folder"] as? String else { return nil }
        self.folder = folder
        trusted = json["trusted"] as? Bool ?? false
        instructions = ChatConfig.text(json["instructions"])
        files = AgentFile.list(json["diff"])
    }
}

/// Сессия вместе с её проектом: удаляют и возвращают сессии любых проектов.
struct AgentSessionRef: Hashable {
    let folder: String
    let session: String

    var json: [String: Any] { ["folder": folder, "session": session] }
}

struct AgentSession: Equatable, Identifiable {
    let id: String
    var title: String
    let changed: Double
    let parent: String?
    var pinned: Bool

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let id = json["name"] as? String else { return nil }
        self.id = id
        title = AgentText.sessionTitle(json["title"] as? String)
        changed = (json["changedMs"] as? NSNumber)?.doubleValue ?? 0
        parent = ChatConfig.text(json["parent"])
        pinned = json["pinned"] as? Bool ?? false
        if json["archived"] as? Bool == true { return nil }
    }
}

struct AgentProject: Equatable, Identifiable {
    let folder: String
    var sessions: [AgentSession]
    var id: String { folder }
    var name: String { AgentText.folderName(folder) }

    /// Проекты без этих сессий.
    static func without(_ gone: [AgentSessionRef], _ projects: [AgentProject]) -> [AgentProject] {
        guard !gone.isEmpty else { return projects }
        return projects.map { project in
            var left = project
            let names = Set(gone.filter { AgentText.sameFolder($0.folder, project.folder) }.map(\.session))
            left.sessions.removeAll { names.contains($0.id) }
            return left
        }
    }

    init?(_ raw: Any?) {
        guard let json = raw as? [String: Any], let folder = json["folder"] as? String else { return nil }
        self.folder = folder
        // Закреплённые впереди, дальше — по времени.
        let all = ((json["sessions"] as? [Any]) ?? []).compactMap(AgentSession.init)
        sessions = all.filter(\.pinned) + all.filter { !$0.pinned }
    }
}

/// Часть ленты: сообщение или подряд идущие шаги под одной строкой.
enum AgentBlock: Equatable, Identifiable {
    case item(AgentItem)
    case steps(String, [AgentItem])

    var id: String {
        switch self {
        case .item(let item): return item.id
        case .steps(let id, _): return "s:" + id
        }
    }

    /// Первая часть сессии в этом блоке.
    var first: String {
        switch self {
        case .item(let item): return item.id
        case .steps(let id, _): return id
        }
    }

    /// Размышления и план скрыты и подряд идущие шаги не разрывают. В подробной ленте размышления видны, а каждый шаг сам по себе.
    static func blocks(_ items: [AgentItem], detailed: Bool = false) -> [AgentBlock] {
        if detailed {
            return items.compactMap { item in
                if item.isCall { return .steps(item.id, [item]) }
                return item.kind == "todos" || (item.kind == "reasoning" && item.text.isEmpty) ? nil : .item(item)
            }
        }
        var result: [AgentBlock] = []
        var run: [AgentItem] = []
        func flush() {
            if let first = run.first { result.append(.steps(first.id, run)) }
            run = []
        }
        for item in items where item.kind != "reasoning" && item.kind != "todos" && !(item.state == "ok" && item.isVisualSkill) {
            if item.isCall { run.append(item) } else {
                flush()
                result.append(.item(item))
            }
        }
        flush()
        return result
    }
}

/// Сколько частей ленты строить — как `FeedBudget` чата: высота оценивается по длине текста, без раскладки.
enum AgentBudget {
    /// Вход в сессию: конец высотой около двух экранов.
    static let opening = 1500.0
    /// Порция ранних частей у верха ленты.
    static let portion = 1200.0

    /// Сколько вывода и строк правки показывает шаг, раскрытый подробной лентой, а не рукой.
    static let glanceText = 1500
    static let glanceRows = 30

    /// Примерная высота части вместе с промежутком под ней.
    static func height(_ block: AgentBlock, detailed: Bool = false) -> Double {
        switch block {
        case .steps(_, let steps):
            let closed = 56 + (steps.contains { !$0.pictures.isEmpty } ? 140.0 : 0)
            guard detailed else { return closed }
            return steps.reduce(closed) { total, step in
                let lines = min(step.output.suffix(glanceText).reduce(1) { $1.isNewline ? $0 + 1 : $0 }, 60)
                let rows = step.files.reduce(0) { $0 + min($1.rows.count, glanceRows) }
                return total + Double(lines + rows) * 16
            }
        case .item(let item):
            let text = Double(item.text.utf8.count), media = item.pictures.isEmpty ? 0.0 : 200
            switch item.kind {
            case "user": return 78 + text * 0.25 + media + Double(item.attachments.count) * 50
            case "text": return 58 + text * 0.33 + media
            case "end": return 70 + Double(item.files.count) * 45
            case "question": return 120 + Double(item.questions.count) * 180
            case "findings": return Double(item.findings.count) * 90
            case "reasoning": return 56 + text * 0.3
            default: return 62
            }
        }
    }

    /// Сколько частей перед `end` набирают высоту `budget` (не меньше `least` и не больше `most`).
    static func count(_ blocks: [AgentBlock], before end: Int, budget: Double, least: Int, most: Int, detailed: Bool = false) -> Int {
        var total = 0.0, taken = 0
        while taken < min(end, most), taken < least || total < budget {
            taken += 1
            total += height(blocks[end - taken], detailed: detailed)
        }
        return taken
    }

    /// Сколько первых частей не строить при входе.
    static func openingSkip(_ blocks: [AgentBlock], detailed: Bool = false) -> Int {
        blocks.count - count(blocks, before: blocks.count, budget: opening, least: 3, most: 60, detailed: detailed)
    }
}

struct AgentCompaction: Equatable {
    var before: Int?
    var after: Int?
    var auto = false
}

/// Сессия, собранная из обновлений: снимок заменяет всё, дальше элементы добавляются или заменяются целиком.
struct AgentFeed {
    static let outputKept = 20_000
    private static let modelKinds: Set<String> = ["text", "reasoning", "call", "summary", "end", "todos"]

    /// Строка о запросе, отправленном заново (`r<ход>`): ответ, который писался, начинается сначала.
    private static func startedOver(_ item: AgentItem) -> Bool {
        item.kind == "note" && item.id.first == "r" && item.id.count > 1 && item.id.dropFirst().allSatisfy { ("0"..."9").contains($0) }
    }

    private(set) var items: [AgentItem] = []
    private(set) var status: AgentStatus?
    private(set) var card: AgentCard?
    private(set) var outputs: [String: String] = [:]
    private(set) var live = ""
    private(set) var liveAt = Date.distantPast
    private(set) var thinking = false
    /// Размышления идущего запроса.
    private(set) var reasoning = ""
    private var reasoningRequest: Int?
    /// Подробная лента: размышления и каждый шаг по отдельности.
    var detailed = false
    private(set) var error: String?
    private(set) var running: [String] = []
    /// Когда начался идущий ход: сервер говорит, сколько он уже длится.
    private(set) var began: Date?
    /// Скорость ответа, токенов в секунду. Отдельно от `status`: она приходит несколько раз в секунду.
    private(set) var speed: Double?
    /// Последнее обновление начало ответ сначала: прежние слова на экране уже не дописываются.
    private(set) var restarted = false
    /// Замеры контекста из журнала.
    private(set) var samples: [AgentSample] = []
    private var places: [String: Int] = [:]
    /// Первая часть, изменённая после прошлой сборки ленты (`tail`).
    private var touched: Int?

    init() {}

    /// Пустая страница сессии, которую ещё не прислали. Модель и список идущих сессий остаются прежними до её снимка.
    init(waiting session: String, in folder: String, after previous: AgentFeed) {
        var status = previous.status ?? AgentStatus(nil)
        (status.session, status.folder) = (session, folder)
        (status.branch, status.parent, status.used, status.parts) = (nil, nil, 0, [:])
        self.status = status
        running = previous.running
        rest()
    }

    /// В копии ничего не идёт: ход, вопрос и очередь покажет только живая связь.
    mutating func rest() {
        status?.busy = false
        status?.compacting = false
        status?.queued = []
        status?.jobs = []
        status?.undoTurn = nil
        began = nil
        card = nil
        outputs = [:]
        live = ""
        thinking = false
        reasoning = ""
        reasoningRequest = nil
        error = nil
        restarted = false
        speed = nil
    }

    /// `parsed` — части обновления `items`, уже разобранные в стороне.
    mutating func apply(_ update: [String: Any], parsed: [AgentItem]? = nil, now: Date = Date()) {
        let kind = update["type"] as? String
        if kind == "live" || kind == "thinking", let rate = update["tokensPerSecond"] as? NSNumber {
            speed = rate.doubleValue
            // Скорость локальной модели приходит событием без слов: новым словом она не считается.
            if (update["text"] as? String ?? "").isEmpty { return }
        }
        if kind == "snapshot" || kind == "status" { speed = (ChatConfig.dict(update["status"])["tokensPerSecond"] as? NSNumber)?.doubleValue }
        if kind == "snapshot" || kind == "status" {
            let state = ChatConfig.dict(update["status"])
            began = state["busy"] as? Bool == true ? AgentText.int(state["busyMs"]).map { now.addingTimeInterval(-Double($0) / 1000) } : nil
        }
        restarted = false
        switch kind {
        case "snapshot":
            items = []
            places = [:]
            put(AgentItem.list(update["items"]))
            samples = Self.samples(update["contextSamples"])
            status = AgentStatus(update["status"])
            card = AgentCard(update["card"])
            outputs = update["outputs"] as? [String: String] ?? [:]
            live = update["live"] as? String ?? ""
            liveAt = now
            thinking = update["thinking"] as? Bool ?? false
            let thought = ChatConfig.dict(update["reasoning"])
            reasoning = AgentText.native(thought["text"])
            reasoningRequest = AgentText.int(thought["request"])
            error = ChatConfig.text(update["error"])
            running = update["runningSessions"] as? [String] ?? running
        case "items":
            let list = parsed ?? AgentItem.list(update["items"])
            put(list)
            samples += Self.samples(update["contextSamples"])
            for item in list where item.isCall && !["run", "wait", "ask"].contains(item.state) { outputs[item.id] = nil }
            restarted = list.contains(where: Self.startedOver)
            // Ответ, который писался, пришёл целиком или запрошен заново.
            if restarted || list.contains(where: { Self.modelKinds.contains($0.kind) }) {
                live = ""
                thinking = false
                reasoning = ""
                reasoningRequest = nil
            }
        case "card": card = AgentCard(update["card"])
        case "live":
            live += update["text"] as? String ?? ""
            liveAt = now
            thinking = false
        case "thinking":
            thinking = true
            guard let request = AgentText.int(update["request"]), let text = update["text"] as? String, !text.isEmpty else { return }
            if reasoningRequest != request { reasoning = "" }
            reasoningRequest = request
            reasoning += text
            if reasoning.utf8.count > Self.outputKept * 3 { reasoning = String(reasoning.suffix(Self.outputKept)) }
        case "output":
            guard let id = update["id"] as? String, let text = update["text"] as? String else { return }
            outputs[id, default: ""] += text
            // Обрезка обходит весь текст, поэтому она не на каждый кусок.
            if let long = outputs[id], long.utf8.count > Self.outputKept * 3 { outputs[id] = String(long.suffix(Self.outputKept)) }
        case "status": status = AgentStatus(update["status"])
        case "error": error = update["text"] as? String
        case "runningSessions": running = update["sessions"] as? [String] ?? []
        default: break
        }
    }

    private mutating func put(_ list: [AgentItem]) {
        for item in list {
            let place = places[item.id] ?? items.count
            if place < items.count { items[place] = item } else {
                places[item.id] = place
                items.append(item)
            }
            touched = min(touched ?? place, place)
        }
    }

    /// Конец ленты после новых частей: блоки `shown` до `keep` прежние. Сборка и сравнение всей длинной сессии на каждый
    /// шаг занимали миллисекунды главного потока. `nil` — с прошлой сборки ничего не менялось.
    mutating func tail(after shown: [AgentBlock]) -> (keep: Int, blocks: [AgentBlock])? {
        guard var start = touched else { return nil }
        touched = nil
        // Подряд идущие шаги и скрытое между ними — один блок: отходим к его началу.
        while start > 0, ["call", "reasoning", "todos"].contains(items[start - 1].kind) { start -= 1 }
        var keep = shown.count
        while keep > 0, let place = places[shown[keep - 1].first], place >= start { keep -= 1 }
        return (keep, AgentBlock.blocks(Array(items[start...]), detailed: detailed))
    }

    /// Вся лента целиком.
    mutating func whole() -> [AgentBlock] {
        touched = nil
        return AgentBlock.blocks(items, detailed: detailed)
    }

    private static func samples(_ raw: Any?) -> [AgentSample] {
        ((raw as? [[String: Any]]) ?? []).compactMap { item in
            guard let offset = AgentText.int(item["offset"]), let total = AgentText.int(item["total"]) else { return nil }
            return AgentSample(offset: offset, total: total, cached: AgentText.int(item["cached"]))
        }
    }

    /// Итог сжатия (`compactionAt` сайта): размер до него и после, и само ли оно началось. «После» известно со следующего ответа.
    func compaction(_ id: String) -> AgentCompaction {
        guard let place = places[id], items.indices.contains(place) else { return AgentCompaction() }
        let next = items[(place + 1)...].firstIndex { $0.kind == "summary" }
        // `/compact` — свой ход: перед ним прошлый уже закончен. Автосжатие случается посреди хода.
        let previous = items[..<place].last { $0.kind != "note" && $0.kind != "findings" }
        return AgentCompaction(before: samples.last { $0.offset <= place }?.total,
                               after: samples.first { sample in sample.offset > place && next.map { sample.offset <= $0 } ?? true }?.total,
                               auto: previous.map { $0.kind != "end" && $0.kind != "summary" } ?? false)
    }

    /// Человек или модель уже что-то сказали.
    var started: Bool {
        items.contains { $0.kind != "note" || $0.bad } || status?.busy == true || card != nil || !live.isEmpty
    }

    /// Вызов текущего хода, который идёт; ждущий решения — важнее.
    var activeCall: AgentItem? {
        var best: AgentItem?
        let order = ["ask", "review", "run", "wait"]
        for item in items.reversed() {
            if item.kind == "end" || item.kind == "user" { break }
            guard item.isCall, let rank = order.firstIndex(of: item.state) else { continue }
            if best.flatMap({ order.firstIndex(of: $0.state) }).map({ rank < $0 }) ?? true { best = item }
        }
        return best
    }

    /// «31,5 ток/с» — только у модели на ПК.
    var speedWords: String? {
        guard let speed, speed.isFinite, speed > 0, status?.provider == "local" else { return nil }
        let tenths = Int((speed * 10).rounded())
        return "\(tenths / 10)" + (tenths % 10 > 0 ? ",\(tenths % 10)" : "") + " ток/с"
    }

    var question: AgentItem? {
        for item in items.reversed() {
            if item.kind == "end" || item.kind == "user" { return nil }
            if item.kind == "question" { return item.state == "run" ? item : nil }
        }
        return nil
    }

    /// Чем агент занят сейчас (`agentPhase`); `nil` — ничем или ждёт человека.
    func phase(_ now: Date = Date()) -> String? {
        guard status?.busy == true, card == nil, question == nil else { return nil }
        // Доводы инструмента идут дольше последнего видимого слова.
        if !live.isEmpty, !thinking { return now.timeIntervalSince(liveAt) >= 2 ? "Работает" : "Пишет ответ" }
        if status?.compacting == true { return "Сжимает контекст" }
        if thinking { return "Думает" }
        guard let call = activeCall else { return "Работает" }
        if call.state == "review" { return "Проверяет действие" }
        if call.state == "wait" { return "Ожидает запуска" }
        return AgentText.phases[call.name] ?? AgentToolNames.phase(call.name) ?? "Выполняет шаг"
    }

    /// Ответ хода, который кончается этим элементом.
    static func answer(_ items: [AgentItem], before end: String) -> String {
        guard let place = items.firstIndex(where: { $0.id == end }) else { return "" }
        var words: [String] = []
        for item in items[..<place].reversed() {
            if ["user", "end", "summary"].contains(item.kind) { break }
            if item.kind == "text", !item.text.isEmpty { words.insert(item.text, at: 0) }
        }
        return words.joined(separator: "\n\n")
    }

    /// Почему правки хода не откатились: файлы, изменённые после него.
    static func foreign(_ items: [AgentItem], after end: String) -> String? {
        guard let place = items.firstIndex(where: { $0.id == end }) else { return nil }
        for item in items[(place + 1)...].reversed() where item.kind == "note" && item.bad && item.text.hasPrefix("Правки") {
            guard let mark = item.text.range(of: "после хода изменены: ") else { continue }
            let files = item.text[mark.upperBound...]
            return String(files.hasSuffix(".") ? files.dropLast() : files)
        }
        return nil
    }

    var lastAnswer: String {
        for item in items.reversed() where item.kind == "end" {
            let text = Self.answer(items, before: item.id)
            if !text.isEmpty { return text }
        }
        return ""
    }
}

/// Слова «Агента»: названия, счёт и подписи.
enum AgentText {
    static let edits: Set<String> = ["edit_file", "write_file", "delete_file", "move_file", "take_files", "apply_patch"]
    static let tools = ["browser": "Браузер", "read_file": "Чтение", "write_file": "Запись", "edit_file": "Правка", "apply_patch": "Правка",
                        "run_command": "Команда", "list_files": "Папка", "search": "Поиск", "delete_file": "Удаление", "move_file": "Перенос",
                        "web_search": "Поиск в сети", "web_fetch": "Страница", "command_output": "Вывод", "stop_command": "Остановка",
                        "screenshot": "Снимок экрана", "computer": "Окно", "task": "Подагент", "task_work": "Подагент",
                        "make_image": "Картинка"]
    static let phases = ["run_command": "Выполняет команду", "command_output": "Выполняет команду", "stop_command": "Останавливает команду",
                         "read_file": "Читает файл", "list_files": "Смотрит папку", "search": "Ищет в проекте", "web_search": "Ищет в интернете",
                         "edit_file": "Вносит правки", "write_file": "Вносит правки", "apply_patch": "Вносит правки", "take_files": "Вносит правки",
                         "delete_file": "Удаляет файл", "move_file": "Переносит файл", "web_fetch": "Читает страницу",
                         "browser": "Работает в браузере", "task": "Запустил подагента", "task_work": "Запустил подагента",
                         "make_image": "Рисует картинку", "screenshot": "Делает снимок", "computer": "Работает с окном"]
    static let efforts = ["low": "Низкий", "medium": "Средний", "high": "Высокий", "xhigh": "Сверхвысокий", "max": "Максимальный", "ultra": "Ультра"]

    static func int(_ raw: Any?) -> Int? { (raw as? NSNumber)?.intValue }

    /// Русская строка из JSON — обёртка NSString: каждое сравнение и обход шли бы медленным путём.
    static func native(_ raw: Any?) -> String {
        var text = raw as? String ?? ""
        text.makeContiguousUTF8()
        return text
    }

    /// «11 с», «2 мин 05 с» — как `clock` сайта.
    static func clock(_ seconds: TimeInterval) -> String {
        let all = max(0, Int(seconds)), rest = all % 60
        return all < 60 ? "\(all) с" : "\(all / 60) мин \(rest < 10 ? "0" : "")\(rest) с"
    }

    static func fileName(_ path: String) -> String {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    static func folderName(_ folder: String) -> String { fileName(folder) }

    /// Одна папка, записанная по-разному: в Windows регистр и вид черты не важны.
    static func sameFolder(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
        func plain(_ text: String) -> String {
            var text = text.replacingOccurrences(of: "/", with: "\\").lowercased()
            while text.hasSuffix("\\") { text.removeLast() }
            return text
        }
        return plain(a) == plain(b)
    }

    /// Вложенная папка: у диска `C:\` черта уже есть.
    static func inside(_ path: String, _ name: String) -> String { path.hasSuffix("\\") ? path + name : path + "\\" + name }

    static func sessionTitle(_ title: String?) -> String {
        guard let title, let first = title.first else { return "Новая сессия" }
        return ("а"..."я").contains(String(first)) || first == "ё" ? first.uppercased() + title.dropFirst() : title
    }

    static func forkTitle(_ title: String?) -> String {
        var bare = title ?? ""
        while bare.hasPrefix("Ветка · ") { bare = String(bare.dropFirst(8)) }
        return bare.isEmpty || bare == "Новая сессия" ? "" : "Ветка · " + bare
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let ten = n % 10, hundred = n % 100
        if ten == 1, hundred != 11 { return one }
        return (2...4).contains(ten) && !(12...14).contains(hundred) ? few : many
    }

    static func sessions(_ n: Int) -> String { "\(n) \(plural(n, "сессия", "сессии", "сессий"))" }

    /// `claude-opus-5-5` → `Opus 5.5`, `gpt-6.1-sol` → `GPT-6.1 Sol`; прочие имена не меняются.
    static func modelName(_ id: String) -> String {
        if id.hasPrefix("claude-code/") { return modelName(String(id.dropFirst(12))) }
        let parts = id.split(separator: "-").map(String.init)
        if parts.first == "gpt", parts.count > 1, parts[1].first?.isNumber == true {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        if parts.first == "claude", (3...4).contains(parts.count), parts.dropFirst(2).allSatisfy({ Int($0) != nil }) {
            return parts[1].capitalized + " " + parts.dropFirst(2).joined(separator: ".")
        }
        return id
    }

    /// Конец длинного вывода: весь он повесил бы раскладку.
    static func tail(_ text: String, limit: Int = 6000) -> String { text.count > limit ? "…\n" + text.suffix(limit) : text }

    static func helperSteps(_ text: String) -> String {
        let failed = " — не вышло"
        var steps = [String]()
        var last = [String: [Int]]()
        for line in text.split(separator: "\n").map(String.init) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if line.hasSuffix(failed), let i = last[String(line.dropLast(failed.count))]?.popLast() {
                steps[i] = line
            } else {
                last[line, default: []].append(steps.count)
                steps.append(line)
            }
        }
        var runs = [(line: String, times: Int)]()
        for step in steps {
            if runs.last?.line == step {
                let i = runs.count - 1
                runs[i].times += 1
            } else { runs.append((step, 1)) }
        }
        return runs.map { $0.times > 1 ? "\($0.line) ×\($0.times)" : $0.line }.joined(separator: "\n")
    }

    /// Идёт с конца: вывод команды — до сотни килобайт, а нужны из него последние строки, двенадцать раз в секунду.
    static func lastLines(_ text: String, _ count: Int) -> String {
        let bytes = text.utf8
        var end = bytes.endIndex
        while end > bytes.startIndex, [10, 13].contains(bytes[bytes.index(before: end)]) { end = bytes.index(before: end) }
        var start = end, left = count
        while start > bytes.startIndex {
            let before = bytes.index(before: start)
            if bytes[before] == 10 {
                left -= 1
                if left == 0 { break }
            }
            start = before
        }
        return String(text[start..<end])
    }

    /// Первая строка команды.
    static func shortCommand(_ command: String) -> String {
        let lines = command.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return command }
        return lines.count > 1 ? first + " …" : first
    }

    /// Сообщения-команды сайта («План», «Проверка») несут в конце пояснение для модели: человеку его не показывают.
    static func userWords(_ text: String) -> String {
        for kind in ["План", "Команда", "Память", "Проверка", "Безопасность", "Инструкции"] {
            if text.hasPrefix("[\(kind)] ") { return kind }
            if let mark = text.range(of: "\n\n[\(kind)] ", options: .backwards) { return String(text[..<mark.lowerBound]) }
        }
        return text
    }

    /// Итог подряд идущих шагов: «a.txt · 2 команды · 1 поиск».
    static func summary(_ steps: [AgentItem]) -> String {
        var edited: Set<String> = [], read: Set<String> = []
        var commands = 0, searches = 0, folders = 0, pages = 0, other = 0
        for item in steps where item.failure == nil && !item.running {
            item.files.forEach { edited.insert($0.path.replacingOccurrences(of: "\\", with: "/")) }
            switch item.name {
            case let name where edits.contains(name):
                if item.files.isEmpty { edited.insert((item.moved.last ?? item.target).replacingOccurrences(of: "\\", with: "/")) }
            case "run_command": commands += 1
            case "read_file": read.insert(item.target.replacingOccurrences(of: "\\", with: "/"))
            case "search", "web_search": searches += 1
            case "list_files": folders += 1
            case "browser", "web_fetch": pages += 1
            default: other += 1
            }
        }
        func files(_ paths: Set<String>) -> String {
            paths.count == 1 ? fileName(paths.first ?? "") : "\(paths.count) \(plural(paths.count, "файл", "файла", "файлов"))"
        }
        var parts: [String] = []
        if !edited.isEmpty { parts.append(files(edited)) }
        if commands > 0 { parts.append("\(commands) \(plural(commands, "команда", "команды", "команд"))") }
        // Прочитанное перед правкой уже названо среди изменённого.
        read.subtract(edited)
        if !read.isEmpty { parts.append("чтение: " + files(read)) }
        if searches > 0 { parts.append("\(searches) \(plural(searches, "поиск", "поиска", "поисков"))") }
        if folders > 0 { parts.append("\(folders) \(plural(folders, "папка", "папки", "папок"))") }
        if pages > 0 { parts.append("браузер") }
        if other > 0 { parts.append("\(other) \(plural(other, "действие", "действия", "действий"))") }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() == text.prefix(1) || edited.isEmpty ? text.prefix(1).uppercased() + text.dropFirst() : text
    }

    /// Ответ человека на вопросы модели одной строкой на каждый.
    static func answers(_ item: AgentItem) -> [String] {
        var parts: [String] = []
        for line in item.answer.split(separator: "\n") {
            if line.hasPrefix("Вопрос: ") { parts.append(""); continue }
            var said = String(line)
            if said.hasPrefix("Человек выбрал: ") {
                said = said.dropFirst(16).replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
                if said.hasSuffix(".") { said.removeLast() }
            } else if said.hasPrefix("Человек ответил: ") { said = String(said.dropFirst(17)) }
            if parts.isEmpty { parts.append("") }
            parts[parts.count - 1] += (parts[parts.count - 1].isEmpty ? "" : " — ") + said
        }
        return parts
    }
}
