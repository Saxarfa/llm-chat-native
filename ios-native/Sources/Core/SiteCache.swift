import Foundation

/// Последнее, что прислал ПК. Экраны показывают это сразу, а сверка с ПК идёт следом: без копии каждый запуск и каждое
/// первое открытие сессии ждали цепочку запросов.
/// Папка — `Caches/Site/<адрес и аккаунт>`: при нехватке места iOS чистит её сама, в резервную копию она не попадает.
final class SiteCache: @unchecked Sendable {
    /// Копий переписок на диске; лишние, самые давние, убирает `trim`.
    static let chatsKept = 80
    /// Сколько места занимают картинки.
    static let picturesLimit = 300 << 20
    /// Переписка с тяжёлыми вложениями не хранится: её запись и разбор дольше самого запроса.
    static let biggest = 12 << 20

    private let root: URL?
    private let queue = DispatchQueue(label: "llmchat.site-cache", qos: .utility)
    private let lock = NSLock()
    private var place: URL?

    /// `root == nil` — ничего не хранить (снимки и модульные тесты).
    init(root: URL?) { self.root = root }

    static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Site", isDirectory: true)
    }

    private var folder: URL? {
        lock.lock()
        defer { lock.unlock() }
        return place
    }

    /// Папка аккаунта; `nil` — вышли, читать и писать нечего.
    func open(_ account: String?) {
        let next = account.flatMap { account in root?.appendingPathComponent(Self.safe(account), isDirectory: true) }
        lock.lock()
        place = next
        lock.unlock()
    }

    private static func safe(_ text: String) -> String {
        String(text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? Character($0) : "_" })
    }

    /// Список сессий. Не `chats`: так называется папка переписок, и одно не дало бы записать другое.
    static let list = "chat-list"
    // Один и тот же «_» раньше заменял разные знаки. Длинные ключи не помещались в имя файла.
    static func chat(_ id: String) -> String { "chats/~" + PhoneContext.sha(id) }
    static func picture(_ key: String) -> String { "pictures/~" + PhoneContext.sha(key) }

    func data(_ name: String) -> Data? {
        guard let folder else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// Прочитанное до того, как открылась папка.
    private final class Warmed {
        let place: URL
        let group = DispatchGroup()
        var values: [String: Any] = [:]
        init(_ place: URL) { self.place = place }
    }
    private var warmed: Warmed?

    /// Читает и разбирает файлы аккаунта в стороне, пока запускается приложение: `early` и `json` берут их готовыми.
    func warm(_ account: String, _ readers: [String: (Data) -> Any?]) {
        guard let place = root?.appendingPathComponent(Self.safe(account), isDirectory: true) else { return }
        let next = Warmed(place)
        lock.lock()
        warmed = next
        lock.unlock()
        for (name, read) in readers {
            DispatchQueue.global(qos: .userInteractive).async(group: next.group) {
                guard let data = try? Data(contentsOf: place.appendingPathComponent(name)), let value = read(data) else { return }
                self.lock.lock()
                next.values[name] = value
                self.lock.unlock()
            }
        }
    }

    /// Прочитанное заранее — один раз и только для открытой сейчас папки.
    func early(_ name: String) -> Any? {
        lock.lock()
        let ready = warmed.flatMap { $0.place == place ? $0 : nil }
        lock.unlock()
        guard let ready else { return nil }
        ready.group.wait()
        lock.lock()
        defer { lock.unlock() }
        return ready.values.removeValue(forKey: name)
    }

    /// Запуск закончен: лишнее в памяти не держится.
    func cool() {
        lock.lock()
        warmed = nil
        lock.unlock()
    }

    static func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }

    func json(_ name: String) -> [String: Any]? {
        if let ready = early(name) as? [String: Any] { return ready }
        return data(name).flatMap(Self.object)
    }

    /// Запись идёт в своей очереди: главный поток её не ждёт. Папка — та, что открыта сейчас, даже если к записи её сменили.
    func put(_ data: Data, as name: String) {
        guard let folder else { return }
        queue.async { Self.write(data, to: folder.appendingPathComponent(name)) }
    }

    func put(_ json: [String: Any], as name: String) {
        guard let folder else { return }
        queue.async {
            guard JSONSerialization.isValidJSONObject(json), let data = try? JSONSerialization.data(withJSONObject: json) else { return }
            let url = folder.appendingPathComponent(name)
            if data.count > Self.biggest { try? FileManager.default.removeItem(at: url) } else { Self.write(data, to: url) }
        }
    }

    private static func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ name: String) {
        guard let folder else { return }
        queue.async { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Выход из аккаунта: чужому человеку здесь ничего не остаётся.
    func clear() {
        guard let root else { return }
        open(nil)
        queue.async { try? FileManager.default.removeItem(at: root) }
    }

    /// Дождаться записи (тесты).
    func flush() { queue.sync {} }

    /// Убирает давние переписки и картинки сверх предела.
    func trim(chats: Int = SiteCache.chatsKept, pictures: Int = SiteCache.picturesLimit) {
        guard let folder else { return }
        queue.async {
            for (url, _) in Self.newest(folder.appendingPathComponent("chats")).dropFirst(chats) { try? FileManager.default.removeItem(at: url) }
            var total = 0
            for (url, size) in Self.newest(folder.appendingPathComponent("pictures")) {
                total += size
                if total > pictures { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    private static func newest(_ folder: URL) -> [(URL, Int)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return files.map { url -> (URL, Date, Int) in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }
        .sorted { $0.1 > $1.1 }
        .map { ($0.0, $0.2) }
    }
}

/// Конец открытой сессии «Агента» для следующего запуска: снимок и дошедшие после него части. Собирается в своей очереди.
final class AgentArchive: @unchecked Sendable {
    /// Столько частей с конца хранится: лента при входе строит меньше.
    static let kept = 160
    static let name = "agent-feed"

    private let queue = DispatchQueue(label: "llmchat.agent-archive", qos: .utility)
    private var items: [[String: Any]] = []
    private var status: [String: Any] = [:]
    private var waiting: UUID?
    private var working = false

    func take(_ update: [String: Any], into cache: SiteCache, after delay: TimeInterval = 3) {
        guard let kind = update["type"] as? String, ["snapshot", "items", "status"].contains(kind) else { return }
        queue.async {
            switch kind {
            case "snapshot":
                self.items = Array((update["items"] as? [[String: Any]] ?? []).suffix(Self.kept))
                self.status = update["status"] as? [String: Any] ?? [:]
            case "items":
                for item in update["items"] as? [[String: Any]] ?? [] {
                    let id = item["id"] as? String
                    if let place = self.items.lastIndex(where: { $0["id"] as? String == id }) { self.items[place] = item } else { self.items.append(item) }
                }
                if self.items.count > Self.kept * 2 { self.items.removeFirst(self.items.count - Self.kept) }
            default:
                self.status = update["status"] as? [String: Any] ?? self.status
            }
            // Пока идёт ход, копия пишется целиком и часто незачем — реже; ход кончился — в обычный срок.
            let busy = self.status["busy"] as? Bool == true
            guard self.waiting == nil || (self.working && !busy) else { return }
            let turn = UUID()
            self.waiting = turn
            self.working = busy
            self.queue.asyncAfter(deadline: .now() + (busy ? delay * 7 : delay)) {
                guard self.waiting == turn else { return }
                self.waiting = nil
                guard !self.status.isEmpty else { return }
                cache.put(self.saved, as: Self.name)
            }
        }
    }

    /// В копии ничего не идёт: ход, очередь и фоновые команды покажет только живая связь.
    private var saved: [String: Any] {
        var still = status
        still["busy"] = false
        still["compacting"] = false
        still["queued"] = [[String: Any]]()
        still["background"] = [[String: Any]]()
        return ["type": "snapshot", "status": still, "items": Array(items.suffix(Self.kept))]
    }

    func reset() {
        queue.async {
            self.items = []
            self.status = [:]
        }
    }

    /// Что ляжет на диск (тесты).
    func current() -> [String: Any] { queue.sync { saved } }
}
