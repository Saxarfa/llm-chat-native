import Foundation
import UIKit
import Observation
import SwiftUI

/// То, что меняется много раз в секунду: слова идущего ответа и вывод команд. Отдельно от `AgentModel`,
/// иначе каждый кусок перерисовывал бы всю ленту.
@MainActor
@Observable
final class AgentLive {
    /// Слова ответа: выводятся тем же ровным темпом, что и в чате (`AppModel.pacedEnd`).
    @ObservationIgnored let content = LiveText()
    var outputs: [String: String] = [:]
    var phase: String?
    /// Размышления идущего запроса — для подробной ленты.
    var thought = ""
    /// Скорость модели на ПК.
    var speed: String?
    /// Файл или команда идущего шага.
    var step = ""
}

extension AppModel {
    /// Имя модели агента: у локальной — то же, что в чате.
    func agentModelName(_ id: String) -> String {
        let name = AgentText.modelName(id)
        return name == id && !id.isEmpty ? settings.modelName(id) : name
    }
}

/// Сессии общие с ПК. На телефоне своя открытая сессия и свой поток.
@MainActor
@Observable
final class AgentModel {
    @ObservationIgnored weak var app: AppModel?

    var folder: String?
    var folders: [String] = []
    var projects: [AgentProject] = []
    var showFolders = false
    /// Место сессий без проекта.
    private(set) var noFolder: String?
    /// Удалённые сессии, пока их можно вернуть.
    private(set) var removed: [AgentSessionRef] = []
    @ObservationIgnored private var removedTimer: Task<Void, Never>?
    /// Сессии, которые сервер ещё удаляет: в списке их уже нет.
    @ObservationIgnored private var parting: [AgentSessionRef] = []
    /// Файлы сообщений, которые скачиваются.
    private(set) var fetching: Set<String> = []
    let usage = AgentUsage()
    @ObservationIgnored private var catalogRequest = 0
    var blocks: [AgentBlock] = []
    var status: AgentStatus? { didSet { mark() } }
    var card: AgentCard?
    /// Вопрос, на котором агент ждёт человека: он стоит над полем, а не в ленте.
    private(set) var asked: AgentItem?
    /// Когда начался идущий ход.
    private(set) var began: Date?
    var running: [String] = []
    var started = false
    /// Ошибка хода из потока.
    var failure: String?
    let live = AgentLive()

    var connected = false { didSet { mark() } }
    /// Состояние получено: до этого неизвестно, открыта ли папка.
    var known = false
    /// Аккаунт не первый: агент ему недоступен.
    var denied = false
    /// Ошибка действия человека.
    var problem: String?
    var question: AgentQuestion?
    var opening = false { didSet { mark() } }
    var sending = false
    /// Меняется модель или усилие.
    var tuning = false

    var draft = "" { didSet { if draft != oldValue { keepDraft() } } }
    var pictures: [AgentPicture] = []
    var documents: [AgentDocument] = []
    var skills: [SlashCommand] = []
    struct AgentDocument: Identifiable, Equatable {
        let id = UUID()
        let name: String
        var file: URL?
        var remote: String?
    }

    struct AgentPicture: Identifiable, Equatable {
        let id = UUID()
        let data: Data
    }

    /// Подробная лента: размышления, каждый шаг и его вывод.
    private(set) var detailed = UserDefaults.standard.bool(forKey: AgentModel.detailedKey)
    /// Примеры ответов: по номеру ответа — его версия среди всех.
    private(set) var visuals: [String: AgentVisual.Entry] = [:]
    @ObservationIgnored private var visualHistory = AgentVisual.History()
    /// Подпись, пока в ответе пишется пример, и место, где он начался: его код в ленту не выводится.
    @ObservationIgnored private var drawing: (words: String, bytes: Int)?

    /// Примеры этого ответа; `nil` — их нет.
    func visual(_ item: AgentItem) -> AgentVisualContext? {
        let entry = visuals[item.id], blocks = visualHistory.blocks(item)
        return blocks.isEmpty ? nil : AgentVisualContext(blocks: blocks, entry: entry)
    }

    /// Идущий ответ до начала примера.
    private var spoken: String {
        if feed.live.isEmpty { drawing = nil } else if drawing == nil, let (place, label) = AgentVisual.start(in: feed.live) {
            drawing = (visualHistory.pending(label), feed.live.utf8.distance(from: feed.live.startIndex, to: place))
        }
        guard let drawing, drawing.bytes <= feed.live.utf8.count else { return feed.live }
        return String(feed.live[..<feed.live.utf8.index(feed.live.startIndex, offsetBy: drawing.bytes)])
    }

    /// Замеры контекста по шагам.
    private(set) var samples: [AgentSample] = []

    func toggleDetailed() {
        detailed.toggle()
        UserDefaults.standard.set(detailed, forKey: Self.detailedKey)
        showBlocks(whole: true)
        flush()
    }

    static let pictureLimit = 10
    private static let detailedKey = "agent_detailed"
    private static let draftsKey = "agent_drafts"
    /// Последняя модель и усилие, выбранные здесь.
    private static let choiceKey = "agent_choice"
    /// Недописанные ответы на вопросы агента: карточка исчезает вместе с экраном.
    @ObservationIgnored var replies: [String: [AgentReply]] = [:]

    @ObservationIgnored private var feed = AgentFeed()
    @ObservationIgnored private var draftKey = ""
    @ObservationIgnored private var flushing: Task<Void, Never>?
    /// Вывод слов по шагам.
    @ObservationIgnored private var pacing: Task<Void, Never>?
    /// Ответ пришёл целиком, а его конец ещё выводится: до тех пор лента не меняется, иначе живой текст
    /// подменился бы готовым на полуслове.
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var phaseAt = Date.distantPast
    @ObservationIgnored private var phaseTask: Task<Void, Never>?
    /// Сколько держится подпись статуса: шаги бывают короче, и подписи мелькали бы.
    private static let phaseDwell: TimeInterval = 0.8
    @ObservationIgnored private var afterTrust: (resume: Bool, session: String?) = (true, nil)
    @ObservationIgnored private var markdown: [String: (text: String, blocks: [MarkdownBlock])] = [:]
    /// Меняется при выходе из аккаунта: ответ прежнего не попадает в новый.
    @ObservationIgnored private var owner = 0
    /// Растёт, когда папку открыли отсюда: экран начинает поток сразу, а не с ближайшей проверки.
    var epoch = 0
    @ObservationIgnored private var stream = 0
    /// Новую сессию открыли отсюда: харнес начинает её с модели из своих настроек, а не с выбранной.
    @ObservationIgnored private var fresh = false
    /// С чего начинаются новые сессии (`AppModel.saveAgentDefault`).
    struct Preferred: Equatable {
        var model: String
        var effort = ""
    }
    var preferred: Preferred?
    /// Открывают другую сессию, а её ленты ещё нет: на её месте пустая страница.
    private(set) var loading = false
    /// На экране проекты, а не сессия.
    private(set) var home = true
    /// Растёт, когда открылась пустая новая сессия: поле готово к набору.
    private(set) var blank = 0
    /// Ждём снимок новой сессии: до него на экране ещё прежняя, и набранное досталось бы ей.
    @ObservationIgnored private var entering = false
    @ObservationIgnored private var leavingSession: String?
    /// Идущее сжатие контекста: какое по счёту, сколько было занято и когда его увидели.
    struct Squeeze: Equatable {
        let id: String
        let began: Date
        let before: Int?
    }
    private(set) var squeezing: Squeeze?
    /// Пересказ, который пришёл на глазах: сцена доигрывает на его месте.
    private(set) var squeezed: (item: String, from: Squeeze)?
    @ObservationIgnored private var squeezeCount = 0
    @ObservationIgnored private var squeezeRuns = false
    @ObservationIgnored private var squeezePlace: String?
    /// Уйти в другую сессию и вернуться — не начать отсчёт заново.
    @ObservationIgnored private var squeezeTimes: [String: Date] = [:]
    /// Ленты недавних сессий: возврат в них не ждёт сервера.
    @ObservationIgnored private var rooms: [(session: String, page: Ready)] = []
    private static let roomLimit = 6
    /// Показанная ошибка связи: со связью она уходит сама.
    @ObservationIgnored private var lost: String?
    /// Сбой сессии сервер повторяет при каждом запросе, а показать его надо один раз.
    @ObservationIgnored private var failedText: String?

    /// Отдельно от `status`: он меняется с каждым шагом (токены, время), а читают эти признаки все части ленты.
    /// Меняются только сами, поэтому лента не перерисовывается целиком на каждое событие.
    private(set) var busy = false
    /// Пока связи нет или что-то меняется, действия закрыты.
    private(set) var ready = false
    private(set) var session: String?
    /// Ход, правки которого можно откатить.
    private(set) var undoTurn: Int?

    private func mark() {
        let busy = connected && status?.busy == true, ready = connected && !opening && status != nil
        if self.busy != busy { self.busy = busy }
        if self.ready != ready { self.ready = ready }
        if session != status?.session { session = status?.session }
        if undoTurn != status?.undoTurn { undoTurn = status?.undoTurn }
    }

    var lastAnswer: String { feed.lastAnswer }
    /// Сколько в ленте вопросов человека: по этому числу движется появление нового.
    var questions: Int { blocks.reduce(0) { if case .item(let item) = $1, item.kind == "user" { return $0 + 1 }; return $0 } }
    var title: String {
        projects.first { AgentText.sameFolder($0.folder, folder) }?.sessions.first { $0.id == session }?.title ?? "Новая сессия"
    }

    // MARK: - На экране и за ним

    /// Раздел закрыт: слова не выводятся по шагам и не отдают в руку.
    @ObservationIgnored private var hidden = false
    /// Держать ли связь. Она живёт и после ухода с раздела: вернувшись, человек видит готовую ленту, а не ждёт её.
    private(set) var wanted = false
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private let archive = AgentArchive()
    /// Сколько связь живёт без раздела на экране.
    private static let linger: Duration = .seconds(180)
    @ObservationIgnored private var shownAt = Date.distantPast

    func show() {
        leaving?.cancel()
        leaving = nil
        hidden = false
        shownAt = Date()
        if !wanted { wanted = true }
    }

    func hide() {
        hidden = true
        if pacing != nil || closing {
            settle()
            showBlocks()
            refreshPhase()
        }
        expire()
    }

    /// К списку проектов. Связь с сессией остаётся, слова её ответа по шагам больше не выводятся.
    func goHome() {
        entering = false
        guard !home else { return }
        home = true
        guard pacing != nil || closing else { return }
        settle()
        showBlocks()
        refreshPhase()
    }

    /// Запуск приложения: связь с сессией поднимается заранее, если «Агентом» здесь уже пользовались.
    func warm() {
        guard !wanted, folder != nil else { return }
        hidden = true
        wanted = true
        expire()
    }

    private func expire() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            repeat { try? await Task.sleep(for: Self.linger) } while !Task.isCancelled && self?.busy == true
            if !Task.isCancelled { self?.wanted = false }
        }
    }

    /// Сессия и проекты прошлого раза: лента видна при запуске, действия откроет живая связь. Копия бывает в мегабайты,
    /// а запускают приложение чаще ради чата, поэтому читается она вне главного потока.
    func remember(_ cache: SiteCache) {
        guard !known, feed.status == nil else { return }
        let owner = owner
        Task {
            let saved = await Task.detached(priority: .userInitiated) {
                (projects: (cache.json("agent-projects")?["projects"] as? [Any] ?? []).compactMap(AgentProject.init),
                 feed: cache.json(AgentArchive.name))
            }.value
            guard owner == self.owner else { return }
            if projects.isEmpty, !saved.projects.isEmpty { projects = saved.projects }
            // Пока копия читалась, могла прийти сама сессия или открылась другая папка.
            guard let copy = saved.feed, let place = ChatConfig.text(ChatConfig.dict(copy["status"])["folder"]),
                  feed.status == nil, !connected, !known || AgentText.sameFolder(folder, place) else { return }
            if folder == nil { folder = place }
            known = true
            let ready = await Self.prepare(copy, from: feed, words: markdown)
            guard owner == self.owner, feed.status == nil, !connected else { return }
            feed = ready.feed
            markdown = ready.words
            settle()
            publish("snapshot")
            switchDraft()
            flush()
            // Снимок сессии не строится посреди появления чата.
            try? await Task.sleep(for: .seconds(1.5))
            if owner == self.owner, app?.sessionStarted == true { warm() }
        }
    }

    private typealias Words = [String: (text: String, blocks: [MarkdownBlock])]

    private struct Ready {
        let feed: AgentFeed
        let words: Words
    }

    /// Разметка текстов сессии; уже готовая берётся из `known`.
    nonisolated private static func marked(_ items: ArraySlice<AgentItem>, known: Words) -> Words {
        var parsed: Words = [:]
        for item in items where item.kind == "text" && !item.text.isEmpty {
            if let old = known[item.id], old.text == item.text { parsed[item.id] = old; continue }
            let blocks = MarkdownParser.parse(item.text)
            InlineMarkdown.warm(blocks)
            parsed[item.id] = (item.text, blocks)
        }
        return parsed
    }

    /// Новые части сессии: правка бывает на тысячи строк, и разбор на главном потоке ронял кадры прокрутки.
    nonisolated private static func parse(_ update: [String: Any]) async -> (items: [AgentItem], words: Words) {
        await Task.detached(priority: .userInitiated) {
            let items = AgentItem.list(update["items"])
            return (items, marked(items[...], known: [:]))
        }.value
    }

    /// Снимок длинной сессии разбирается вне главного потока вместе с разметкой видимого конца: раньше на это время
    /// замирал весь экран.
    nonisolated private static func prepare(_ update: [String: Any], from feed: AgentFeed, words: Words) async -> Ready {
        await Task.detached(priority: .userInitiated) {
            var next = feed
            next.apply(update)
            return Ready(feed: next, words: marked(next.items.suffix(240), known: words))
        }.value
    }

    /// Черновики и выбор модели стираются только при выходе из аккаунта: после истёкшего входа человек возвращается к ним.
    func reset(forget: Bool = true) {
        owner += 1
        flushing?.cancel()
        flushing = nil
        phaseTask?.cancel()
        leaving?.cancel()
        leaving = nil
        wanted = false
        hidden = false
        archive.reset()
        home = true
        entering = false
        rooms = []
        squeezeTimes = [:]
        clear()
        folder = nil
        folders = []
        projects = []
        noFolder = nil
        removedTimer?.cancel()
        removed = []
        parting = []
        fetching = []
        usage.reset()
        showFolders = false
        running = []
        known = false
        denied = false
        lost = nil
        failedText = nil
        problem = nil
        question = nil
        opening = false
        sending = false
        tuning = false
        draftKey = ""
        draft = ""
        pictures = []
        documents = []
        skills = []
        fresh = false
        replies = [:]
        guard forget else { return }
        UserDefaults.standard.removeObject(forKey: Self.draftsKey)
        UserDefaults.standard.removeObject(forKey: Self.choiceKey)
    }

    private func clear() {
        loading = false
        feed = AgentFeed()
        markdown = [:]
        connected = false
        settle()
        publish("snapshot")
        flush()
    }

    // MARK: - Поток

    /// Пока экран открыт: держит связь с открытой сессией. У телефона она своя; пока он ничего не открывал или после
    /// долгого отсутствия сервер показывает ту, что открыта на ПК. Закрытый поток значит: прочитать состояние заново.
    func follow() async {
        guard app?.preview == nil else { return }
        let owner = owner
        stream += 1
        let mine = stream
        var delay = 0.5
        // Папка уже известна: снимок просим сразу, а состояние — следом, не по очереди.
        var direct = folder != nil && known
        // Поток, который уже сменился новым, его связь не трогает.
        defer { if mine == stream { connected = false } }
        while !Task.isCancelled, owner == self.owner, mine == stream {
            guard let api = app?.api, app?.offline != true else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            // На сервере ещё прежняя сессия, а на экране уже новая.
            if opening {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            do {
                if direct {
                    direct = false
                    Task { try? await loadState() }
                } else {
                    try await loadState()
                }
                guard !Task.isCancelled, owner == self.owner, mine == stream else { return }
                guard folder != nil else {
                    // Папку могут открыть на ПК.
                    if feed.status != nil { clear() }
                    try? await Task.sleep(for: .seconds(4))
                    continue
                }
                for try await update in api.agentEvents() {
                    guard owner == self.owner, mine == stream else { return }
                    let kind = update["type"] as? String
                    if kind == "closed" { break }
                    if kind == "snapshot" {
                        let ready = await Self.prepare(update, from: feed, words: markdown)
                        await calm()
                        guard owner == self.owner, mine == stream else { return }
                        receive(update, ready: ready)
                    } else if kind == "items" {
                        let part = await Self.parse(update)
                        guard owner == self.owner, mine == stream else { return }
                        markdown.merge(part.words) { _, new in new }
                        receive(update, ready: nil, parsed: part.items)
                    } else {
                        receive(update)
                    }
                    if let cache = app?.cache { archive.take(update, into: cache) }
                    delay = 0.5
                }
            } catch let error as APIError where error.status == 403 {
                denied = true
                known = true
                return
            } catch let error as APIError where error.status == 409 {
                // Сессию закрыли между двумя запросами.
            } catch {
                if Task.isCancelled { return }
                if !known, let error = error as? APIError {
                    lost = error.message
                    problem = error.message
                }
            }
            connected = false
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 5)
        }
    }

    func loadState() async throws {
        guard let api = app?.api else { throw APIError.unreachable }
        let owner = owner, initialEpoch = epoch
        let json = try await api.json("/api/agent/state", timeout: 15)
        guard owner == self.owner, initialEpoch == epoch, !opening, !Task.isCancelled else { return }
        let place = ChatConfig.text(json["open"]), list = json["folders"] as? [String] ?? []
        if place != folder { folder = place }
        if list != folders { folders = list }
        let none = ChatConfig.text(json["noFolder"])
        if none != noFolder { noFolder = none }
        if !known { known = true }
        if let text = lost {
            lost = nil
            if problem == text { problem = nil }
        }
        let text = ChatConfig.text(ChatConfig.dict(json["failed"])["error"])
        if text != failedText {
            failedText = text
            if let text { problem = "Сессия прервалась: \(text)" }
        }
    }

    func receive(_ update: [String: Any]) { receive(update, ready: nil) }

    /// Лента строится, когда шторка доехала и раздел проявился: посреди их хода это рывок.
    private func calm() async {
        let limit = Date().addingTimeInterval(0.6)
        while DrawerMotion.shared.moving || Date().timeIntervalSince(shownAt) < 0.26, Date() < limit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Снимок той же сессии (вернулась связь, догнала копия) ставит новое без появления: это не новые слова.
    private func receive(_ update: [String: Any], ready: Ready?, parsed: [AgentItem]? = nil) {
        let again = update["type"] as? String == "snapshot"
            && ChatConfig.text(ChatConfig.dict(update["status"])["session"]) == feed.status?.session
        var still = Transaction()
        still.disablesAnimations = again
        withTransaction(still) { take(update, ready: ready, parsed: parsed) }
    }

    /// `ready` — снимок, уже разобранный в стороне (`prepare`), `parsed` — новые части (`parse`).
    private func take(_ update: [String: Any], ready: Ready?, parsed: [AgentItem]?) {
        let kind = update["type"] as? String ?? ""
        let before = feed.status?.session
        let wasBusy = feed.status?.busy
        if let ready { feed = ready.feed } else { feed.apply(update, parsed: parsed) }
        if kind == "snapshot" {
            if loading { loading = false }
            settle()
            if !connected { connected = true }
            if let place = feed.status?.folder, place != folder { folder = place }
        } else if feed.restarted {
            settle()
        }
        publish(kind)
        if feed.status?.session != before {
            markdown = [:]
            switchDraft()
        }
        if let ready { markdown = ready.words }
        if kind == "snapshot", entering, feed.status?.session != leavingSession {
            entering = false
            home = false
            if !feed.started { blank += 1 }
        }
        // Название сессии и список меняются с концом хода.
        if kind == "snapshot" || kind == "runningSessions" || feed.status?.session != before || (wasBusy == true && feed.status?.busy == false) { Task { await loadProjects() } }
        schedule()
        if kind == "snapshot", fresh {
            fresh = false
            Task { await restoreChoice() }
        }
    }

    private func publish(_ kind: String) {
        if kind == "live" || kind == "items" { speak() }
        if ["snapshot", "items", "status"].contains(kind) { followSqueeze() }
        if kind == "snapshot" { showBlocks(whole: true) } else if kind == "items", !closing { showBlocks() }
        if let told = feed.status?.limits, !told.isEmpty, told != status?.limits { usage.keep(told, of: "chatgpt") }
        if status != feed.status { status = feed.status }
        if kind == "snapshot" || kind == "items", samples != feed.samples { samples = feed.samples }
        if card != feed.card { card = feed.card }
        if ["snapshot", "items", "status"].contains(kind) {
            // В копии и после обрыва отвечать некому: такой вопрос остаётся строкой ленты.
            let question = feed.status?.busy == true ? feed.question : nil
            if asked != question { asked = question }
            // Время хода приходит с каждым состоянием и чуть гуляет: мелкая разница часы не дёргает.
            if (began == nil) != (feed.began == nil) || abs((began ?? .distantPast).timeIntervalSince(feed.began ?? .distantPast)) > 2 {
                began = feed.began
            }
        }
        if running != feed.running { running = feed.running }
        if failure != feed.error { failure = feed.error }
        if started != feed.started { started = feed.started }
    }

    /// Пересказ приходит раньше, чем состояние перестаёт говорить о сжатии, поэтому считаются сами пересказы.
    private func followSqueeze() {
        let count = feed.items.reduce(0) { $1.kind == "summary" ? $0 + 1 : $0 }
        let running = feed.status?.compacting == true
        if squeezePlace != feed.status?.session {
            squeezePlace = feed.status?.session
            squeezeRuns = false
            squeezeCount = count
            if squeezing != nil { squeezing = nil }
            if squeezed != nil { squeezed = nil }
        }
        if running, !squeezeRuns {
            squeezeCount = count
            if squeezed != nil { squeezed = nil }
        }
        squeezeRuns = running
        if running, count == squeezeCount {
            guard squeezing == nil else { return }
            let id = "\(squeezePlace ?? "")/\(count)"
            let began = squeezeTimes[id] ?? Date()
            squeezeTimes[id] = began
            let used = feed.status.flatMap { $0.estimated ? nil : $0.used }
            squeezing = Squeeze(id: id, began: began, before: feed.samples.last?.total ?? used)
            return
        }
        guard let was = squeezing else { return }
        if count > squeezeCount, let item = feed.items.last(where: { $0.kind == "summary" }) { squeezed = (item.id, was) }
        squeezing = nil
    }

    func squeezeSeen(_ item: String) { if squeezed?.item == item { squeezed = nil } }

    /// Размеры меняются вместе с лентой, поэтому вид следит и за ней.
    func compaction(_ item: AgentItem) -> AgentCompaction { blocks.isEmpty ? AgentCompaction() : feed.compaction(item.id) }

    /// `whole` — лента могла смениться целиком; новые части меняют только её конец.
    private func showBlocks(whole: Bool = false) {
        if feed.detailed != detailed { feed.detailed = detailed }
        let entries = visualHistory.entries(feed.items)
        if entries != visuals { visuals = entries }
        if whole {
            let next = feed.whole()
            if next != blocks { blocks = next }
        } else if let (keep, tail) = feed.tail(after: blocks), Array(blocks[keep...]) != tail {
            blocks.replaceSubrange(keep..., with: tail)
        }
    }

    // MARK: - Слова ответа

    /// Новые слова получены или ответ пришёл целиком.
    private func speak() {
        let content = live.content
        let words = spoken
        guard !hidden, !home else {
            if content.source != words { settle() }
            return
        }
        guard !closing else { return }
        if feed.live.isEmpty {
            guard !content.source.isEmpty else { return }
            if content.text == content.source || !connected { settle() } else {
                closing = true
                startPacing()
            }
        } else if !LiveText.same(words, content.source) {
            content.receive(words)
            startPacing()
        }
    }

    /// Живой текст встаёт таким, какой он в сессии: без вывода по шагам.
    private func settle() {
        pacing?.cancel()
        pacing = nil
        closing = false
        let content = live.content
        content.receive(spoken)
        content.pace = 0
        content.credit = 0
        content.lastStep = nil
        content.reveal(content.sourceCount)
        if content.flowing { content.flowing = false }
    }

    private func startPacing() {
        guard pacing == nil else { return }
        pacing = Task { [weak self] in
            while !Task.isCancelled, let self, self.step() { try? await Task.sleep(for: .milliseconds(33)) }
            guard !Task.isCancelled, let self else { return }
            self.pacing = nil
            if self.closing {
                // Готовый ответ встаёт в ленту в том же кадре, в каком уходит живой.
                self.settle()
                self.showBlocks()
                self.refreshPhase()
            } else {
                // Слов пока нет: мягкий край гаснет, если пауза затянулась.
                try? await Task.sleep(for: .milliseconds(400))
                if self.pacing == nil, self.live.content.flowing { self.live.content.flowing = false }
                self.refreshPhase()
            }
        }
    }

    /// Шаг вывода; `false` — показано всё полученное.
    private func step() -> Bool {
        let content = live.content
        let total = content.sourceCount
        let shown = max(0, content.shownCount)
        guard shown < total else { return false }
        let next = AppModel.pacedEnd(content, shown: shown, total: total, closing: closing)
        if next > shown {
            content.reveal(next)
            if !content.flowing { content.flowing = true }
            Haptics.stream()
        }
        return next < total
    }

    /// Вывод команд показывается не чаще 12 раз в секунду.
    private func schedule() {
        guard flushing == nil else { return }
        flushing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.flushing = nil
            self.flush()
            // Две секунды без новых слов — снова статус: доводы инструмента идут дольше последнего слова.
            guard !self.feed.live.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2.1))
            if !Task.isCancelled { self.refreshPhase() }
        }
    }

    private func flush() {
        if live.outputs != feed.outputs { live.outputs = feed.outputs }
        let thought = detailed ? feed.reasoning : ""
        if live.thought != thought { live.thought = thought }
        let speed = feed.speedWords
        if live.speed != speed { live.speed = speed }
        let step = feed.activeCall?.title ?? ""
        if live.step != step { live.step = step }
        refreshPhase()
    }

    private func refreshPhase() {
        var phase = feed.phase()
        // Идущие слова сами показывают, что агент пишет, как в чате.
        if closing || live.content.flowing || phase == "Пишет ответ" { phase = nil }
        // Код примера на экран не идёт, поэтому о нём говорит строка хода.
        if let drawing, !closing, !live.content.flowing, !feed.live.isEmpty { phase = drawing.words }
        guard live.phase != phase else { return }
        let left = Self.phaseDwell - Date().timeIntervalSince(phaseAt)
        phaseTask?.cancel()
        if live.phase != nil, phase != nil, left > 0 {
            phaseTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(left))
                if !Task.isCancelled { self?.refreshPhase() }
            }
            return
        }
        live.phase = phase
        phaseAt = Date()
    }

    /// Разметка готового текста: разбирается один раз.
    func markdown(_ item: AgentItem) -> [MarkdownBlock] {
        if let ready = markdown[item.id], ready.text == item.text { return ready.blocks }
        let blocks = MarkdownParser.parse(item.text)
        markdown[item.id] = (item.text, blocks)
        return blocks
    }

    func answer(before end: String) -> String { AgentFeed.answer(feed.items, before: end) }

    /// Отказ в откате приходит заметкой в ленту, поэтому вид должен следить и за ней.
    func foreignFiles(after end: String) -> String? { blocks.isEmpty ? nil : AgentFeed.foreign(feed.items, after: end) }

    // MARK: - Сессии

    func loadProjects() async {
        guard app?.preview == nil, let api = app?.api else { return }
        let owner = owner
        catalogRequest += 1
        let request = catalogRequest
        guard let json = try? await api.json("/api/agent/projects", timeout: 30), owner == self.owner,
              request == catalogRequest, !Task.isCancelled else { return }
        let next = AgentProject.without(parting, ((json["projects"] as? [Any]) ?? []).compactMap(AgentProject.init))
        guard next != projects else { return }
        projects = next
        app?.cache.put(json, as: "agent-projects")
    }

    func find(_ word: String) async throws -> [String: String] {
        guard app?.preview == nil, let api = app?.api else { return [:] }
        let account = owner
        let response = try await api.json("/api/agent/search?q=" + APIClient.pathSafe(word))
        guard account == owner else { return [:] }
        var result: [String: String] = [:]
        for match in response["found"] as? [[String: Any]] ?? [] {
            guard let folder = match["folder"] as? String, let id = match["name"] as? String else { continue }
            result[folder + "|" + id] = (match["piece"] as? [String])?.joined() ?? ""
        }
        return result
    }

    /// Страница на экране: к ней возвращаются, если сессия не открылась.
    private struct Page {
        let ready: Ready
        let folder: String?
        let loading: Bool
    }

    /// Экран сразу переходит к выбранной сессии: к её недавней ленте или к пустой странице с её названием. Прежде старая лента
    /// стояла до ответа сервера, а новая строилась посреди хода шторки.
    func turn(to session: String, in folder: String) {
        if let id = feed.status?.session, feed.started, !loading {
            var page = feed
            page.rest()
            rooms.removeAll { $0.session == id }
            rooms.append((id, Ready(feed: page, words: markdown)))
            if rooms.count > Self.roomLimit { rooms.removeFirst() }
        }
        let known = rooms.last { $0.session == session && AgentText.sameFolder($0.page.feed.status?.folder, folder) }?.page
        show(Page(ready: known ?? Ready(feed: AgentFeed(waiting: session, in: folder, after: feed), words: [:]),
                  folder: folder, loading: known == nil))
    }

    private func show(_ page: Page) {
        // Прежний поток говорит о прежней сессии.
        stream += 1
        feed = page.ready.feed
        markdown = page.ready.words
        folder = page.folder
        loading = page.loading
        connected = false
        settle()
        publish("snapshot")
        switchDraft()
        flush()
    }

    /// Открывает папку или её сессию. Прежняя работа на ПК не прерывается: харнес доводит её в фоне.
    @discardableResult
    func open(_ folder: String, resume: Bool = true, session: String? = nil) async -> Bool {
        guard !opening, let app else { return false }
        entering = false
        if resume, let session, session == self.session, AgentText.sameFolder(folder, status?.folder) {
            home = false
            return true
        }
        if app.preview != nil { return await openSample(folder, session) }
        guard let api = app.api else { return false }
        let owner = owner
        opening = true
        problem = nil
        let before = Page(ready: Ready(feed: feed, words: markdown), folder: self.folder, loading: loading)
        let turned = resume && session != nil, wasHome = home
        if turned, let session {
            turn(to: session, in: folder)
            home = false
        }
        // Сервер остался при прежней сессии: экран возвращается к ней и читает её заново.
        func turnBack() {
            guard turned else { return }
            show(before)
            home = wasHome
            epoch += 1
        }
        defer { if owner == self.owner { opening = false } }
        var body: [String: Any] = ["folder": folder, "resume": resume]
        if let session { body["session"] = session }
        // Сервер запоминает настройки поиска из каждого открытия, поэтому без них поиск агента сбросился бы.
        let shared = app.settings.shared
        body["search_provider"] = ChatConfig.text(shared["searchProvider"]) ?? "searxng"
        body["searxng_url"] = ChatConfig.text(shared["searxngUrl"]) ?? "http://127.0.0.1:8080"
        body["tavily_api_key"] = (shared["tavilyApiKey"] as? String) ?? ""
        body["search_blacklist"] = (shared["searchBlacklist"] as? String) ?? ""
        do {
            let json = try await api.json("/api/agent/open", method: "POST", body: body, timeout: 120)
            guard owner == self.owner else { return false }
            if let asked = AgentQuestion(json["question"]) {
                afterTrust = (resume, session)
                question = asked
                turnBack()
                return false
            }
            stream += 1
            connected = false
            self.folder = ChatConfig.text(json["folder"]) ?? folder
            // Папка без сессий тоже начинается с новой.
            fresh = !resume || session == nil
            if !turned { (entering, leavingSession) = (true, nil) }
            epoch += 1
            return true
        } catch {
            if owner == self.owner {
                turnBack()
                fail(error, "Не удалось открыть сессию.")
            }
            return false
        }
    }

    /// Ответ на вопрос о папке, затем она открывается.
    func trust(_ asked: AgentQuestion, trusted: Bool, instructions: Bool) async {
        guard await run({ api in
            _ = try await api.json("/api/agent/trust", method: "POST",
                                   body: ["folder": asked.folder, "trusted": trusted, "instructions": instructions])
        }) else { return }
        question = nil
        await open(asked.folder, resume: afterTrust.resume, session: afterTrust.session)
    }

    /// Новая сессия в папке. Пока агент работает, прежняя уходит в фон.
    func renew(in folder: String? = nil) async {
        guard let target = folder ?? self.folder else { return }
        problem = nil
        if AgentText.sameFolder(target, status?.folder), !busy {
            guard started else {
                home = false
                blank += 1
                return
            }
            // Сервер оставил бы модель открытой сессии.
            fresh = preferred != nil
            (entering, leavingSession) = (true, session)
            if !(await run { _ = try await $0.json("/api/agent/new", method: "POST", body: [:]) }) { (fresh, entering) = (false, false) }
        } else {
            await open(target, resume: false)
        }
    }

    func fork(at entry: Int? = nil, edited: String? = nil) async {
        let key = draftKey, account = owner
        // Правка не ушла: её текст возвращается в поле.
        func keep() {
            guard let edited, key == draftKey, account == owner else { return }
            draft = [edited, draft].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        guard let session, !busy else { return keep() }
        var body: [String: Any] = ["session": session, "title": AgentText.forkTitle(title)]
        if let entry { body["at"] = entry }
        if let edited { body["edited"] = edited }
        body["expectedSession"] = session
        guard await run({ _ = try await $0.json("/api/agent/fork", method: "POST", body: body) }) else { return keep() }
        await loadProjects()
    }

    /// По имени сессии: только что начатой в списке проекта ещё нет.
    func rename(_ session: String, in folder: String, to title: String) async {
        await change("rename", ["session": session, "title": title.trimmingCharacters(in: .whitespacesAndNewlines), "folder": folder])
    }

    func togglePin(_ session: AgentSession, in folder: String) async {
        await change("mark", ["session": session.id, "mark": "pin", "on": !session.pinned, "folder": folder])
    }

    // MARK: - Удаление

    /// Сколько удалённое можно вернуть, как на сайте.
    private static let undoTime: Duration = .seconds(8)

    /// Удаляет сессии любых проектов; их можно вернуть. Открытую сервер держит, поэтому сначала её место занимает новая.
    func remove(_ sessions: [AgentSessionRef]) async {
        guard !sessions.isEmpty else { return }
        if sessions.contains(where: { $0.session == session && AgentText.sameFolder($0.folder, folder) }) {
            guard !busy, await run({ _ = try await $0.json("/api/agent/new", method: "POST", body: [:]) }) else { return }
            goHome()
        }
        // Строки уходят сразу; последнее слово — за списком, прочитанным после.
        parting += sessions
        projects = AgentProject.without(sessions, projects)
        let answer = await sendSessions("delete_sessions", sessions)
        parting.removeAll { sessions.contains($0) }
        let gone = sessions.filter { answer.done.contains($0.session) }
        if !gone.isEmpty {
            rooms.removeAll { room in gone.contains { $0.session == room.session } }
            // Удалённое одно за другим возвращается вместе, пока плашка на экране.
            removed += gone
            Haptics.success()
            removedTimer?.cancel()
            removedTimer = Task { [weak self] in
                try? await Task.sleep(for: Self.undoTime)
                if !Task.isCancelled { self?.removed = [] }
            }
        }
        if let reason = answer.failed.first {
            problem = answer.failed.count > 1 ? "Не удалось удалить: \(AgentText.sessions(answer.failed.count)). \(reason)" : reason
            Haptics.error()
        }
        await loadProjects()
    }

    func restoreRemoved() async {
        let sessions = removed
        guard !sessions.isEmpty else { return }
        removedTimer?.cancel()
        removed = []
        if let reason = await sendSessions("restore_sessions", sessions).failed.first {
            problem = reason
            Haptics.error()
        } else { Haptics.success() }
        await loadProjects()
    }

    /// Каждая сессия идёт сама по себе: какие прошли и почему не прошли остальные.
    private func sendSessions(_ path: String, _ sessions: [AgentSessionRef]) async -> (done: [String], failed: [String]) {
        var done: [String] = [], failed: [String] = []
        await run { api in
            let json = try await api.json("/api/agent/" + path, method: "POST", body: ["sessions": sessions.map(\.json)], timeout: 60)
            done = json["done"] as? [String] ?? []
            failed = (json["failed"] as? [[String: Any]] ?? []).compactMap { ChatConfig.text($0["error"]) }
        }
        return (done, failed)
    }

    /// Убирает проект из списков: его файлы и история остаются.
    func removeProject(_ place: String) async {
        var closed = false
        guard await run({ api in
            let json = try await api.json("/api/agent/remove_project", method: "POST",
                                          body: ["folder": place, "closeOpen": AgentText.sameFolder(place, folder)])
            closed = json["closed"] as? Bool ?? false
        }) else { return }
        projects.removeAll { AgentText.sameFolder($0.folder, place) }
        folders.removeAll { AgentText.sameFolder($0, place) }
        if closed, AgentText.sameFolder(folder, place) {
            folder = nil
            goHome()
            clear()
            // Состояние читается заново новым потоком.
            epoch += 1
        }
        await loadProjects()
    }

    private func change(_ path: String, _ body: [String: Any]) async {
        await run { _ = try await $0.json("/api/agent/" + path, method: "POST", body: body) }
        await loadProjects()
    }

    func browse(_ path: String?) async throws -> (path: String?, parent: String?, folders: [String]) {
        guard let api = app?.api else { throw APIError.unreachable }
        let json = try await api.json("/api/agent/browse" + (path.map { "?path=" + APIClient.pathSafe($0) } ?? ""), timeout: 30)
        return (ChatConfig.text(json["path"]), ChatConfig.text(json["parent"]), json["folders"] as? [String] ?? [])
    }

    // MARK: - Работа

    /// Файлы проекта для «@».
    func files(_ word: String) async -> [String] {
        guard ready, app?.preview == nil, let api = app?.api else { return [] }
        let json = try? await api.json("/api/agent/files?q=" + APIClient.pathSafe(word))
        return Array((json?["files"] as? [String] ?? []).prefix(8))
    }

    func loadSkills() async {
        guard ready, let session, app?.preview == nil, let api = app?.api else { return }
        let account = owner
        guard let response = try? await api.json("/api/agent/skills"), owner == account,
              self.session == session, !Task.isCancelled else { return }
        skills = (response["skills"] as? [[String: Any]] ?? []).compactMap {
            guard let name = ChatConfig.text($0["name"]) else { return nil }
            return SlashCommand(name, ChatConfig.text($0["description"]) ?? "Навык проекта", skill: true)
        }
    }

    func skill(_ command: SlashCommand, session: String) async {
        guard ready, self.session == session, !sending else { return }
        let key = draftKey, account = owner, text = draft
        sending = true
        defer { sending = false }
        let ok = await run { api in
            let skill = try await api.json("/api/agent/skill?name=" + APIClient.pathSafe(command.name))
            guard let version = ChatConfig.text(skill["version"]), account == owner, key == draftKey else {
                throw APIError(status: 409, message: "Навык или сессия изменились.")
            }
            _ = try await api.json("/api/agent/skill", method: "POST",
                body: ["session": session, "name": command.name, "version": version,
                       "arguments": command.argument, "approve": true])
        }
        if ok, draftKey == key, draft == text { draft = "" }
    }

    func rewind(_ item: AgentItem, conversation: Bool, files: Bool, expected: String) async {
        guard ready, !busy, item.rewind, session == expected else { return }
        let key = draftKey
        let ok = await run { api in
            _ = try await api.json("/api/agent/rewind", method: "POST",
                body: ["message": item.number, "conversation": conversation, "files": files, "expectedSession": expected])
        }
        guard key == draftKey, ok, conversation else { return }
        recover(item)
        await bringPictures(item.pictures)
    }

    /// Файл сообщения: скачивается с ПК и уходит в системное «Поделиться».
    func openFile(_ file: AgentGiven) async {
        guard !file.id.isEmpty, !fetching.contains(file.id) else { return }
        let files = FileManager.default, root = files.temporaryDirectory.appendingPathComponent("agent-files", isDirectory: true)
        if fetching.isEmpty { try? files.removeItem(at: root) }
        fetching.insert(file.id)
        defer { fetching.remove(file.id) }
        let place = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = place.appendingPathComponent(AgentText.fileName(file.name))
        let path = file.id.split(separator: "/").map { APIClient.pathSafe(String($0)) }.joined(separator: "/")
        let done = await run { api in
            try files.createDirectory(at: place, withIntermediateDirectories: true)
            try await api.download("/api/agent/attached/" + path, to: target, missing: "\(file.name): файла больше нет.",
                                   failed: "\(file.name): файл не загружен.")
        }
        if done { ChatShare.present(items: [target]) }
    }

    private func recover(_ item: AgentItem) {
        draft = [draft, AgentText.userWords(item.text)].filter { !$0.isEmpty }.joined(separator: "\n\n")
        for file in item.attachments where !file.id.isEmpty && !documents.contains(where: { $0.remote == file.id }) {
            documents.append(AgentDocument(name: file.name, remote: file.id))
        }
    }

    func exportConversation() {
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var html = "<!doctype html><html lang=\"ru\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><title>\(escape(title))</title>"
        html += "<style>body{font:17px/1.5 system-ui;max-width:42em;margin:2em auto;padding:0 1em}p{white-space:pre-wrap;overflow-wrap:anywhere}</style><h1>\(escape(title))</h1>"
        for item in feed.items where item.kind != "reasoning" {
            let role = item.kind == "user" ? "Вы" : item.isCall ? "Шаг" : "Агент"
            let words = item.isCall ? item.title : item.kind == "user" ? AgentText.userWords(item.text) : item.text
            let content = ([words] + item.attachments.map(\.name) + item.findings.map(\.words)).joined(separator: "\n")
            if !content.isEmpty { html += "<p><b>\(role)</b><br>\(escape(content))</p>" }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Selene-\(UUID().uuidString).html")
        do {
            try Data((html + "</html>").utf8).write(to: url, options: [.atomic, .completeFileProtection])
            ChatShare.present(items: [url])
        } catch { problem = "Не удалось подготовить файл." }
    }

    var canSend: Bool {
        ready && !sending && !tuning && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pictures.isEmpty || !documents.isEmpty)
    }

    /// Сообщение агенту. Во время работы оно встаёт в очередь харнеса.
    func send() async {
        guard canSend, let status else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = pictures, files = documents
        let key = draftKey
        sending = true
        defer { sending = false }
        let pinStyle = status.needsStyle(started: started)
        let done = await run { api in
            if pinStyle { _ = try await api.json("/api/agent/style", method: "POST", body: ["style": "classic"]) }
            var body: [String: Any] = ["text": text, "expectedSession": status.session]
            var ids: [String] = []
            for doc in files {
                guard draftKey == key, self.session == status.session else { throw CancellationError() }
                if let remote = doc.remote { ids.append(remote); continue }
                guard let file = doc.file else { throw APIError.unreachable }
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 1_073_741_824 else { throw APIError(status: 413, message: "Размер файла больше 1 ГБ.") }
                let reply = try await api.upload("/api/agent/attach?name=" + APIClient.pathSafe(doc.name),
                                                 contentType: "application/octet-stream", file: file)
                guard let id = ChatConfig.text(reply["id"]) else { throw APIError.unreachable }
                ids.append(id)
                if let index = documents.firstIndex(where: { $0.id == doc.id }) { documents[index].remote = id }
            }
            guard draftKey == key, self.session == status.session else { throw CancellationError() }
            if !ids.isEmpty { body["files"] = ids }
            if !sent.isEmpty {
                // Десяток фото — десятки миллисекунд, как раз пока убирается клавиатура.
                body["images"] = await Task.detached(priority: .userInitiated) {
                    sent.enumerated().map { ["name": "картинка-\($0.offset + 1)", "data": $0.element.data.base64EncodedString()] }
                }.value
                guard draftKey == key, self.session == status.session else { throw CancellationError() }
            }
            _ = try await api.json("/api/agent/message", method: "POST", body: body, timeout: sent.isEmpty ? 25 : 120)
        }
        guard done else { return }
        // Пока сообщение уходило, могли дописать новое или сменить сессию.
        if key == draftKey, draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
        documents.removeAll { item in files.contains { $0.id == item.id } }
        pictures.removeAll { item in sent.contains { $0.id == item.id } }
    }

    /// Останавливает ход. Очередь сначала возвращается в поле: иначе она ушла бы сразу после остановки. Её картинки
    /// скачиваются уже потом — «Стоп» их не ждёт.
    func stop() async {
        guard let status else { return }
        var blobs: [String] = []
        for item in status.queued { blobs += await takeBack(item, session: status.session) }
        await run { _ = try await $0.json("/api/agent/stop", method: "POST", body: ["expectedSession": status.session]) }
        await bringPictures(blobs)
    }

    /// Сообщение из очереди — обратно в поле вместе с картинками.
    func withdraw(_ item: AgentItem) async {
        guard let session else { return }
        await bringPictures(await takeBack(item, session: session))
    }

    /// Слова сообщения из очереди — обратно в поле. Возвращает имена его картинок.
    private func takeBack(_ item: AgentItem, session: String) async -> [String] {
        guard await run({ _ = try await $0.json("/api/agent/withdraw", method: "POST", body: ["message": item.number, "expectedSession": session]) })
        else { return [] }
        guard self.session == session else { return [] }
        recover(item)
        return item.pictures
    }

    /// Картинки вернувшихся сообщений — в поле: скачиваются разом, встают по порядку.
    private func bringPictures(_ blobs: [String]) async {
        guard !blobs.isEmpty else { return }
        let key = draftKey
        let loads = blobs.map { blob in Task { await picture(blob) } }
        var found: [Data] = []
        for load in loads {
            if let data = await load.value { found.append(data) }
        }
        // Пока они шли, сессию могли сменить: в чужое поле картинки не попадают.
        guard key == draftKey else { return }
        let fits = found.prefix(max(0, Self.pictureLimit - pictures.count))
        pictures += fits.map { AgentPicture(data: $0) }
        if fits.count < blobs.count { problem = "Вернулись не все картинки: \(fits.count) из \(blobs.count)." }
    }

    @discardableResult
    func answer(_ card: AgentCard, approve: Bool) async -> Bool {
        await run {
            _ = try await $0.json("/api/agent/answer", method: "POST",
                                  body: ["reply": card.reply, "index": card.index, "approve": approve, "words": ""])
        }
    }

    @discardableResult
    func reply(_ item: AgentItem, _ answers: [AgentReply]) async -> Bool {
        let place = replyKey(item)
        let done = await run {
            _ = try await $0.json("/api/agent/reply", method: "POST",
                                  body: ["reply": item.call.reply, "index": item.call.index, "answers": answers.map(\.json)])
        }
        if done { replies[place] = nil }
        return done
    }

    func replyKey(_ item: AgentItem) -> String { (session ?? "") + "|" + item.id }

    /// Модель и усилие — по одному: какие уровни есть у модели, говорит только её собственный статус.
    func choose(model: String? = nil, effort: String? = nil) async {
        guard ready, !busy, !tuning else { return }
        tuning = true
        defer { tuning = false }
        let done = await run { api in
            if let model { _ = try await api.json("/api/agent/model", method: "POST", body: ["model": model]) }
            if let effort { _ = try await api.json("/api/agent/effort", method: "POST", body: ["effort": effort]) }
        }
        guard done, let model = model ?? status?.model else { return }
        app?.rememberAgentModel(model)
        UserDefaults.standard.set(["model": model, "effort": effort ?? ""], forKey: Self.choiceKey)
    }

    /// Новая сессия: модель по умолчанию, а пока её не назначили — последняя выбранная здесь.
    private func restoreChoice() async {
        let saved = UserDefaults.standard.dictionary(forKey: Self.choiceKey) as? [String: String]
        let last = saved?["model"].map { Preferred(model: $0, effort: saved?["effort"] ?? "") }
        guard !started, let status, let wish = preferred ?? last, status.models.contains(wish.model) else { return }
        let model = wish.model, effort = wish.effort.isEmpty ? nil : wish.effort
        guard model != status.model || (effort != nil && effort != status.effort) else { return }
        await choose(model: model == status.model ? nil : model, effort: effort)
    }

    func canContinue(_ item: AgentItem) -> Bool {
        feed.items.last(where: { $0.kind != "note" })?.id == item.id
    }

    func resumeTurn() async {
        guard ready, !busy, let session else { return }
        await run { _ = try await $0.json("/api/agent/go_on", method: "POST", body: ["expectedSession": session]) }
    }

    @discardableResult
    func compact(focus: String = "") async -> Bool {
        guard ready, !busy, status?.compacting != true, let session else { return false }
        return await run {
            _ = try await $0.json("/api/agent/compact", method: "POST", body: ["focus": focus, "expectedSession": session], timeout: 60)
        }
    }

    /// Модель начинает с пустого разговора, сессия и правила проекта остаются.
    func clearContext() async {
        guard ready, !busy, let session else { return }
        await run { _ = try await $0.json("/api/agent/fresh", method: "POST", body: ["expectedSession": session]) }
    }

    func undo(force: Bool) async { await run { _ = try await $0.json("/api/agent/undo", method: "POST", body: ["force": force], timeout: 60) } }

    func stopJob(_ job: AgentJob) async { await run { _ = try await $0.json("/api/agent/background_stop", method: "POST", body: ["id": job.id]) } }

    func picture(_ blob: String) async -> Data? {
        if app?.preview != nil, blob == "preview.beacon" { return UIImage(named: "StudioBeacon")?.pngData() }
        guard let app else { return nil }
        // Картинка названа по содержимому и не меняется: второй раз она не скачивается.
        return try? await app.storedPicture("agent-" + blob) { try await $0.data("/api/agent/picture/" + APIClient.pathSafe(blob)) }
    }

    @discardableResult
    private func run(_ work: (APIClient) async throws -> Void) async -> Bool {
        guard app?.preview == nil, let api = app?.api else { return false }
        let owner = owner
        problem = nil
        do {
            try await work(api)
            return owner == self.owner
        } catch {
            if owner == self.owner { fail(error, "Не удалось выполнить действие.") }
            return false
        }
    }

    private func fail(_ error: Error, _ fallback: String) {
        guard !(error is CancellationError) else { return }
        problem = (error as? APIError)?.message ?? fallback
        Haptics.error()
    }

    // MARK: - Снимки

    /// Длинная вымышленная сессия, которая приходит не сразу, — для проверки перехода.
    private func openSample(_ folder: String, _ session: String?) async -> Bool {
        guard let session else {
            (entering, leavingSession) = (true, nil)
            receive(["type": "snapshot", "items": [[String: Any]](),
                     "status": ["folder": folder, "session": "new", "model": "claude-opus-5-6", "models": ["claude-opus-5-6"]] as [String: Any]])
            return true
        }
        turn(to: session, in: folder)
        home = false
        guard loading else { return true }
        try? await Task.sleep(for: .milliseconds(120))
        let items = (1...24).flatMap { turn -> [[String: Any]] in
            [["id": "u\(turn)", "kind": "user", "text": "Вопрос \(turn)"],
             ["id": "t\(turn).0", "kind": "text", "text": "Ответ \(turn).\n\n- первый пункт\n- второй пункт с `кодом`\n\nИ абзац с **важными** словами, чтобы строка перенеслась."],
             ["id": "e\(turn)", "kind": "end", "text": "Готово.", "turn": turn]]
        }
        let status: [String: Any] = ["folder": folder, "session": session, "model": "claude-opus-5-6", "models": ["claude-opus-5-6"]]
        let update: [String: Any] = ["type": "snapshot", "status": status, "items": items]
        let ready = await Self.prepare(update, from: feed, words: [:])
        await calm()
        receive(update, ready: ready)
        flush()
        return true
    }

    /// Вымышленная сессия для `--preview=agent…`.
    func showSample(_ scene: PreviewScene) {
        home = scene == .agentSessions
        let folder = "D:\\projects\\Заметки"
        projects = [["folder": folder, "sessions": [
            ["name": "s1", "title": "Поправить поиск по заметкам", "changedMs": 1_700_000_300_000.0, "pinned": true],
            ["name": "s2", "title": "Тёмная тема", "changedMs": 1_700_000_200_000.0]]] as [String: Any],
                    ["folder": "D:\\projects\\Погода", "sessions": [["name": "s3", "title": "График температуры", "changedMs": 1_700_000_100_000.0]]]]
            .compactMap(AgentProject.init)
        let diff: [String: Any] = ["files": [["path": "src/search.ts", "what": "changed", "added": 2, "removed": 1,
                                              "rows": [[12, "-", "const found = notes.filter(match)"], [12, "+", "const words = split(query)"],
                                                       [13, "+", "const found = notes.filter(note => matches(note, words))"]] as [[Any]]] as [String: Any]]]
        let status: [String: Any] = ["folder": folder, "session": "s1", "busy": true, "model": "claude-opus-5-6", "effort": "high",
                                     "models": ["claude-opus-5-6"], "efforts": ["low", "medium", "high"], "context": 48_000, "contextWindow": 200_000,
                                     "branch": "main", "busyMs": 252_000]
        known = true
        if ProcessInfo.processInfo.arguments.contains("--sample-art") {
            var art = status
            art["busy"] = false
            receive(["type": "snapshot", "status": art, "items": [
                ["id": "u1", "kind": "user", "text": "Иллюстрация обложки"],
                ["id": "c2.0", "kind": "call", "name": "make_image", "state": "ok", "pictures": [["blob": "preview.beacon"]]],
                ["id": "e3", "kind": "end", "text": "Готово.", "turn": 1],
            ] as [[String: Any]]])
            flush()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--sample-visual") {
            var drawn = status
            drawn["busy"] = false
            let page = "<div class=\"visual-stage\"><svg viewBox=\"0 0 300 120\"><path id=\"wave\" fill=\"none\" stroke=\"var(--accent)\" stroke-width=\"3\"/></svg></div>"
                + "<div class=\"visual-controls\"><label>Частота</label><input type=\"range\" min=\"1\" max=\"8\" value=\"3\" id=\"rate\"></div>"
                + "<script>const draw=()=>{let d='';for(let x=0;x<=300;x+=2)d+=(x?'L':'M')+x+' '+(60-45*Math.sin(x/300*6.28*rate.value));wave.setAttribute('d',d)};rate.oninput=draw;draw()</script>"
            receive(["type": "snapshot", "status": drawn, "items": [
                ["id": "u1", "kind": "user", "text": "Покажи синусоиду"],
                ["id": "t2.0", "kind": "text", "text": "Первый вариант.\n\n```visualize id=wave Синусоида\n" + page + "\n```"],
                ["id": "e3", "kind": "end", "text": "Готово.", "turn": 1],
                ["id": "u4", "kind": "user", "text": "Добавь частоту"],
                ["id": "t5.0", "kind": "text", "text": "Ползунок меняет частоту.\n\n```visualize id=wave Синусоида\n" + page + "\n<!-- 2 -->\n```"],
                ["id": "e6", "kind": "end", "text": "Готово.", "turn": 2],
            ] as [[String: Any]]])
            flush()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--sample-compaction") {
            var squeeze = status
            squeeze["compacting"] = true
            let said: [[String: Any]] = [
                ["id": "u1", "kind": "user", "text": "Поиск находит заметку, только если слова идут подряд. Исправь"],
                ["id": "t2.0", "kind": "text", "text": "Теперь слова ищутся по отдельности и в любом порядке. Тесты прошли."],
                ["id": "e3", "kind": "end", "text": "Готово.", "turn": 1],
            ]
            receive(["type": "snapshot", "status": squeeze, "items": said, "contextSamples": [["offset": 2, "total": 79_238]]])
            flush()
            Task {
                try? await Task.sleep(for: .seconds(9))
                receive(["type": "items", "items": [["id": "s4", "kind": "summary", "text": "Поиск по заметкам исправлен: слова ищутся по отдельности."]]])
                squeeze["compacting"] = false
                squeeze["busy"] = false
                receive(["type": "status", "status": squeeze])
                try? await Task.sleep(for: .seconds(1.5))
                receive(["type": "items", "items": [["id": "n5", "kind": "note", "text": "Можно продолжать."]], "contextSamples": [["offset": 4, "total": 12_345]]])
            }
            return
        }
        if scene == .agentTrust {
            question = AgentQuestion(["folder": "D:\\projects\\Погода", "trusted": false, "instructions": "# Правила\n\n- Тесты: npm test\n- Не трогать папку data"])
        }
        if scene == .agentStart {
            var fresh = status
            fresh["busy"] = false
            fresh["session"] = "s9"
            receive(["type": "snapshot", "status": fresh, "items": [[String: Any]]()])
            return
        }
        if scene == .agentLive || scene == .agentModel {
            var live = status
            live["busy"] = scene == .agentLive
            live["models"] = ["qwen4-35b-a3b", "gpt-6.1-sol", "claude-code/claude-opus-5-6", "claude-code/claude-sonnet-5-6", "claude-opus-5-6"]
            live["providers"] = ["qwen4-35b-a3b": "local", "gpt-6.1-sol": "chatgpt", "claude-code/claude-opus-5-6": "claude_code",
                                 "claude-code/claude-sonnet-5-6": "claude_code", "claude-opus-5-6": "claude"]
            live["queued"] = scene == .agentLive ? [["id": "u9", "kind": "user", "text": "И обнови описание в README"]] : [[String: Any]]()
            live["background"] = scene == .agentLive ? [["id": 1, "command": "npm run dev", "running": true]] : [[String: Any]]()
            receive(["type": "snapshot", "status": live, "outputs": ["c4.0": "✓ находит слова вразбивку\n✓ не зависит от порядка\n✓ ищет без учёта регистра\n"], "items": [
                ["id": "u1", "kind": "user", "text": "Поиск находит заметку, только если слова идут подряд. Исправь"],
                ["id": "t2.0", "kind": "text", "text": "Посмотрю, как устроен поиск, и поправлю сравнение слов."],
                ["id": "c3.0", "kind": "call", "name": "edit_file", "target": "src/search.ts", "state": "ok", "diff": diff],
                ["id": "c4.0", "kind": "call", "name": "run_command", "command": "npm test", "note": "Проверка поиска", "state": scene == .agentLive ? "run" : "ok"],
            ] as [[String: Any]]])
            return
        }
        receive(["type": "snapshot", "status": status, "live": "", "items": [
            ["id": "u1", "kind": "user", "text": "Поиск находит заметку, только если слова идут подряд. Исправь"],
            ["id": "c2.0", "kind": "call", "name": "read_file", "target": "src/search.ts", "state": "ok"],
            ["id": "c3.0", "kind": "call", "name": "edit_file", "target": "src/search.ts", "state": "ok", "diff": diff],
            ["id": "c4.0", "kind": "call", "name": "run_command", "command": "npm test", "state": "ok", "output": "Код выхода: 0 · 3,1 с\n12 passed"],
            ["id": "t5.0", "kind": "text", "text": "Теперь слова ищутся по отдельности и в любом порядке. Тесты прошли."],
            ["id": "e6", "kind": "end", "text": "Готово.", "turn": 1, "changes": diff],
            ["id": "u7", "kind": "user", "text": "Добавь подсветку найденного"],
            ["id": "c8.0", "kind": "question", "state": "run", "questions": [["question": "Чем выделять найденные слова?", "multiSelect": false,
              "options": [["label": "Цветом фона", "description": "Заметно в длинном тексте"], ["label": "Жирным", "description": ""]]] as [String: Any]]],
        ] as [[String: Any]]])
        flush()
    }

    // MARK: - Черновики

    /// Недописанное — своё у каждой сессии и переживает перезапуск.
    private func switchDraft() {
        guard let status = feed.status else { return }
        let key = status.folder + "|" + status.session
        guard key != draftKey else { return }
        let first = draftKey.isEmpty && !draft.isEmpty
        draftKey = key
        pictures = []
        documents = []
        skills = []
        if first { keepDraft() } else { draft = Self.drafts.first { $0["key"] == key }?["text"] ?? "" }
    }

    private static var drafts: [[String: String]] {
        UserDefaults.standard.array(forKey: draftsKey) as? [[String: String]] ?? []
    }

    private func keepDraft() {
        guard !draftKey.isEmpty, app?.preview == nil else { return }
        var list = Self.drafts.filter { $0["key"] != draftKey }
        if !draft.isEmpty { list.append(["key": draftKey, "text": draft]) }
        UserDefaults.standard.set(Array(list.suffix(30)), forKey: Self.draftsKey)
    }
}
