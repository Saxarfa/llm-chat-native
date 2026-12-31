import Foundation
import Observation
import UIKit

/// Состояние приложения: адрес ПК, вход, список диалогов.
enum MainScreen: Equatable {
    case chat, studio, recents, agent, workspace
}

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching, needsServer, needsLogin, offline, ready
    }

    var phase: Phase = .launching
    var serverURL: URL? {
        didSet {
            guard serverURL != oldValue, user != nil else { return }
            restorePanel()
            openCache()
        }
    }
    var user: User? {
        didSet {
            guard user?.id != oldValue?.id else { return }
            if oldValue != nil {
                for task in artLoads.values { task.cancel() }
                artLoads = [:]
                ImageStore.clear()
            }
            restorePanel()
            openDrafts()
            openCache()
        }
    }
    var chats: [ChatSummary] = []
    var chatsLoading = false
    var chatsError: String?
    var folders: [ChatFolder] = []
    /// Папка, которую сейчас называют или удаляют (`SessionOverlays`).
    var folderEdit: FolderEdit?
    var folderDelete: ChatFolder?
    /// Только что удалённая сессия: восемь секунд её можно вернуть.
    var undoDelete: ChatSummary?
    @ObservationIgnored var undoTask: Task<Void, Never>?
    /// Растёт с событием `chat_trash_updated`: открытая корзина перечитывает список.
    var trashRevision = 0
    /// Сообщение, к которому лента подойдёт после открытия найденного.
    var searchTarget: SearchTarget?
    /// Ошибка действия над чатом в шторке (переименование, закрепление, удаление).
    var chatsNotice: String?
    var activeChatID: String? {
        didSet {
            guard oldValue != activeChatID else { return }
            noteAnswering()
            // Правка относится к сообщению прежней сессии.
            if editing != nil { editing = nil }
            // Новая сессия начинается с модели по умолчанию, как на сайте (`newChat`).
            if activeChatID == nil { draftModel = "" }
            #if DEBUG
            HitchMeter.shared.mark("open:" + (activeChatID ?? "new"))
            #endif
            // Ушли из сессии «Инкогнито» — она закрывается на сервере и больше не открывается (как на сайте).
            if let old = oldValue, chats.first(where: { $0.id == old })?.temporary == true {
                closeTemporary(old)
                incognito = false
            }
            markSeen()
        }
    }
    /// «Инкогнито» для новой сессии: первый вопрос создаст временную сессию сервера,
    /// которая не попадает в историю, память и поиск (`POST /api/temporary-chats`).
    var incognito = false
    /// Сессии, ответ в которых пришёл, пока их не открывали: синяя точка в шторке и «Недавних».
    var unread: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AppModel.unreadKey) ?? []) {
        didSet {
            guard preview == nil, unread != oldValue else { return }
            UserDefaults.standard.set(Array(unread), forKey: AppModel.unreadKey)
        }
    }

    enum ThreadState: Equatable {
        case idle, loading, loaded, failed(String)
    }

    /// Лента открытого чата.
    var thread: [FeedMessage] = []
    var threadState: ThreadState = .idle
    /// Чей это `thread`: пока не совпал с `activeChatID`, лента показывает загрузку.
    var threadChatID: String?

    /// Идущий ответ модели в чате: этап, флаги, картинки. Текст приходит целиком с каждым событием сервера,
    /// но хранится не здесь, а в `content` (`LiveText`): он меняется ~30 раз в секунду, и, лежи он в `lives`,
    /// каждый шаг вывода пересчитывал бы всё, что читает `lives`, — ленту целиком и поле ввода (аудит 20.11.2026).
    struct LiveState: Equatable {
        var phase = "Обработка запроса…"
        /// Показанный текст, его разметка и рассуждения. Объект общий у всех копий этого состояния,
        /// поэтому новый текст не меняет само состояние в `lives`.
        let content = LiveText()
        var text: String {
            get { content.text }
            nonmutating set { content.text = newValue }
        }
        var blocks: [MarkdownBlock] {
            get { content.blocks }
            nonmutating set { content.blocks = newValue }
        }
        var reasoning: String {
            get { content.reasoning }
            nonmutating set { content.reasoning = newValue }
        }
        var isThinking = false
        var stopping = false
        /// Запрос на отправку ещё не подтверждён сервером.
        var sending = false
        var panelChoice: PanelEntry?
        /// Вопрос, показанный в ленте до ответа сервера.
        var pendingUserID: String?
        /// Картинки, которые модель создаёт в этом ответе. Ход рисования — тоже в `content`: он меняется каждую секунду.
        var arts: [FeedArt] {
            get { content.arts }
            nonmutating set { if newValue != content.arts { content.arts = newValue } }
        }
        /// Ответ, который перегенерируется: в ленте его временно заменяет живая строка.
        var replacingID: String?
    }

    /// Ответы, которые сейчас пишутся, по id чата.
    var lives: [String: LiveState] = [:] { didSet { noteAnswering() } }
    /// В открытой сессии модель отвечает. Отдельно от `lives`: тот меняется с каждым этапом ответа, а этот признак читают
    /// действия под каждым сообщением.
    private(set) var answering = false

    private func noteAnswering() {
        let now = activeChatID.map { lives[$0] != nil } ?? false
        if now != answering { answering = now }
    }
    /// Ответ дописан, но сохранённое сообщение ещё не пришло в ленту: до тех пор лента показывает его
    /// на месте живого. Иначе на этот промежуток ответ пропадал, лента укорачивалась на всю его высоту,
    /// и читающего начало выбрасывало в другую часть чата (замечание 18.11.2026).
    var settling: [String: LiveState] = [:]
    /// Ошибка отправки или генерации — показывается над полем ввода.
    var sendError: String?
    var models: [ModelOption] = []
    var modelsLoading = false
    var panel = PanelPreferences()
    var recentModels: [String] = []
    /// «Мои модели» — короткие списки чата и «Агента».
    var chatShelf = ModelShelf()
    var agentShelf = ModelShelf()
    var agentRecent: [String] = []
    /// Быстрые режимы живут только в памяти; пустой ключ — до первого вопроса.
    var panelChoices: [String: PanelEntry] = [:]
    var catalogSpecs: [String: PanelSpecs] = [:]
    /// Модель, выбранная для новой сессии до первого вопроса; пусто — модель по умолчанию, общая с сайтом.
    var draftModel = ""
    var settings = ServerSettings() {
        // Метка описывает настройки ровно такими, какими их прислал ПК.
        didSet { settingsTag = nil }
    }
    /// Правки настроек, которых ПК ещё не подтвердил, по порядку, и настройки без них (`changeSettings`).
    @ObservationIgnored var settingsEdits: [SettingsEdit] = []
    @ObservationIgnored var settingsBase: ServerSettings?
    @ObservationIgnored var settingsTail: Task<Void, Error>?
    /// Растёт с каждой принятой правкой: ответ, начатый до неё, перечитывается.
    @ObservationIgnored var settingsRevision = 0
    /// Чьи это правки: своё же событие с ПК не нужно.
    @ObservationIgnored let settingsTab = "ios_" + UUID().uuidString.lowercased()
    /// Метка настроек, уже записанных в снимок входа, и отложенная запись.
    @ObservationIgnored var settingsKept: String?
    @ObservationIgnored var settingsKeeping: Task<Void, Never>?
    /// Неотправленные тексты и вложения сессий (`composerText`, `draftAttachments`).
    @ObservationIgnored let drafts = ComposerDrafts()
    /// Вложения этого черновика ещё готовятся: другим сессиям отправку это не запирает.
    var attachmentsBusy: Bool { AttachmentLoads.shared.busy(draftKey) }
    /// Модель, соединение с которой уже открыто заранее (`warmModel`).
    @ObservationIgnored var warmed = (model: "", at: Date.distantPast)
    /// Картинка, открытая на весь экран.
    var viewer: ViewerItem?
    /// Своё сообщение, которое сейчас правится в поле ввода.
    var editing: FeedMessage? {
        didSet { if editing?.id != oldValue?.id { editingText = editing.map { SelectedText.words($0.text) } ?? "" } }
    }
    /// Текст правки: черновик сессии на это время остаётся нетронутым.
    var editingText = ""
    /// Параметры открытых чатов: веб-поиск и базы знаний (меню «+» у поля ввода), ветка.
    var chatMeta: [String: ChatMeta] = [:]
    /// Выбранное в сессиях, чего ПК ещё не подтвердил (`saveOverrides`).
    var overridesLines: [String: OverridesLine] = [:]
    /// Параметры нового чата до первой отправки.
    var draftOverrides: [String: Any] = [:]
    /// Сколько контекста модели занимает чат (по id чата).
    var contextUsage: [String: ContextUsage] = [:]
    /// Где сейчас сжимается переписка и сколько кусков готово (по id чата).
    var compacting: [String: CompactProgress] = [:]
    /// Заметки и закрепления открывавшихся сессий (по id чата).
    var contextInfos: [String: CompactInfo] = [:]
    /// Растёт, когда выжимка появилась или убрана: окно «Контекст» перечитывает её.
    var summaryRevision = 0
    /// Вопросы, отправленные, пока модель ещё отвечала, и не ушедшие (по id чата). Лежат и на диске, рядом с черновиком.
    var queued: [String: [QueuedMessage]] = [:] {
        didSet { keepQuestions(Set(oldValue.keys).union(queued.keys).filter { oldValue[$0] != queued[$0] }) }
    }
    /// Вопросы, которые сейчас уходят на ПК: до его ответа они тоже на диске.
    @ObservationIgnored var outgoing: [String: QueuedMessage] = [:] {
        didSet { keepQuestions(Set(oldValue.keys).union(outgoing.keys).filter { oldValue[$0] != outgoing[$0] }) }
    }
    /// Принятые ПК вопросы с вложениями, которых ещё нет в истории: фото для ленты берутся отсюда (`attachmentSource`).
    @ObservationIgnored var delivered: [String: QueuedMessage] = [:]
    /// С какого времени вывод ответа ждёт конца хода шторки.
    @ObservationIgnored var revealHeld: Date?
    /// Запросы этих вопросов: «Стоп» отзывает и ещё не дошедший.
    @ObservationIgnored var posts: [String: PostLink] = [:]
    /// Сессии, где вопрос ждёт, пока переписка телефона дойдёт до ПК.
    @ObservationIgnored var handing: Set<String> = []
    /// Сессии, которые есть на ПК, — по последнему списку от него; `nil` — списка ещё не было.
    @ObservationIgnored var serverChats: Set<String>?
    /// Сессии, которые разошлись с ПК и живут под новым именем: прежнее → новое (`actualID`).
    @ObservationIgnored var renamed: [String: String] = [:]
    /// Ошибка сохранения параметров или настроек.
    var settingsNotice: String?
    /// Идёт смена ветки или варианта ответа: кнопки под ответами недоступны.
    var branchBusy = false
    /// Сообщение, удаление которого ждёт подтверждения.
    var pendingDelete: FeedMessage?
    /// Растут с событиями `memory_updated` / `knowledge_updated` — открытые окна перечитывают данные.
    var presetRevision = 0
    var memoryRevision = 0
    var knowledgeRevision = 0
    /// Базы знаний аккаунта (для выбора в «Параметрах чата»).
    var knowledgeLibraries: [KnowledgeLibrary] = []
    /// Последнее удалённое из баз знаний: его можно вернуть.
    var knowledgeUndo: KnowledgeUndo?
    /// Что открыто справа от шторки: чат или студия картинок.
    var screen: MainScreen = .chat {
        didSet { if screen != oldValue { markSeen() } }
    }
    /// Тема (Настройки → Внешний вид). В режиме снимков не сохраняется.
    var appearance: Appearance = .dark {
        didSet {
            guard preview == nil else { return }
            UserDefaults.standard.set(appearance.rawValue, forKey: Appearance.key)
        }
    }
    /// Тактильный отклик (Настройки → Приложение).
    var haptics = true {
        didSet {
            guard preview == nil else { return }
            UserDefaults.standard.set(haptics, forKey: Haptics.key)
        }
    }
    /// Отклик при выводе ответа (Настройки → Приложение): лёгкие толчки по мере появления текста.
    var streamHaptics = true {
        didSet {
            guard preview == nil else { return }
            UserDefaults.standard.set(streamHaptics, forKey: Haptics.streamKey)
        }
    }
    /// Студия картинок; своё наблюдаемое состояние.
    @ObservationIgnored let studio = StudioModel()
    /// «Агент» ПК; своё наблюдаемое состояние.
    @ObservationIgnored let agent = AgentModel()
    /// Модели на самом iPhone (этап 8); своё наблюдаемое состояние.
    @ObservationIgnored let phone = PhoneModels()
    /// Сообщения чатов в том виде, как их хранит сервер: ответ модели телефона
    /// дописывается к ним и уходит на ПК целиком (`PUT /api/chats/{id}`).
    @ObservationIgnored var rawChats: [String: RawChat] = [:]
    /// Чаты, где сейчас отвечает модель телефона (и готовится ответить), и что именно она делает.
    @ObservationIgnored var phoneRuns: Set<String> = []
    @ObservationIgnored var phoneTasks: [String: PhoneTask] = [:]
    /// Чаты, которые ждут, пока другая модель телефона допишет свой ответ.
    @ObservationIgnored var phoneWaiting: Set<String> = []
    /// Отправка сессии на ПК: у каждой — одна за раз.
    @ObservationIgnored var uploads: [String: Task<PushResult, Never>] = [:]
    /// Сессии, удалённые посреди отправки: на ПК их тоже не должно остаться.
    @ObservationIgnored var dropped: Set<String> = []
    /// Вопросы из очереди сессии, которая так и не началась: вернутся в поле.
    @ObservationIgnored var orphans: [QueuedMessage] = []
    /// Работа модели телефона между ответами: сжатие заранее, название, чтение нового начала. Вопрос её прерывает.
    @ObservationIgnored var phoneIdle: Task<Void, Never>?
    /// Готовые куски прерванного сжатия (по чату и отпечатку): второй раз не пишутся.
    @ObservationIgnored var summaryDrafts: [String: [String: PhoneSummary.Block]] = [:]
    /// Сбор сведений к вопросу (поиск, чтение страниц): «Стоп» прерывает и его.
    @ObservationIgnored var phoneFinding: [String: Task<PhoneFindings, Never>] = [:]
    /// ПК не ответил при запуске: работают только модели телефона и их чаты (этап 8.2).
    var offline = false
    /// Чаты телефона и снимок входа на самом телефоне.
    @ObservationIgnored private(set) var store: PhoneStore
    /// Последние ответы ПК на диске — для запуска и первого открытия без ожидания (`WarmStart.swift`).
    @ObservationIgnored let cache: SiteCache
    /// С прошлого раза на экране приложение уходило в фон: соединение могло умереть (`resumed`).
    @ObservationIgnored var slept = false
    /// Поток событий и загрузка списков уже запущены (`startSession`).
    @ObservationIgnored var sessionStarted = false
    @ObservationIgnored var chatsCheckedAt = Date.distantPast
    /// Метка настроек, пришедших с ПК: по ней он отвечает «без изменений». Любая правка её снимает (`settings`).
    @ObservationIgnored var settingsTag: String?
    /// Палец на нижней панели разделов.
    @ObservationIgnored let sections = SectionTouch()
    @ObservationIgnored var reconnectTask: Task<Void, Never>?
    @ObservationIgnored var syncing = false

    /// Отправка вопроса: `attempt` называет её серверу, когда «Стоп» нажали раньше, чем она дошла.
    struct PostLink {
        let attempt: String
        let task: Task<[String: Any], Error>
    }

    struct RawChat {
        var messages: [[String: Any]]
        var updatedAt: Double
        var title: String? = nil
    }

    let preview: PreviewScene?
    @ObservationIgnored var api: APIClient?
    /// Уже открывавшиеся чаты показываются сразу, пока идёт обновление с сервера.
    @ObservationIgnored var threadCache: [String: [FeedMessage]] = [:]
    /// Последние открытые сессии, новые — в конце: по ним `trimCaches` решает, чьи ленты держать в памяти.
    @ObservationIgnored var recentChatIDs: [String] = []
    /// Картинки модели, которые сейчас качаются: одна загрузка на арт, сколько бы мест её ни ждало.
    @ObservationIgnored var artLoads: [String: Task<UIImage, Error>] = [:]
    @ObservationIgnored var chatSync = ChatSync()
    /// Очередь ждёт сверки кэша с сервером после возврата в сессию.
    var checkingThread: [String: UUID] = [:]
    @ObservationIgnored var modelRead = UUID()
    @ObservationIgnored var settingsRead = UUID()
    @ObservationIgnored var chatsRead = UUID()
    @ObservationIgnored var eventsTask: Task<Void, Never>?
    @ObservationIgnored var eventsConnectedOnce = false
    /// Последний текст потока; в `lives` переносится не чаще нескольких раз в секунду.
    @ObservationIgnored var liveRaw: [String: (text: String, reasoning: String)] = [:]
    @ObservationIgnored var liveFlushScheduled = false
    /// Ответ закончен на сервере, но лента ещё дописывает его последний кусок.
    @ObservationIgnored var pendingFinish: [String: (chat: [String: Any]?, notify: Bool, here: Bool)] = [:]
    @ObservationIgnored var lastEventAt: [String: Date] = [:]
    @ObservationIgnored var watching: [String: UUID] = [:]
    /// Сессии, в которых ответ запросили с этого телефона: только их готовый ответ отмечается
    /// непрочитанным (ответы, начатые на сайте, точку не ставят).
    @ObservationIgnored var askedHere: Set<String> = []

    static let unreadKey = "unread_chats"

    private static let serverKey = "server_url"
    private static let tokenKey = "token"
    /// Папка `SiteCache` прошлого раза: её чтение начинается вместе с запуском.
    static let placeKey = "site_place"

    /// `store` и `cache` — свои хранилища в тестах, вместо папок приложения.
    init(preview: PreviewScene? = PreviewScene.current, store: PhoneStore? = nil, cache: SiteCache? = nil) {
        self.preview = preview
        self.cache = cache ?? SiteCache(root: preview == nil && store == nil ? SiteCache.defaultRoot : nil)
        if let store {
            self.store = store
        } else if preview == nil, let saved = UserDefaults.standard.string(forKey: Self.serverKey),
                  let server = APIClient.normalize(saved) {
            self.store = PhoneStore.open(server: server, previous: server)
        } else {
            self.store = PhoneStore(folder: nil)
        }
        studio.app = self
        agent.app = self
        phone.app = self
        sections.app = self
        appearance = preview?.appearance ?? Appearance.saved
        haptics = preview == nil ? Haptics.enabled : true
        streamHaptics = preview == nil ? Haptics.streamSetting : true
        if preview == nil, store == nil, let place = UserDefaults.standard.string(forKey: Self.placeKey) { warmCache(place) }
    }

    /// Модели для выбора: с ПК и с самого телефона.
    var allModels: [ModelOption] { models + phone.options }

    var activeChat: ChatSummary? {
        // Один раз: чтение внутри перебора было бы наблюдаемым на каждой сессии списка.
        guard let id = activeChatID else { return nil }
        return chats.first { $0.id == id }
    }

    /// Сессии для шторки, «Недавних» и поиска — без временной («Инкогнито»).
    var listedChats: [ChatSummary] {
        chats.filter { !$0.temporary }
    }

    /// Открыта сессия «Инкогнито» или новая сессия в этом режиме.
    var incognitoMode: Bool {
        activeChatID == nil ? incognito : activeChat?.temporary == true
    }

    /// Адрес без схемы — для подписи на экране входа.
    var serverLabel: String {
        guard let url = serverURL, let host = url.host else { return "" }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    func bootstrap() async {
        if let preview {
            applyPreview(preview)
            return
        }
        guard let saved = UserDefaults.standard.string(forKey: Self.serverKey),
              let url = APIClient.normalize(saved) else {
            phase = .needsServer
            return
        }
        serverURL = url
        // Система подняла приложение до первой разблокировки телефона: адреса тогда не было, и сессии остались бы только в памяти.
        if !store.saves { store = PhoneStore.open(server: url, previous: url) }
        guard let token = Keychain.get(Self.tokenKey), !token.isEmpty else {
            api = APIClient(baseURL: url)
            phase = .needsLogin
            return
        }
        api = APIClient(baseURL: url, token: token)
        await restoreSession()
    }

    /// Проверяет сохранённый вход; сервер заодно выдаёт свежий токен.
    func restoreSession() async {
        guard let api else {
            phase = .needsServer
            return
        }
        // Вход уже был: экраны открываются по сохранённому, а запросы уходят разом, не дожидаясь проверки входа.
        let shown = showRemembered()
        if shown { startSession(listed: false) }
        let expected = phase, began = Date()
        for pause in [0.5, 1.5, nil] {
            do {
                // Молчащий ПК не держит приложение «на связи»: вопрос его модели висел бы столько же.
                let auth = try await api.me(known: user, timeout: shown ? 8 : nil)
                guard self.api === api, phase == expected, !Task.isCancelled else { return }
                if !shown { chatsLoading = true }
                accept(auth)
                // Первые запросы могли упасть вместе с проверкой входа.
                guard !shown || (serverChats == nil && pause != 0.5) else { return }
                startSession(listed: false)
                if shown { await loadThread() }
                return
            } catch let error as APIError where error.status == 401 {
                guard self.api === api, phase == expected, !Task.isCancelled else { return }
                guard !shown else {
                    await logout(forget: false)
                    return
                }
                Keychain.set(nil, for: Self.tokenKey)
                api.token = nil
                phase = .needsLogin
                return
            } catch {
                guard self.api === api, phase == expected, !Task.isCancelled else { return }
                // Мгновенный отказ — Wi-Fi или Tailscale ещё поднимаются, либо сервер перезапускается.
                let answered = serverChats != nil || eventsConnectedOnce
                if let pause, answered || Date().timeIntervalSince(began) < 4 {
                    try? await Task.sleep(for: .seconds(pause))
                    guard self.api === api, phase == expected, !Task.isCancelled else { return }
                    continue
                }
                // На другие запросы ПК ответил — он на связи.
                if answered { return }
                // Вход на этом телефоне уже был — работаем с моделями телефона, пока ПК не ответит.
                guard enterOffline() else {
                    phase = .offline
                    return
                }
                settings = withPhoneEdits(settings)
                chatsRead = UUID()
                chatsLoading = false
                // Открытая за это время сессия своего запроса к ПК уже не ждёт.
                if threadState == .loading { Task { await loadThread() } }
                return
            }
        }
    }

    func connect(to raw: String) async throws {
        guard let url = APIClient.normalize(raw) else {
            throw APIError(status: 0, message: "Введите адрес компьютера, например 192.168.1.5:8000.")
        }
        let client = APIClient(baseURL: url)
        try await client.probe()
        try Task.checkCancellation()
        guard phase == .needsServer else { return }
        // Передумали менять компьютер: вход в нём действует.
        if serverURL == url, user != nil, api?.token?.isEmpty == false {
            phase = .ready
            if offline { await tryReconnect() } else { restartEvents() }
            return
        }
        if serverURL != url {
            guard phoneRuns.isEmpty, uploads.isEmpty, !syncing else {
                throw APIError(status: 0, message: "Дождитесь окончания ответа или синхронизации сессий и повторите подключение.")
            }
            let next = PhoneStore.open(server: url, previous: serverURL)
            if serverURL != nil { await logout(forget: false) }
            store = next
            settingsTag = nil
            dropped = []
        } else if user != nil {
            await logout(forget: false)
        }
        Keychain.set(nil, for: Self.tokenKey)
        UserDefaults.standard.set(url.absoluteString, forKey: Self.serverKey)
        serverURL = url
        api = client
        phase = .needsLogin
    }

    func login(username: String, password: String) async throws {
        guard let api else { throw APIError.unreachable }
        let auth = try await api.login(username: username, password: password)
        guard self.api === api, phase == .needsLogin, !Task.isCancelled else { return }
        chatsLoading = true
        accept(auth)
        startSession(listed: false)
    }

    /// Выход из аккаунта. `forget: false` — вход просто перестал действовать: сессии телефона остаются и уйдут на ПК после
    /// нового входа.
    func logout(forget: Bool = true) async {
        // Модель телефона работает без ПК: истёкший вход её ответ не обрывает — он допишется, сохранится здесь
        // и уйдёт на ПК после нового входа. «Инкогнито» закрывается вместе с приложением чата.
        let running: Set<String> = forget ? [] : phoneRuns.filter { store.chats[$0]?.isTemporary == false }
        if forget {
            for task in uploads.values { task.cancel() }
            dropped = []
        }
        eventsTask?.cancel()
        eventsTask = nil
        eventsConnectedOnce = false
        sessionStarted = false
        if forget { cache.clear() }
        chatSync = ChatSync()
        checkingThread = [:]
        modelRead = UUID()
        resetSettings(forget: forget)
        chatsRead = UUID()
        modelsLoading = false
        chatsLoading = false
        // Ответа ПК не ждём: пока он молчал бы, на том же экране могли войти снова.
        if forget { api?.leave() }
        reconnectTask?.cancel()
        reconnectTask = nil
        offline = false
        if forget { store.clear() }
        lives = lives.filter { running.contains($0.key) }
        liveRaw = liveRaw.filter { running.contains($0.key) }
        pendingFinish = [:]
        lastEventAt = [:]
        watching = [:]
        askedHere = []
        incognito = false
        unread = []
        chatMeta = chatMeta.filter { running.contains($0.key) }
        draftOverrides = [:]
        settingsNotice = nil
        branchBusy = false
        pendingDelete = nil
        knowledgeLibraries = []
        knowledgeUndo = nil
        studio.reset()
        agent.reset(forget: forget)
        stopIdleWork()
        summaryDrafts = [:]
        for (id, task) in phoneFinding where !running.contains(id) { task.cancel() }
        phone.reset(forget: forget, unload: running.isEmpty)
        if running.isEmpty { phone.cancel() } else { for id in phoneRuns where !running.contains(id) { phone.cancel(id) } }
        phoneRuns = running
        phoneTasks = phoneTasks.filter { running.contains($0.key) }
        phoneWaiting = phoneWaiting.intersection(running)
        orphans = []
        settling = [:]
        handing = []
        serverChats = nil
        rawChats = rawChats.filter { running.contains($0.key) }
        screen = .chat
        models = []
        catalogSpecs = [:]
        draftModel = ""
        // Настройки моделей нужны ответу, который ещё пишется; после входа придут свежие.
        if running.isEmpty { settings = ServerSettings() }
        sendError = nil
        if forget { drafts.forget() }
        viewer = nil
        editing = nil
        Keychain.set(nil, for: Self.tokenKey)
        api?.token = nil
        user = nil
        // Только после `user`: черновики закрыты, и не ушедшие вопросы остаются на диске ждать нового входа.
        queued = [:]
        outgoing = [:]
        delivered = [:]
        folders = []
        contextInfos = [:]
        undoDelete = nil
        searchTarget = nil
        chats = []
        activeChatID = nil
        thread = []
        threadState = .idle
        threadChatID = nil
        threadCache = [:]
        recentChatIDs = []
        phase = .needsLogin
    }

    func changeServer() {
        phase = .needsServer
    }

    func refreshChats() async {
        guard preview == nil, !offline, let api else { return }
        let read = UUID()
        chatsRead = read
        chatsLoading = true
        defer { if chatsRead == read { chatsLoading = false } }
        do {
            let (result, data) = try await api.chats()
            guard !Task.isCancelled, chatsRead == read else { return }
            chatsCheckedAt = Date()
            cache.put(data, as: SiteCache.list)
            serverChats = Set(result.map(\.id))
            for item in result { meetServer(item.id, title: item.title, model: item.modelID) }
            let fresh = mergeLocal(result)
            // Список мог уйти на сервер раньше, чем только что отправленный вопрос создал чат
            // (например, при возврате в приложение): такой чат не теряем и не закрываем —
            // иначе вопрос исчезал и открывался пустой чат (баг 13.11.2026).
            let known = Set(fresh.map(\.id))
            let now = Date().timeIntervalSince1970 * 1000
            // Временную сессию («Инкогнито») сервер в списке не отдаёт — она остаётся, пока открыта.
            let creating = chats.filter { chat in
                !known.contains(chat.id)
                    && (chat.temporary || lives[chat.id] != nil || queued[chat.id]?.isEmpty == false
                        || (chat.id == activeChatID && now - chat.updatedAt < 120_000))
            }
            // Тот же список не присваивается заново: иначе перерисовались бы и лента, и шторка.
            let next = unsentSessions(besides: known.union(creating.map(\.id))) + creating + fresh
            if next != chats { chats = next }
            if chatsError != nil { chatsError = nil }
            // Точки у сессий, которых больше нет (удалены на сайте), не копятся.
            let alive = Set(chats.map(\.id))
            if !unread.isSubset(of: alive) { unread = unread.intersection(alive) }
            if let active = activeChatID, !chats.contains(where: { $0.id == active }) {
                activeChatID = nil
            }
        } catch let error as APIError where error.status == 401 {
            if chatsRead == read, !Task.isCancelled { await logout(forget: false) }
        } catch {
            guard !Task.isCancelled, chatsRead == read else { return }
            chatsError = (error as? APIError)?.message ?? "Не удалось загрузить сессии."
        }
    }

    func accept(_ auth: AuthResponse) {
        api?.token = auth.token
        Keychain.set(auth.token, for: Self.tokenKey)
        // На этом телефоне вошёл другой человек: сессии прежнего ему не показываются. При запуске прошлый вход уже прочитан.
        let before = preview == nil ? user ?? store.loadSession()?.user : nil
        user = auth.user
        if let before, before.id != auth.user.id {
            for id in phoneRuns {
                stopRun(id)
                forgetChatState(id)
                lives[id] = nil
                liveRaw[id] = nil
            }
            store.clear()
            LlamaRunner.removeStates()
        }
        // Запись идёт через связку ключей: тот же пользователь второй раз не пишется.
        if preview == nil, before != auth.user { store.saveSession(user: auth.user, settings: nil) }
        phase = .ready
    }

    private func applyPreview(_ scene: PreviewScene) {
        serverURL = URL(string: "http://192.168.1.5:8000")
        switch scene {
        case .connect:
            phase = .needsServer
        case .login:
            phase = .needsLogin
        case .offline:
            phase = .offline
        case .phoneOffline:
            user = PreviewScene.user
            phone.loadPreview(scene)
            store.seed(PreviewScene.localChats)
            chats = store.summaries
            offline = true
            draftModel = PhoneModelID.make(file: PreviewScene.phoneInstalled[0].file)
            activeChatID = store.summaries.first?.id
            if let id = activeChatID { showLocal(id) }
            phase = .ready
        case .chat, .sidebar, .thread, .threadTop, .streaming, .models, .media, .parameters, .settings,
             .branches, .memory, .knowledge, .studio, .studioSettings, .studioHistory, .studioArt,
             .phoneModels, .phoneChat, .phoneSettings, .phoneParameters, .phoneMemory, .phoneLoading, .context, .tools, .queue,
             .recents, .light, .settingsLight, .computer, .modelProfile, .incognito, .sources, .cost, .longThread, .math, .diagrams, .diagramsLight,
             .agent, .agentSessions, .agentLive, .agentStart, .agentModel, .agentSteps, .agentTrust, .agentBrowser,
             .trash, .actors, .modelOrder, .dataPage, .modelTools,
             .studioRecipe, .studioReferences, .studioBoxes, .studioComparison, .studioUpscale, .studioLoras, .studioTranslator:
            user = PreviewScene.user
            chats = PreviewScene.chats
            models = PreviewScene.modelOptions
            draftModel = "qwen4-35b-a3b"
            if scene == .parameters {
                activeChatID = "7"
                thread = PreviewScene.feed
                threadState = .loaded
                threadChatID = "7"
                chatMeta["7"] = ChatMeta(overrides: [:], branch: "main")
                settings.modelConfigs["qwen4-35b-a3b"] = ["temperature": 0.9]
            }
            if scene == .media {
                activeChatID = "3"
                thread = PreviewScene.mediaFeed()
                threadState = .loaded
                threadChatID = "3"
                draftAttachments = PreviewScene.mediaDraft()
            }
            if scene == .recents || scene == .trash { screen = .recents }
            // Точка «новый ответ» у второй сессии — в шторке и на «Недавних».
            if scene == .sidebar || scene == .recents, chats.count > 2 { unread = [chats[2].id] }
            if scene == .incognito { incognito = true }
            if scene == .sources {
                activeChatID = "7"
                thread = PreviewScene.sourcesFeed
                threadState = .loaded
                threadChatID = "7"
                chatMeta["7"] = ChatMeta(overrides: ["searchMode": "auto"], branch: "main")
            }
            if [.thread, .threadTop, .streaming, .tools, .queue, .light, .cost, .context, .phoneLoading].contains(scene) {
                activeChatID = "7"
                thread = scene == .streaming || scene == .queue ? Array(PreviewScene.feed.prefix(3)) : PreviewScene.feed
                threadState = .loaded
                threadChatID = "7"
                chatMeta["7"] = ChatMeta(overrides: ["searchMode": "auto"], branch: "main")
            }
            if [.math, .diagrams, .diagramsLight].contains(scene) {
                activeChatID = "7"
                thread = scene == .math ? PreviewScene.mathFeed : PreviewScene.diagramFeed
                threadState = .loaded
                threadChatID = "7"
            }
            if scene == .longThread {
                // Две длинные сессии: вторая уже в кэше, как недавно открытая. Строчная разметка разобрана заранее —
                // как у сессий с сервера (`InlineMarkdown.warm` в `apply`).
                let wal = PreviewScene.longFeed("wal"), cover = PreviewScene.longFeed("cover")
                InlineMarkdown.warm(wal[...])
                InlineMarkdown.warm(cover[...])
                activeChatID = "7"
                thread = wal
                threadState = .loaded
                threadChatID = "7"
                threadCache["3"] = cover
            }
            if scene == .streaming || scene == .queue {
                lives["7"] = PreviewScene.live
            }
            if scene == .queue {
                queued["7"] = [QueuedMessage(text: "А что взять из еды на два дня?", attachments: [])]
            }
            if [.tools, .thread, .light].contains(scene) {
                contextUsage["7"] = ContextUsage(used: 9_840, capacity: 32_768, estimated: false)
            }
            if scene == .context || scene == .phoneLoading {
                contextUsage["7"] = ContextUsage(used: 9_504, capacity: 16_384, estimated: false)
            }
            if scene == .queue {
                contextUsage["7"] = ContextUsage(used: 23_310, capacity: 32_768, estimated: false, instruction: 640, summary: 2_180)
            }
            if scene == .branches {
                activeChatID = "7"
                thread = PreviewScene.variantFeed
                threadState = .loaded
                threadChatID = "7"
                chatMeta["7"] = ChatMeta(overrides: [:], branch: "b2", branches: PreviewScene.branchSample)
            }
            if scene == .parameters || scene == .knowledge || scene == .tools {
                knowledgeLibraries = PreviewScene.libraries
            }
            if scene == .tools {
                chatMeta["7"]?.overrides["knowledge"] = ["enabled": true, "collections": ["l1"], "strict": false] as [String: Any]
                settings.modelConfigs["qwen4-35b-a3b"] = ["thinking": true]
            }
            if scene.rawValue.hasPrefix("studio") {
                screen = .studio
                studio.loadPreview()
                if scene == .studioReferences || scene == .studioBoxes { studio.previewKlein() }
            }
            if scene.rawValue.hasPrefix("agent") {
                screen = .agent
                agent.showSample(scene)
            }
            if [.models, .phoneModels, .phoneChat, .phoneSettings, .phoneParameters, .phoneMemory, .phoneLoading].contains(scene) {
                phone.loadPreview(scene)
            }
            if scene == .phoneParameters {
                settings.modelConfigs[PhoneModelID.make(file: PreviewScene.phoneInstalled[0].file)] = ["thinking": true, "temperature": 0.6]
            }
            if scene == .phoneChat || scene == .phoneParameters || scene == .phoneLoading {
                draftModel = PhoneModelID.make(file: PreviewScene.phoneInstalled[0].file)
            }
            if scene == .phoneLoading, let index = chats.firstIndex(where: { $0.id == "7" }) { chats[index].modelID = draftModel }
            if scene == .parameters {
                chatMeta["7"]?.overrides["knowledge"] = ["enabled": true, "collections": ["l1"], "strict": false] as [String: Any]
            }
            phase = .ready
        }
    }
}

/// Текст идущего ответа: показанная часть, её разметка и рассуждения. Отдельный наблюдаемый объект —
/// новые куски перерисовывают только строку живого ответа (`AnswerRow`), а не всё, что читает `lives`.
@Observable
final class LiveText {
    private(set) var usage: ContextUsage?
    @ObservationIgnored private var usageAt = Date.distantPast
    var arts: [FeedArt] = []
    var sources: [FeedSource] = []
    var webSteps: [WebStep] = []
    var text = ""
    var blocks: [MarkdownBlock] = []
    var reasoning = ""
    /// Слова сейчас выводятся: у конца ответа мягкий край (`StreamTail`). Гаснет, если новых слов нет ~0,4 с
    /// (`AppModel.settleFlow`), — при паузе модели конец ответа не остаётся бледным.
    var flowing = false
    /// Когда вывод последний раз показал новые знаки.
    @ObservationIgnored var lastReveal = Date.distantPast
    /// Сколько символов (`Character`) в `text`; −1 — ещё не посчитано. Вывод по шагам не пересчитывает
    /// длину всего текста на каждом шаге.
    @ObservationIgnored var shownCount = -1
    /// Знак и байт UTF-8, на которых кончается показанное (`reveal`): шаг вывода считает знаки отсюда, а не с начала ответа.
    @ObservationIgnored private var place = (count: 0, bytes: 0)
    /// Полученный текст, из которого идёт вывод, и его длина в символах (считается раз на событие сервера).
    @ObservationIgnored var source = ""
    @ObservationIgnored var sourceCount = 0
    /// Темп вывода, знаков в секунду: меняется плавно, чтобы рывки сети не становились рывками текста.
    @ObservationIgnored var pace = 0.0
    /// Сколько знаков вывод может показать сейчас; уходит в минус, когда показано целое длинное слово.
    @ObservationIgnored var credit = 0.0
    /// Когда был прошлый шаг вывода.
    @ObservationIgnored var lastStep: Date?
    @ObservationIgnored private var stream = MarkdownStream()

    /// Новый показанный текст. Разметка разбирается только для чата на экране (`parse`) и только с начала
    /// предпоследнего блока (`MarkdownStream`); `count` — длина `value` в символах, если уже известна.
    func show(_ value: String, count: Int? = nil, parse: Bool) {
        if let count { shownCount = count }
        let same = Self.same(value, text)
        if same, !parse || !blocks.isEmpty || value.isEmpty { return }
        if !same {
            text = value
            if count == nil { shownCount = -1 }
        }
        if parse {
            let next = stream.update(value)
            if next != blocks { blocks = next }
        } else if !blocks.isEmpty {
            blocks = []
            stream.reset()
        }
    }

    /// Рассуждения; одинаковый текст не перерисовывает строку заново.
    func setReasoning(_ value: String) {
        if !Self.same(value, reasoning) { reasoning = value }
    }

    /// Счётчик контекста приходит с каждым куском ответа, а кольцо в капсуле меняется с целым процентом. Точное число — раз в секунду.
    func setUsage(_ next: ContextUsage) {
        guard next != usage else { return }
        if let shown = usage, shown.capacity == next.capacity, shown.estimated == next.estimated,
           Int((shown.fraction ?? 0) * 100) == Int((next.fraction ?? 0) * 100), Date().timeIntervalSince(usageAt) < 1 { return }
        usage = next
        usageAt = Date()
    }

    // MARK: - Вывод по шагам

    /// Одинаковый текст. Разная длина видна сразу: `==` дописанной строки перебирал бы всё общее начало.
    static func same(_ left: String, _ right: String) -> Bool { left.utf8.count == right.utf8.count && left == right }

    /// Сервер прислал текст. Дописанный к прежнему считается с последнего знака (новые бывают его продолжением),
    /// переписанный — целиком.
    func receive(_ value: String) {
        guard !Self.same(value, source) else { return }
        var next = value
        next.makeContiguousUTF8()
        if !source.isEmpty, next.utf8.count >= source.utf8.count, next.utf8.starts(with: source.utf8) {
            let last = source.utf8.distance(from: source.startIndex, to: source.index(before: source.endIndex))
            if place.count >= sourceCount { place = (sourceCount - 1, last) }
            sourceCount += next[next.utf8.index(next.startIndex, offsetBy: last)...].count - 1
        } else {
            sourceCount = next.count
            place = (0, 0)
            if shownCount > 0, let end = Self.end(of: text, shown: shownCount, in: next) { shownCount = end }
        }
        source = next
    }

    /// Сервер вписал сноски в середину показанного: где теперь его конец. Без этого вывод откатывался на их длину.
    private static func end(of text: String, shown: Int, in next: String) -> Int? {
        for size in [40, 12] where shown >= size {
            let tail = String(text.suffix(size))
            guard let from = next.index(next.startIndex, offsetBy: shown - size, limitedBy: next.endIndex),
                  let found = next.range(of: tail, options: .literal, range: from..<next.endIndex) else { continue }
            let end = shown - size + next.distance(from: from, to: found.upperBound)
            if end - shown <= 400 { return end }
        }
        return nil
    }

    /// Начало знака с этим номером в `source`.
    func index(of count: Int) -> String.Index {
        if count < place.count { place = (0, 0) }
        return source.index(source.utf8.index(source.startIndex, offsetBy: place.bytes), offsetBy: count - place.count)
    }

    /// Показать первые `count` знаков полученного.
    func reveal(_ count: Int) {
        let end = count >= sourceCount ? source.endIndex : index(of: count)
        show(end == source.endIndex ? source : String(source[..<end]), count: count, parse: true)
        place = (count, source.utf8.distance(from: source.startIndex, to: end))
    }
}

extension LiveText: Equatable {
    /// Один и тот же ответ — один и тот же объект.
    static func == (left: LiveText, right: LiveText) -> Bool { left === right }
}
