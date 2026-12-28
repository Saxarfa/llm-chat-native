import Foundation

/// Чат с моделью телефона, сохранённый на самом телефоне (этап 8.2): так он открывается
/// и продолжается без связи с ПК, а при связи уходит туда снимком (`PUT /api/chats/{id}`).
struct LocalChat {
    var id: String
    var title: String
    var model: String
    /// Сообщения в том виде, как их хранит сервер.
    var messages: [[String: Any]]
    var overrides: [String: Any]
    var created: Double
    /// `updatedAt` чата на ПК; 0 — ПК этот чат ещё не видел.
    var serverUpdatedAt: Double
    /// Последнее изменение на телефоне — для порядка в списке.
    var changed: Double
    /// Есть изменения, которых нет на ПК.
    var dirty: Bool
    var pinned = false
    /// Выжимка начала переписки: только на телефоне, на ПК не уходит.
    var digest: PhoneSummary?
    /// Сжимать переписку самой.
    var autoCompact = true

    /// Ветки, сделанные на телефоне без ПК: полные снимки в том же виде, что у сервера. Пусто — веток нет.
    var branches: [[String: Any]] = []
    var branch = "main"
    /// Поиск или базы знаний сессии поменяли без связи: на ПК это ещё не ушло.
    var overridesDirty = false
    /// Отпечаток переписки (`PhoneHistory.stamp`), какой её последний раз видел ПК, и какой её туда последний раз отправляли:
    /// по ним понятно, менял ли её там кто-то ещё.
    var synced: String?
    var sent: String?
    /// Прошлые отправки, на которые ПК не ответил: дойти могла любая из них.
    var unconfirmed: [String] = []
    /// Открытая на ПК ветка.
    var serverBranch: String?
    /// Название и модель, какие у сессии на ПК: отличаются от здешних — их меняли на телефоне, и только тогда здешние главнее.
    var serverTitle: String?
    var serverModel: String?

    /// Сессия «Инкогнито» модели телефона: только в памяти приложения.
    var isTemporary: Bool { id.hasPrefix(PhoneService.incognito) }

    var tree: PhoneHistory.Tree {
        get { PhoneHistory.Tree(branches: branches, active: branch) }
        set {
            branches = newValue.branches
            branch = newValue.active
        }
    }

    var summary: ChatSummary {
        ChatSummary(id: id, title: title, pinned: pinned, updatedAt: max(changed, serverUpdatedAt), modelID: model)
    }

    var json: [String: Any] {
        var json: [String: Any] = ["id": id, "title": title, "model": model, "messages": messages, "overrides": overrides,
                                   "created": created, "serverUpdatedAt": serverUpdatedAt, "changed": changed, "dirty": dirty,
                                   "pinned": pinned, "autoCompact": autoCompact]
        if let digest, let data = try? JSONEncoder().encode(digest) {
            json["digest"] = try? JSONSerialization.jsonObject(with: data)
        }
        if !branches.isEmpty {
            json["branches"] = branches
            json["branch"] = branch
        }
        if overridesDirty { json["overridesDirty"] = true }
        if let synced { json["synced"] = synced }
        if let sent { json["sent"] = sent }
        if !unconfirmed.isEmpty { json["unconfirmed"] = unconfirmed }
        if let serverBranch { json["serverBranch"] = serverBranch }
        if let serverTitle { json["serverTitle"] = serverTitle }
        if let serverModel { json["serverModel"] = serverModel }
        return json
    }

    init(id: String, title: String, model: String, messages: [[String: Any]], overrides: [String: Any],
         created: Double, serverUpdatedAt: Double, changed: Double, dirty: Bool, pinned: Bool = false,
         digest: PhoneSummary? = nil, autoCompact: Bool = true, tree: PhoneHistory.Tree? = nil,
         overridesDirty: Bool = false, synced: String? = nil, sent: String? = nil, unconfirmed: [String] = [],
         serverBranch: String? = nil, serverTitle: String? = nil, serverModel: String? = nil) {
        self.id = id
        self.title = title
        self.model = model
        self.messages = messages
        self.overrides = overrides
        self.created = created
        self.serverUpdatedAt = serverUpdatedAt
        self.changed = changed
        self.dirty = dirty
        self.pinned = pinned
        self.digest = digest
        self.autoCompact = autoCompact
        branches = tree?.branches ?? []
        branch = tree?.active ?? "main"
        self.overridesDirty = overridesDirty
        self.synced = synced
        self.sent = sent
        self.unconfirmed = unconfirmed
        self.serverBranch = serverBranch
        self.serverTitle = serverTitle
        self.serverModel = serverModel
    }

    /// Сейчас уйдёт эта переписка. Прошлая, оставшаяся без ответа, не забывается: ПК мог её записать, и тогда
    /// узнать в ней свою можно только по отпечатку.
    mutating func willSend(_ stamp: String) {
        if let sent, sent != stamp, !unconfirmed.contains(sent) { unconfirmed = (unconfirmed + [sent]).suffix(40) }
        sent = stamp
    }

    /// Пустую сессию ПК называет «Новый чат», приложение — «Новая сессия»: это одно и то же название.
    static func shown(_ title: String) -> String { title == "Новый чат" ? "Новая сессия" : title }

    /// Название для ПК. Не меняли здесь — то самое, что он прислал: иначе ПК счёл бы его заданным вручную.
    var titleForServer: String {
        guard let serverTitle, Self.shown(serverTitle) == Self.shown(title) else { return title }
        return serverTitle
    }

    /// ПК прислал своё название и модель. Что меняли на телефоне, остаётся, остальное — как на ПК.
    /// У копий из прежних версий не видно, кто менял: главнее ПК.
    mutating func meetServer(title fresh: String?, model freshModel: String?) {
        if let fresh, !fresh.isEmpty {
            if serverTitle == nil || Self.shown(serverTitle ?? "") == Self.shown(title) { title = Self.shown(fresh) }
            // Список сессий присылает уже показанное название — настоящее, если оно известно, остаётся.
            if serverTitle == nil || Self.shown(serverTitle ?? "") != Self.shown(fresh) { serverTitle = fresh }
        }
        if let freshModel, !freshModel.isEmpty {
            if serverModel == nil || serverModel == model { model = freshModel }
            serverModel = freshModel
        }
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        title = (json["title"] as? String) ?? "Новая сессия"
        model = (json["model"] as? String) ?? ""
        messages = (json["messages"] as? [[String: Any]]) ?? []
        overrides = (json["overrides"] as? [String: Any]) ?? [:]
        created = (json["created"] as? NSNumber)?.doubleValue ?? 0
        serverUpdatedAt = (json["serverUpdatedAt"] as? NSNumber)?.doubleValue ?? 0
        changed = (json["changed"] as? NSNumber)?.doubleValue ?? 0
        dirty = (json["dirty"] as? Bool) ?? false
        pinned = (json["pinned"] as? Bool) ?? false
        autoCompact = (json["autoCompact"] as? Bool) ?? true
        digest = (json["digest"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode(PhoneSummary.self, from: $0) }
        branches = (json["branches"] as? [[String: Any]]) ?? []
        branch = (json["branch"] as? String) ?? "main"
        overridesDirty = (json["overridesDirty"] as? Bool) ?? false
        synced = json["synced"] as? String
        sent = json["sent"] as? String
        unconfirmed = (json["unconfirmed"] as? [String]) ?? []
        serverBranch = json["serverBranch"] as? String
        serverTitle = json["serverTitle"] as? String
        serverModel = json["serverModel"] as? String
    }
}

/// Что просили запомнить или забыть без связи с ПК: уйдёт туда, когда она появится.
enum PendingFact: Equatable {
    case add(String)
    case remove(String, Int)

    var json: [String: Any] {
        switch self {
        case .add(let text): return ["add": text]
        case .remove(let id, let version): return ["remove": id, "version": version]
        }
    }

    init?(json: [String: Any]) {
        if let text = json["add"] as? String {
            self = .add(text)
        } else if let id = json["remove"] as? String {
            self = .remove(id, (json["version"] as? NSNumber)?.intValue ?? 1)
        } else {
            return nil
        }
    }
}

/// Где лежат ключи доступа из настроек ПК: в связке ключей, а не в файле снимка, который попадает в резервную копию телефона.
struct SecretBox {
    var get: (String) -> String?
    var set: (String?, String) -> Void

    static let keychain = SecretBox(get: { Keychain.get("settings." + $0) }, set: { Keychain.set($0, for: "settings." + $1) })
}

/// Диск хранилища: запись и удаление идут по порядку в своей очереди, главный поток их не ждёт — сессия с фото собирается в JSON
/// десятки миллисекунд. Очередь одна на все хранилища: открытая заново папка читается после того, что в неё ещё дописывалось.
final class PhoneDisk: @unchecked Sendable {
    static let shared = PhoneDisk()

    private let queue = DispatchQueue(label: "llmchat.phone-store", qos: .userInitiated)
    private let lock = NSLock()
    /// Номер последней правки каждого файла: пока запись ждала очереди, могла прийти новая — тогда пишется только она.
    private var turns: [URL: Int] = [:]

    private func next(_ url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let turn = (turns[url] ?? 0) + 1
        turns[url] = turn
        return turn
    }

    private func isLast(_ turn: Int, _ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return turns[url] == turn
    }

    /// Прежний файл `old` уходит только после удачной записи нового.
    func write(_ url: URL, replacing old: URL? = nil, _ make: @escaping () -> [String: Any]) {
        let turn = next(url)
        queue.async {
            guard self.isLast(turn, url), let data = try? JSONSerialization.data(withJSONObject: make()) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
            if let old { try? FileManager.default.removeItem(at: old) }
        }
    }

    func remove(_ urls: [URL]) {
        for url in urls { _ = next(url) }
        queue.async { for url in urls { try? FileManager.default.removeItem(at: url) } }
    }

    /// Папка уходит сразу: выход из аккаунта не оставляет за собой ничего, даже если приложение тут же закроют.
    func wipe(_ folder: URL) {
        lock.lock()
        for url in turns.keys where url.path.hasPrefix(folder.path + "/") { turns[url, default: 0] += 1 }
        lock.unlock()
        queue.sync { try? FileManager.default.removeItem(at: folder) }
    }

    /// Дождаться записанного.
    func flush() { queue.sync {} }

    func settled() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { done.resume() } }
    }
}

/// Сессии с диска. Читаются и разбираются в стороне, по файлу на ядро, пока строится первый экран: с фото их десятки мегабайт.
private final class SavedChats: @unchecked Sendable {
    private let group = DispatchGroup()
    private var chats: [String: LocalChat] = [:]
    private var legacy: [String: URL] = [:]

    init(_ folder: URL?) {
        guard let folder else { return }
        DispatchQueue.global(qos: .userInteractive).async(group: group) { self.read(folder) }
    }

    /// Прочитанное; ещё не всё — ждёт. Отдаётся один раз: оставшаяся тут копия держала бы в памяти прежние переписки с фото.
    func take() -> (chats: [String: LocalChat], legacy: [String: URL]) {
        group.wait()
        defer {
            chats = [:]
            legacy = [:]
        }
        return (chats, legacy)
    }

    private func read(_ folder: URL) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }
        var found = [LocalChat?](repeating: nil, count: names.count)
        found.withUnsafeMutableBufferPointer { buffer in
            let places = buffer
            DispatchQueue.concurrentPerform(iterations: names.count) { index in
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(names[index])),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                places[index] = LocalChat(json: json)
            }
        }
        for (name, chat) in zip(names, found) {
            guard let chat, !chat.isTemporary else { continue }
            if name != PhoneStore.fileName(chat.id) {
                guard !name.hasPrefix("~") else { continue }
                legacy[chat.id] = folder.appendingPathComponent(name)
                // После прерванного переноса на диске могут остаться обе записи.
                if chats[chat.id] != nil { continue }
            }
            chats[chat.id] = chat
        }
    }
}

/// Хранилище чатов телефона и снимка входа: папка `Application Support/PhoneChats`,
/// по файлу на чат плюс `session.json` (пользователь и настройки аккаунта для запуска без ПК).
@MainActor
final class PhoneStore {
    private(set) lazy var chats: [String: LocalChat] = takeSaved()
    /// Копия памяти аккаунта: модель телефона знает факты и без ПК.
    private(set) var memory = MemorySnapshot()
    private(set) var pendingFacts: [PendingFact] = []
    private let folder: URL?
    private let secrets: SecretBox
    private var serverScope: String?
    private let saved: SavedChats
    /// Снимок входа, каким он уйдёт на диск, и ключи, какими они лежат в связке.
    private var session: Session?
    private var keys: [String: String?] = [:]
    /// Когда ПК последний раз спрашивали, на месте ли он, и что вышло (`AppModel.liveComputer`).
    var computerSeen: (date: Date, alive: Bool)?

    /// На первом ПК оставляем прежние пути черновиков и кеша. У нового ПК даже длинный адрес
    /// с общим именем узла и другим путём занимает ровно один короткий компонент пути.
    func accountFolder(_ legacy: String, userID: Int) -> String {
        if let serverScope { return "site-\(serverScope)-\(userID)" }
        return legacy.utf8.count <= 255 ? legacy : "site-" + PhoneContext.sha(legacy)
    }

    /// Выгрузка движка сохраняет память диалога даже при смене ПК.
    /// Метки служебных запросов и инкогнито должны остаться видны PhoneService.keeps.
    func engineSession(_ id: String) -> String {
        guard PhoneService.keeps(id) else { return id }
        if let serverScope { return "pc:\(serverScope):\(id)" }
        return id.hasPrefix("pc:") ? "pc::" + id : id
    }

    /// До разделения по ПК папка и записи связки были одни. Закрепляем их за сохранённым
    /// адресом ровно один раз. У каждого следующего адреса своя папка рядом с первой.
    static func open(server: URL, previous: URL?, root: URL = defaultFolder,
                     defaults: UserDefaults = .standard, secrets: SecretBox = .keychain) -> PhoneStore {
        let key = "phone_chats_original_server"
        if defaults.string(forKey: key) == nil {
            defaults.set(previous.map { PhoneContext.sha($0.absoluteString) } ?? "", forKey: key)
        }
        let scope = PhoneContext.sha(server.absoluteString)
        if defaults.string(forKey: key) == scope {
            return PhoneStore(folder: root, secrets: secrets)
        }
        let folder = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-" + scope, isDirectory: true)
        let scoped = SecretBox(get: { secrets.get(scope + "." + $0) },
                               set: { secrets.set($0, scope + "." + $1) })
        let store = PhoneStore(folder: folder, secrets: scoped)
        store.serverScope = scope
        return store
    }

    /// `folder == nil` — только в памяти (режим снимков и модульные тесты).
    init(folder: URL? = PhoneStore.defaultFolder, secrets: SecretBox = .keychain) {
        self.folder = folder
        self.secrets = secrets
        PhoneDisk.shared.flush()
        saved = SavedChats(folder?.appendingPathComponent("chats", isDirectory: true))
        loadMemory()
    }

    nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhoneChats", isDirectory: true)
    }

    /// Сессии пишутся на диск.
    var saves: Bool { folder != nil }
    private var chatsFolder: URL? { folder?.appendingPathComponent("chats", isDirectory: true) }
    private var legacyFiles: [String: URL] = [:]

    private func takeSaved() -> [String: LocalChat] {
        let found = saved.take()
        legacyFiles = found.legacy
        return found.chats
    }

    /// Чаты для шторки — новые сверху.
    var summaries: [ChatSummary] {
        chats.values.filter { !$0.isTemporary }.map(\.summary).sorted { $0.updatedAt > $1.updatedAt }
    }

    var dirty: [LocalChat] {
        chats.values.filter { $0.dirty && !$0.isTemporary }.sorted { $0.changed < $1.changed }
    }

    /// `written` — на диске уже лежит то же самое.
    func put(_ chat: LocalChat, written: Bool = false) {
        chats[chat.id] = chat
        // «Инкогнито» на диск не пишется.
        guard let chatsFolder, !chat.isTemporary, !written else { return }
        PhoneDisk.shared.write(chatsFolder.appendingPathComponent(Self.fileName(chat.id)), replacing: legacyFiles[chat.id]) { chat.json }
    }

    /// Меняет запись, если она ещё есть: за время запроса сессию могли удалить или дописать.
    func settle(_ id: String, _ change: (inout LocalChat) -> Void) {
        guard var local = chats[id] else { return }
        change(&local)
        put(local)
    }

    func remove(_ id: String) {
        chats[id] = nil
        guard let chatsFolder else { return }
        PhoneDisk.shared.remove([legacyFiles.removeValue(forKey: id), chatsFolder.appendingPathComponent(Self.fileName(id))].compactMap { $0 })
    }

    /// Дождаться записи на диск: приложение уходит в фон и может закрыться (и тесты).
    func flush() { PhoneDisk.shared.flush() }

    func settled() async { await PhoneDisk.shared.settled() }

    /// Прежняя замена символов на «_» давала одно имя разным сессиям. «~» в старых именах не было.
    nonisolated static func fileName(_ id: String) -> String {
        "~" + PhoneContext.sha(id) + ".json"
    }

    // MARK: - Снимок входа

    struct Session {
        var user: User
        var settings: [String: Any]
    }

    func saveSession(user: User, settings: [String: Any]?) {
        guard let folder else { return }
        var kept = settings ?? loadSession()?.settings
        var shared = ChatConfig.dict(kept?["settings"])
        if kept != nil {
            for key in ChatArchive.secrets {
                let value = (shared.removeValue(forKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
                // Связка отвечает долго: не изменившийся ключ второй раз не пишется.
                if let known = keys[key], known == value { continue }
                secrets.set(value, key)
                keys.updateValue(value, forKey: key)
            }
            kept?["settings"] = shared
        }
        let plain = kept
        for case let (key, value?) in keys { shared[key] = value }
        if !shared.isEmpty { kept?["settings"] = shared }
        session = Session(user: user, settings: kept ?? [:])
        PhoneDisk.shared.write(folder.appendingPathComponent("session.json")) {
            var json: [String: Any] = [:]
            if let data = try? JSONEncoder().encode(user),
               let object = try? JSONSerialization.jsonObject(with: data) { json["user"] = object }
            if let plain { json["settings"] = plain }
            return json
        }
    }

    func loadSession() -> Session? {
        if let session { return session }
        guard let folder,
              let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userObject = json["user"],
              let userData = try? JSONSerialization.data(withJSONObject: userObject),
              let user = try? JSONDecoder().decode(User.self, from: userData) else { return nil }
        var settings = (json["settings"] as? [String: Any]) ?? [:]
        var shared = ChatConfig.dict(settings["settings"])
        // Прежние версии писали ключи прямо в файл: они уходят в связку, файл переписывается без них.
        if ChatArchive.secrets.contains(where: { shared[$0] != nil }) {
            saveSession(user: user, settings: settings)
            return session
        }
        for key in ChatArchive.secrets {
            let value = secrets.get(key)
            keys.updateValue(value, forKey: key)
            shared[key] = value
        }
        if !shared.isEmpty { settings["settings"] = shared }
        session = Session(user: user, settings: settings)
        return session
    }

    // MARK: - Память аккаунта

    private var memoryURL: URL? { folder?.appendingPathComponent("memory.json") }

    private func loadMemory() {
        guard let memoryURL, let data = try? Data(contentsOf: memoryURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        memory = MemorySnapshot(json: (json["memory"] as? [String: Any]) ?? [:])
        pendingFacts = ((json["pending"] as? [[String: Any]]) ?? []).compactMap(PendingFact.init(json:))
    }

    private func writeMemory() {
        guard let memoryURL else { return }
        let memory = memory, pending = pendingFacts
        PhoneDisk.shared.write(memoryURL) {
            let facts = memory.facts.map { ["id": $0.id, "scope": $0.scope, "text": $0.text, "version": $0.version, "origin": $0.origin] as [String: Any] }
            return ["memory": ["enabled": memory.enabled, "auto_save": memory.autoSave, "version": memory.version,
                               "memories": facts] as [String: Any],
                    "pending": pending.map(\.json)]
        }
    }

    /// Свежая память с ПК. То, что туда ещё не ушло, остаётся в силе.
    func saveMemory(_ json: [String: Any]) {
        memory = MemorySnapshot(json: json)
        for item in pendingFacts { apply(item) }
        writeMemory()
    }

    func queue(_ item: PendingFact) {
        pendingFacts.append(item)
        apply(item)
        writeMemory()
    }

    /// Факт, который ещё не ушёл на ПК, забывается прямо тут. `false` — на ПК он уже есть.
    func forgetUnsent(_ fact: MemoryFact) -> Bool {
        guard fact.id.hasPrefix("phone-"), let place = pendingFacts.firstIndex(of: .add(fact.text)) else { return false }
        pendingFacts.remove(at: place)
        memory.facts.removeAll { $0.id == fact.id }
        writeMemory()
        return true
    }

    /// Сколько всего ещё не ушло на ПК: сессии и просьбы запомнить или забыть.
    var unsent: Int { dirty.count + pendingFacts.count }

    /// ПК принял (или отклонил) — больше не ждёт.
    func sent(_ item: PendingFact) {
        guard let place = pendingFacts.firstIndex(of: item) else { return }
        pendingFacts.remove(at: place)
        writeMemory()
    }

    private func apply(_ item: PendingFact) {
        switch item {
        case .add(let text):
            guard !memory.facts.contains(where: { $0.text == text }) else { return }
            memory.facts.insert(MemoryFact(id: "phone-" + UUID().uuidString.lowercased(), text: text, origin: "model"), at: 0)
        case .remove(let id, _):
            memory.facts.removeAll { $0.id == id }
        }
    }

    /// Выход из аккаунта: чаты и снимок входа принадлежат прежнему пользователю.
    func clear() {
        chats = [:]
        legacyFiles = [:]
        memory = MemorySnapshot()
        pendingFacts = []
        session = nil
        keys = [:]
        guard let folder else { return }
        for key in ChatArchive.secrets { secrets.set(nil, key) }
        PhoneDisk.shared.wipe(folder)
    }

    /// Для режима снимков.
    func seed(_ list: [LocalChat]) {
        for chat in list { chats[chat.id] = chat }
    }
}
