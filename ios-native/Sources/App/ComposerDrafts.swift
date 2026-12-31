import Foundation
import Observation

/// Поле, в которое диктуют: продиктованное стоит после набранного до записи и с каждым результатом пишется заново
/// целиком, а набранное и исправленное тем временем остаётся (`DictationField` в `dictation.ts`).
struct DictationField {
    private var base: String
    private var piece: String
    private var before = "", after = ""
    /// Сколько услышанных слов уже стоит в тексте, который исправили руками: заново они не пишутся.
    private var skip = 0
    private var heard = 0

    init(_ text: String) {
        base = text
        piece = text
    }

    /// `now` — что в поле сейчас, `words` — всё сказанное с начала записи.
    mutating func hear(_ words: String, now: String) -> String {
        if now != before + piece + after {
            if !piece.isEmpty, let place = now.range(of: piece) {
                before = String(now[..<place.lowerBound])
                after = String(now[place.upperBound...])
            } else {
                base = now
                before = ""
                after = ""
                skip = heard
            }
        }
        let all = words.split(whereSeparator: \.isWhitespace)
        heard = all.count
        let fresh = all.dropFirst(skip).joined(separator: " ")
        let apart = fresh.isEmpty || base.isEmpty || base.last?.isWhitespace == true
        piece = base + (apart ? "" : " ") + fresh
        return before + piece + after
    }
}

/// Черновики поля ввода: свой текст и вложения у каждой сессии (`composerDraft.ts` сайта). Переживают уход в студию
/// и перезапуск приложения. Лежат по аккаунтам в `Application Support/Drafts`: `index.json` и по файлу на вложение.
/// Черновик «Инкогнито» — только в памяти.
@MainActor
@Observable
final class ComposerDrafts {
    struct Draft {
        var text = ""
        var attachments: [DraftAttachment] = []
        /// Большие вставки: стоят карточками, в вопрос уходят после набранного.
        var pastes: [String] = []
        /// Вопросы сессии, которых ПК ещё не получил: ждут ответа модели, уходят или не ушли.
        var queue: [QueuedMessage] = []
        /// Название, поиск и базы знаний такой сессии: новую, кроме телефона, не знает никто.
        var title: String?
        var overrides: Data?
        var changed = Date()

        var isEmpty: Bool { text.isEmpty && attachments.isEmpty && pastes.isEmpty && queue.isEmpty }
    }

    /// Новая сессия до первого вопроса.
    nonisolated static let fresh = "new"
    /// «Инкогнито»: и до первого вопроса, и после него.
    nonisolated static let temporary = "temp"
    /// Черновик без правок забывается через 30 дней, как на сайте.
    nonisolated static let lifetime: TimeInterval = 30 * 24 * 3600

    /// Поле ветки: у основной — имя самой сессии, у остальных — с именем ветки (`draftKey` в `ChatComposer.tsx`).
    nonisolated static func key(_ session: String, branch: String) -> String { branch == "main" ? session : session + "#" + branch }
    nonisolated static func session(_ key: String) -> String { key.firstIndex(of: "#").map { String(key[..<$0]) } ?? key }

    private(set) var items: [String: Draft] = [:]
    /// Сессии, чьё набранное ещё не привязано к ветке: писали до загрузки сессии или до появления черновиков у веток.
    /// Достаётся ветке, которая откроется.
    @ObservationIgnored private var unplaced: Set<String> = []
    /// Ошибка неушедшего сообщения, которое вернулось в поле целиком: пока плашка показывает её, в ней есть «Повторить».
    /// Не в капсуле: первый вопрос новой сессии создаёт её заново.
    var unsent: String?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var saving: Task<Void, Never>?

    nonisolated static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Drafts", isDirectory: true)
    }

    // MARK: - Чтение и правка

    func text(_ key: String) -> String { items[key]?.text ?? "" }
    func attachments(_ key: String) -> [DraftAttachment] { items[key]?.attachments ?? [] }

    func pastes(_ key: String) -> [String] { items[key]?.pastes ?? [] }

    /// Открыта ветка `key`: ничьё набранное этой сессии — её. Вопросы очереди остаются за сессией.
    func settle(_ key: String) {
        let session = Self.session(key)
        guard unplaced.remove(session) != nil, var old = items[session] else { return }
        scheduleSave()
        guard key != session, items[key] == nil else { return }
        let draft = Draft(text: old.text, attachments: old.attachments, pastes: old.pastes, changed: old.changed)
        guard !draft.isEmpty else { return }
        (old.text, old.attachments, old.pastes) = ("", [], [])
        items[session] = old.isEmpty ? nil : old
        items[key] = draft
    }

    /// Ветка сессии ещё не известна: написанное достанется той, что откроется.
    func unsettle(_ session: String) { unplaced.insert(session) }

    func setPastes(_ list: [String], for key: String) {
        guard list != pastes(key) else { return }
        change(key) { $0.pastes = list }
    }

    func setText(_ text: String, for key: String) {
        guard text != self.text(key) else { return }
        change(key) { $0.text = text }
    }

    func setAttachments(_ list: [DraftAttachment], for key: String) {
        let before = Set(attachments(key).map(\.id))
        guard list != attachments(key) else { return }
        if key != Self.temporary { for item in list where !before.contains(item.id) { write(item) } }
        change(key) { $0.attachments = list }
    }

    /// Вопросы, которых ПК ещё не получил. Лежат рядом с черновиком: ни выгрузка приложения, ни истёкший вход их не теряют.
    func setQueue(_ list: [QueuedMessage], for key: String, title: String?, overrides: [String: Any]) {
        let before = items[key]?.queue ?? []
        guard list != before else { return }
        let written = Set(before.flatMap(\.attachments).map(\.id))
        for file in list.flatMap(\.attachments) where !written.contains(file.id) { write(file) }
        change(key) {
            $0.queue = list
            $0.title = list.isEmpty ? nil : title
            $0.overrides = list.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: overrides)
        }
    }

    /// Сессия не началась: набранное в ней — в поле `new`, перед тем, что там уже есть.
    func join(_ old: String, to new: String) {
        guard let from = items.removeValue(forKey: old) else { return }
        var draft = items[new] ?? Draft()
        draft.text = [from.text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        draft.attachments = from.attachments + draft.attachments
        draft.pastes = from.pastes + draft.pastes
        draft.changed = Date()
        items[new] = draft.isEmpty ? nil : draft
        scheduleSave()
    }

    /// Сессия теперь под другим именем.
    func move(_ old: String, to new: String) {
        guard let draft = items.removeValue(forKey: old) else { return }
        if old == Self.temporary { for item in draft.attachments { write(item) } }
        items[new] = draft
        scheduleSave()
    }

    /// Сессия под другим именем — вместе с черновиками её веток.
    func rename(_ old: String, to new: String) {
        if unplaced.remove(old) != nil { unplaced.insert(new) }
        for key in items.keys where Self.session(key) == old { move(key, to: new + key.dropFirst(old.count)) }
    }

    /// Сессии больше нет, а с ней и черновиков её веток.
    func remove(_ session: String) {
        unplaced.remove(session)
        let gone = items.keys.filter { Self.session($0) == session }
        guard !gone.isEmpty else { return }
        for key in gone { items[key] = nil }
        scheduleSave()
    }

    private func change(_ key: String, _ edit: (inout Draft) -> Void) {
        var draft = items[key] ?? Draft()
        edit(&draft)
        draft.changed = Date()
        items[key] = draft.isEmpty ? nil : draft
        if key != Self.temporary { scheduleSave() }
    }

    // MARK: - Диск

    /// Черновики аккаунта; `nil` — вход закончился: записанное остаётся на диске.
    func open(_ account: String?, root: URL = ComposerDrafts.defaultRoot, now: Date = Date()) {
        flush()
        items = [:]
        unplaced = []
        folder = account.map { root.appendingPathComponent(Self.safe($0), isDirectory: true) }
        guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
              let index = try? JSONDecoder().decode([String: Saved].self, from: data) else { return }
        for (key, saved) in index where now.timeIntervalSince(saved.changed) < Self.lifetime {
            let queue = (saved.queue ?? []).map { item in
                QueuedMessage(text: item.text, attachments: read(item.files, in: folder), branch: item.branch, model: item.model,
                              messageID: item.messageID, failed: true, panelChoice: item.panelChoice)
            }
            let draft = Draft(text: saved.text, attachments: read(saved.files, in: folder), pastes: saved.pastes ?? [],
                              queue: queue, title: saved.title, overrides: saved.overrides, changed: saved.changed)
            if !draft.isEmpty { items[key] = draft }
            if saved.placed != true { unplaced.insert(key) }
        }
    }

    private func read(_ files: [Saved.File], in folder: URL) -> [DraftAttachment] {
        files.compactMap { file in
            guard let kind = Self.kind(file.kind), let bytes = try? Data(contentsOf: url(file.id, in: folder)) else { return nil }
            // Картинку миниатюра соберёт сама из этой строки, вне главного потока.
            return DraftAttachment(restored: file.id, name: file.name, dataURL: String(decoding: bytes, as: UTF8.self),
                                   kind: kind, tokens: file.tokens)
        }
    }

    /// Выход из аккаунта: его черновики больше не нужны.
    func forget() {
        saving?.cancel()
        saving = nil
        items = [:]
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    /// Записать сейчас: приложение уходит в фон.
    func flush() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        save()
    }

    private func scheduleSave() {
        guard folder != nil else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saving = nil
            self.save()
        }
    }

    private func save() {
        guard let folder else { return }
        var index: [String: Saved] = [:]
        func names(_ list: [DraftAttachment]) -> [Saved.File] {
            list.map { Saved.File(id: $0.id.uuidString, name: $0.name, kind: Self.name($0.kind), tokens: $0.tokens) }
        }
        for (key, draft) in items where key != Self.temporary {
            let queue = draft.queue.map {
                Saved.Question(text: $0.text, files: names($0.attachments), branch: $0.branch, model: $0.model,
                               messageID: $0.messageID, panelChoice: $0.panelChoice)
            }
            index[key] = Saved(text: draft.text, changed: draft.changed, files: names(draft.attachments),
                               pastes: draft.pastes.isEmpty ? nil : draft.pastes,
                               queue: queue.isEmpty ? nil : queue, title: draft.title, overrides: draft.overrides,
                               placed: unplaced.contains(key) ? nil : true)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(index) else { return }
        guard (try? data.write(to: folder.appendingPathComponent("index.json"), options: Self.writing)) != nil else { return }
        // Файлы убранных и отправленных вложений.
        let used = Set(index.values.flatMap { $0.files + ($0.queue ?? []).flatMap(\.files) }.map { $0.id + ".txt" })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".txt") && !used.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Вложение пишется один раз, вне главного потока: бывает и 64 МБ. Из поля в очередь оно переходит вместе с файлом.
    private func write(_ item: DraftAttachment) {
        guard let folder else { return }
        let target = url(item.id.uuidString, in: folder), content = item.dataURL
        Task.detached(priority: .utility) {
            guard !FileManager.default.fileExists(atPath: target.path) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(content.utf8).write(to: target, options: Self.writing)
        }
    }

    private func url(_ id: String, in folder: URL) -> URL { folder.appendingPathComponent(id + ".txt") }

    nonisolated private static var writing: Data.WritingOptions { [.atomic, .completeFileProtectionUntilFirstUserAuthentication] }

    nonisolated private static func safe(_ name: String) -> String {
        name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "." ? String($0) : "_" }.joined()
    }

    private struct Saved: Codable {
        struct File: Codable {
            var id: String
            var name: String
            var kind: String
            var tokens: Int?
        }

        struct Question: Codable {
            var text: String
            var files: [File]
            var branch: String
            var model: String
            var messageID: String
            var panelChoice: PanelEntry?
        }

        var text: String
        var changed: Date
        var files: [File]
        var pastes: [String]?
        var queue: [Question]?
        var title: String?
        var overrides: Data?
        /// Набранное привязано к ветке (`unplaced`).
        var placed: Bool?
    }

    private static let kinds: [(FeedAttachment.Kind, String)] = [
        (.image, "image"), (.pdf, "pdf"), (.markdown, "markdown"), (.audio, "audio"), (.video, "video"), (.file, "file"),
    ]
    private static func name(_ kind: FeedAttachment.Kind) -> String { kinds.first { $0.0 == kind }?.1 ?? "file" }
    private static func kind(_ name: String) -> FeedAttachment.Kind? { kinds.first { $0.1 == name }?.0 }
}

extension AppModel {
    /// Чей черновик сейчас в поле ввода.
    var draftKey: String {
        if incognitoMode { return ComposerDrafts.temporary }
        guard let id = activeChatID else { return ComposerDrafts.fresh }
        return ComposerDrafts.key(id, branch: activeBranchID)
    }

    /// Черновик сессии `key` — под её нынешним именем: пока вопрос уходил, она могла разойтись с ПК.
    func actualDraft(_ key: String) -> String {
        let session = ComposerDrafts.session(key)
        return actualID(session) + key.dropFirst(session.count)
    }

    /// Ветка открытой сессии известна — набранное раньше встаёт в её поле.
    var draftPlace: String {
        guard let id = activeChatID, !incognitoMode, chatMeta[id] == nil else { return draftKey }
        return draftKey + "?"
    }

    func settleDraft() {
        guard let id = activeChatID, !incognitoMode else { return }
        if chatMeta[id] == nil { drafts.unsettle(id) } else { drafts.settle(draftKey) }
    }

    /// Соединение с облаком открывается, пока пишут вопрос (`warmModel` в `store.ts`): не чаще раза в 45 с.
    private func warmModel() {
        let id = activeModelID
        guard preview == nil, !offline, let api, !id.isEmpty, !PhoneModelID.isPhone(id),
              warmed.model != id || Date().timeIntervalSince(warmed.at) > 45 else { return }
        warmed = (id, Date())
        Task { _ = try? await api.json("/api/chat/warm", method: "POST", body: ["model": id]) }
    }

    /// Текст поля ввода: черновик открытой сессии, а во время правки — правленое сообщение. Черновик правку пережидает.
    var composerText: String {
        get { editing == nil ? drafts.text(draftKey) : editingText }
        set {
            if !newValue.isEmpty { warmModel() }
            if editing == nil { drafts.setText(newValue, for: draftKey) } else { editingText = newValue }
        }
    }

    /// Вставленные карточками тексты черновика.
    var draftPastes: [String] {
        get { drafts.pastes(draftKey) }
        set { drafts.setPastes(newValue, for: draftKey) }
    }

    /// Вложения черновика открытой сессии.
    var draftAttachments: [DraftAttachment] {
        get { drafts.attachments(draftKey) }
        set { drafts.setAttachments(newValue, for: draftKey) }
    }

    /// Папка черновиков — своя у каждого аккаунта и адреса ПК. Вместе с ними возвращаются и не ушедшие вопросы.
    func openDrafts(root: URL = ComposerDrafts.defaultRoot) {
        guard preview == nil, let user, let serverURL else {
            drafts.open(nil)
            return
        }
        let legacy = "\(serverURL.host ?? "")-\(serverURL.port ?? 0)-\(user.id)"
        drafts.open(store.accountFolder(legacy, userID: user.id), root: root)
        restoreQuestions()
    }
}
