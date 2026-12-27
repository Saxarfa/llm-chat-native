import Foundation
import Observation
import Photos
import SwiftUI
import UIKit

/// Студия картинок (ComfyUI) — перенос `ImageStudio.tsx`/`useImageDraft.ts` для телефона.
/// Черновик настроек общий для аккаунта: правки уходят на сервер пачками, ответ сервера —
/// источник правды. Открытая студия обновляет задания по событию завершения.
/// Опрос показывает прогресс и восстанавливает пропущенные события.
@MainActor
@Observable
final class StudioModel {
    enum Undo: Equatable {
        /// Прежние настройки и подпись полосы: что именно их заменило.
        case settings(StudioDraft, String)
        case single(StudioJob)
        case batch(String, Int)
    }

    var draft = StudioDraft()
    /// Черновик загружен с сервера — до этого править нельзя.
    var ready = false
    var switching = false
    var syncError: String?
    private var configCheckFailed = false
    var config: StudioConfig?
    var jobs: [StudioJob] = [] {
        didSet {
            jobsRevision += 1
            // Готовые и очередь считаются один раз на изменение заданий, а не при каждом обращении:
            // виды студии и шторка зовут их по многу раз за перерисовку (аудит 20.11.2026).
            let done = jobs.filter(\.isDone)
            if done != completed {
                completed = done
                historyVersion += 1
                if let page = historySelection {
                    let fresh = Dictionary(done.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let next = page.map { fresh[$0.id] ?? $0 }
                    if next != page { historySelection = next }
                }
            }
            let active = jobs.filter(\.isActive).sorted { $0.created < $1.created }
            if active != activeJobs { activeJobs = active }
        }
    }
    /// Готовые арты, самый новый первым.
    private(set) var completed: [StudioJob] = []
    /// Очередь: идущие и ждущие задания, первым — то, что запущено раньше.
    private(set) var activeJobs: [StudioJob] = []
    private(set) var historyReady = false
    var loop = false
    private(set) var loopPaused = false
    /// Число набирают или двигают: цикл ждёт секунду после последней правки, чтобы «0» на пути к «0,75» не попал в арт.
    private(set) var settling = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    var busy = false
    var error: String?
    /// Выбранный в ленте арт; `nil` — показывать самый новый. Держится до следующего готового арта.
    var selectedID: String? {
        didSet { if selectedID == nil { historySelection = nil } }
    }
    var historyFilter = StudioHistoryFilter()
    private(set) var historyVersion = 0
    private var historySelection: [StudioJob]?
    var sceneJobs: [StudioJob] { historySelection ?? completed }
    var followingRecent: Bool { historySelection == nil }
    private var favoritePending: Set<String> = []
    var deleting = false
    var undo: Undo?
    var catalog: [LoraEntry] = []
    var loraSets: [LoraSet] = []
    var lorasLoading = false
    var lorasError: String?
    var loraNotes: [String: LoraNote] = [:]
    /// Карточки и наборы получены: до этого править их нельзя, иначе правка затёрла бы сохранённое.
    var libraryReady = false
    var libraryBusy = false
    var recipes: [StudioRecipe] = []
    var recipesReady = false
    var recipesError: String?
    /// Применённый пресет.
    var recipeID: String?
    var recipeBusy = false
    /// Настройки читаются из файла арта.
    var importing = false
    var importNotice: StudioImportNotice?
    var uploadingReference = false
    /// Идёт сохранение или подготовка нескольких артов.
    var export: StudioExport?
    /// Последние промпты (только на этом телефоне) — чипы над полем при наборе.
    var recentPrompts: [String] = StudioPromptHistory.load()
    /// Короткое подтверждение под «Создать» («Сохранено в «Фото»», «Seed закреплён»); гаснет само.
    var flash: String?
    /// Что открыть в студии: просьба из меню нижней панели. Экран выполняет её и сбрасывает.
    enum Wish { case history, prompt }
    var wish: Wish?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// Сколько артов можно поставить в очередь за раз (сервер принимает задания и во время генерации).
    static let queueLimit = 4

    @ObservationIgnored weak var app: AppModel?
    /// Правки, ещё не принятые сервером (в формате сервера).
    @ObservationIgnored private var pending: [String: Any] = [:]
    @ObservationIgnored private var version = -1
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Bool, Never>?
    @ObservationIgnored private var inflight: [String: Any] = [:]
    @ObservationIgnored private var unfinishedNumbers: [String: String] = [:]
    @ObservationIgnored private var pauseChanged = false
    @ObservationIgnored private var jobsRevision = 0
    @ObservationIgnored private var completionFetchActive = false
    @ObservationIgnored private var completionPending = false
    @ObservationIgnored private var stopping: Set<String> = []
    @ObservationIgnored private var loopRevision = 0
    @ObservationIgnored private var loopPending = false
    @ObservationIgnored private var activeIDs: Set<String> = []
    /// Время самого нового показанного арта: удаление и возврат арта меняют первое место, но нового не дают.
    @ObservationIgnored private var newestCreated: Double = 0
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    /// Правка библиотеки или пресетов: ответ запроса, начатого до неё, устарел.
    @ObservationIgnored var libraryRevision = 0
    @ObservationIgnored var recipesRevision = 0
    /// Меняется при выходе из аккаунта: ответ прежнего аккаунта не попадает в новый.
    @ObservationIgnored private(set) var session = 0
    @ObservationIgnored let tab = "ios-" + String(UUID().uuidString.prefix(8))

    private var api: APIClient? { app?.api }
    private var isPreview: Bool { app?.preview != nil }

    // MARK: - Что показывать

    /// Задание, которое рисуется сейчас (или первое в очереди, пока ни одно не началось).
    var pendingJob: StudioJob? {
        let active = activeJobs
        return active.first { $0.status == "generating" }
            ?? active.first { $0.status == "preparing" }
            ?? active.first
    }
    var queueFull: Bool { activeJobs.count >= Self.queueLimit }
    var available: Bool { config?.online == true }
    /// Seed закреплён: следующие арты получают одно и то же число (замок у «Создать»).
    var seedLocked: Bool { draft.seed != "-1" }

    var selected: StudioJob? {
        let done = sceneJobs
        return done.first { $0.id == selectedID } ?? done.first
    }

    var problem: String? { draft.problem(models: config?.online == true ? config?.models : nil) }

    var valid: Bool {
        ready && historyReady && available && !switching && !importing && config?.models.contains(draft.model) == true
            && !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && problem == nil
    }

    /// Пояснение под кнопкой, когда генерация недоступна не по вине настроек.
    var notice: String? {
        if configCheckFailed, pendingJob == nil { return "Не удалось проверить ComfyUI. Повторяю подключение…" }
        if let config, !config.online, pendingJob == nil { return "ComfyUI не запущен" }
        return nil
    }

    /// Строка состояния над лентой.
    var status: String? {
        if let job = pendingJob {
            if job.status == "generating", !job.isCloud, let progress = job.progress {
                return "\(job.statusText) · \(progress)%"
            }
            return job.statusText
        }
        return loop ? "Цикл включён" : nil
    }

    var lastError: String? {
        syncError ?? error ?? (problem.flatMap { draft.prompt.isEmpty ? nil : $0 }) ?? jobs.first?.error
    }

    // MARK: - Жизненный цикл

    func reset() {
        session += 1
        completionPending = false
        flushTask?.cancel()
        writer?.cancel()
        writer = nil
        inflight = [:]
        unfinishedNumbers = [:]
        pauseChanged = false
        undoTask?.cancel()
        draft = StudioDraft()
        ready = false
        switching = false
        syncError = nil
        config = nil
        configCheckFailed = false
        jobs = []
        newestCreated = 0
        historyReady = false
        loop = false
        loopPaused = false
        settleTask?.cancel()
        settling = false
        busy = false
        error = nil
        selectedID = nil
        deleting = false
        historyFilter = StudioHistoryFilter()
        favoritePending = []
        undo = nil
        catalog = []
        loraSets = []
        loraNotes = [:]
        libraryReady = false
        libraryBusy = false
        libraryRevision += 1
        recipes = []
        recipesReady = false
        recipesError = nil
        recipeID = nil
        recipeBusy = false
        recipesRevision += 1
        importing = false
        importNotice = nil
        uploadingReference = false
        export = nil
        pending = [:]
        version = -1
        stopping = []
        activeIDs = []
    }

    /// Пока студия на экране: черновик, затем опрос заданий и состояния ComfyUI.
    func run() async {
        if isPreview {
            if jobs.isEmpty { loadPreview() }
            return
        }
        remember()
        // Задания, состояние ComfyUI и настройки идут разом: раньше лента ждала, пока загрузятся настройки.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.pollJobs() }
            group.addTask { await self.pollConfig() }
            group.addTask {
                await self.loadSettings()
                guard !Task.isCancelled else { return }
                Task { await self.loadLoras() }
                await self.pollSettings()
            }
        }
        await flush()
    }

    /// Арты и черновик прошлого раза: сцена видна сразу. Править черновик можно только после ответа ПК (`ready`).
    private func remember() {
        guard let cache = app?.cache else { return }
        if !historyReady, jobs.isEmpty, let saved = cache.json("studio-jobs")?["jobs"] as? [[String: Any]] {
            // Что тогда рисовалось, давно закончилось.
            let done = saved.compactMap(StudioJob.init(json:)).filter(\.isDone)
            if !done.isEmpty {
                jobs = done
                newestCreated = done[0].created
                historyReady = true
            }
        }
        if !ready, version < 0, let values = cache.json("studio-settings")?["values"] as? [String: Any] { draft = StudioDraft(json: values) }
    }

    private func pollJobs() async {
        while !Task.isCancelled {
            await refreshJobs()
            try? await Task.sleep(nanoseconds: pendingJob == nil && !loop ? 2_500_000_000 : 1_200_000_000)
        }
    }

    private func pollConfig() async {
        while !Task.isCancelled {
            await refreshConfig()
            try? await Task.sleep(nanoseconds: config?.online == true ? 30_000_000_000 : 3_000_000_000)
        }
    }

    /// Правка с ПК приходит событием, а событие теряется, пока телефон спит или без связи: раз в шесть секунд,
    /// как у сайта, черновик сверяется сам.
    private func pollSettings() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await refreshSettings()
        }
    }

    func refreshConfig() async {
        guard let api else { return }
        do {
            let fresh = StudioConfig(json: try await api.json("/api/images/config?source=local", timeout: 15))
            if fresh != config { config = fresh }
            configCheckFailed = false
        } catch is CancellationError {
        } catch {
            configCheckFailed = true
            config = nil
        }
    }

    func refreshCompletedJobs() async {
        guard app?.screen == .studio, !isPreview else { return }
        completionPending = true
        guard !completionFetchActive else { return }
        completionFetchActive = true
        defer { completionFetchActive = false }
        while completionPending && app?.screen == .studio && !Task.isCancelled {
            completionPending = false
            await refreshJobs()
        }
    }

    func refreshJobs() async {
        guard let api else { return }
        jobsRevision += 1
        let ticket = jobsRevision
        let revision = loopPending ? nil : loopRevision
        do {
            let history = try await api.json("/api/images", timeout: 20)
            guard ticket == jobsRevision else { return }
            let list = ((history["jobs"] as? [[String: Any]]) ?? []).compactMap(StudioJob.init(json:))
            historyReady = true
            var finished = false
            for job in list {
                if job.isActive { activeIDs.insert(job.id) } else if activeIDs.remove(job.id) != nil, job.isDone { finished = true }
            }
            if list != jobs {
                jobs = list
                app?.cache.put(history, as: "studio-jobs")
            }
            if finished { Haptics.success() }
            if !loopPending, revision == loopRevision {
                let control = history["loop"] as? [String: Any]
                let wasEnabled = loop
                loop = control?["enabled"] as? Bool == true
                loopPaused = control?["paused"] as? Bool == true
                if loop, !wasEnabled, hasUnfinishedNumber {
                    pauseChanged = true
                    await flush()
                }
            }
            // Новый арт сменяет выбранный в ленте. Выдачу «Всей истории», которую листают, он не прерывает.
            if let newest = completed.first?.created, newest > newestCreated {
                newestCreated = newest
                if followingRecent { selectedID = nil }
            }
            if let id = selectedID, !sceneJobs.contains(where: { $0.id == id }) { selectedID = nil }
            if error == "Нет связи с компьютером." { error = nil }
        } catch is CancellationError {
        } catch let failure as APIError where failure.status == 401 {
            guard ticket == jobsRevision else { return }
            await app?.logout(forget: false)
        } catch {
            guard ticket == jobsRevision else { return }
            self.error = "Нет связи с компьютером."
        }
    }

    // MARK: - Черновик настроек

    func loadSettings() async {
        guard let api else { return }
        while !Task.isCancelled {
            do {
                accept(try await api.json("/api/images/settings"))
                ready = true
                syncError = nil
                await flush()
                return
            } catch is CancellationError {
                return
            } catch {
                syncError = "Не удалось загрузить настройки генерации. Повторяю подключение…"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    /// Тихая сверка черновика: по опросу и сразу после возвращения связи. Об обрыве говорит опрос заданий.
    func refreshSettings() async {
        guard let api, ready, !isPreview else { return }
        let owner = session
        guard let result = try? await api.json("/api/images/settings", timeout: 20),
              owner == session, !Task.isCancelled else { return }
        accept(result)
    }

    /// Ответ сервера с настройками: новее нашего — принять, сверху оставить неотправленные правки.
    private func accept(_ result: [String: Any]) {
        let incoming = StudioValue.int(result["version"]) ?? 0
        guard incoming >= version, let values = result["values"] as? [String: Any] else { return }
        if incoming > version { app?.cache.put(["values": values], as: "studio-settings") }
        version = incoming
        var next = StudioDraft(json: values)
        next.apply(inflight)
        next.apply(pending)
        if next.model != draft.model { unfinishedNumbers = [:] }
        next.apply(unfinishedNumbers)
        if next != draft { draft = next }
    }

    /// Событие `image_settings_updated`: настройки поменяли на другом устройстве или вкладке.
    func receive(_ event: [String: Any]) {
        guard (event["source_tab"] as? String) != tab, ready else { return }
        accept(event)
    }

    /// Правка черновика: сразу на экране, на сервер — через мгновение одной пачкой.
    func edit(_ change: (inout StudioDraft) -> Void) {
        let before = draft
        let wasIncomplete = hasUnfinishedNumber
        change(&draft)
        let oldValues = before.values
        // Другой движок («Повторить настройки», «Вернуть»): сервер подставит его прежний профиль, поэтому уходит всё,
        // а не только отличия от черновика.
        let whole = StudioModels.engine(before.model) != StudioModels.engine(draft.model)
        for (key, value) in draft.values {
            // Сравниваем и сохраняем набранные цифры до преобразования ширины и высоты в Int.
            let textField: KeyPath<StudioDraft, String>?
            switch key {
            case "width": textField = \.width
            case "height": textField = \.height
            case "seed": textField = \.seed
            default: textField = nil
            }
            if let textField {
                guard whole || draft[keyPath: textField] != before[keyPath: textField] else { continue }
                if !draft.isCompleteNumber(key) {
                    unfinishedNumbers[key] = draft[keyPath: textField]
                    continue
                }
            } else if !whole, (oldValues[key] as? NSObject)?.isEqual(value) == true { continue }
            unfinishedNumbers.removeValue(forKey: key)
            pending[key] = value
        }
        if loop, wasIncomplete != hasUnfinishedNumber { pauseChanged = true }
        if loop, before.numbers != draft.numbers { settle() }
        if isPreview { pending = [:]; pauseChanged = false }
        guard !pending.isEmpty || pauseChanged else { return }
        flushTask?.cancel()
        flushTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self.flush()
        }
    }

    @discardableResult
    func flush() async -> Bool {
        if let writer { return await writer.value }
        guard ready else { return false }
        if pending.isEmpty, !pauseChanged { return true }
        guard let api else { return false }
        let task = Task { await self.writeSettings(api) }
        writer = task
        return await task.value
    }

    private func writeSettings(_ api: APIClient) async -> Bool {
        defer { if !Task.isCancelled { writer = nil } }
        while !pending.isEmpty || pauseChanged {
            guard !Task.isCancelled else { return false }
            let patch = pending
            pending = [:]
            inflight = patch
            let changed = pauseChanged
            pauseChanged = false
            do {
                var body: [String: Any] = ["values": patch, "source_tab": tab]
                if loop && (hasUnfinishedNumber || settling) { body["pause_loop"] = true }
                let result = try await api.json("/api/images/settings", method: "PATCH", body: body)
                guard !Task.isCancelled else { return false }
                inflight = [:]
                accept(result)
                syncError = nil
            } catch {
                guard !Task.isCancelled else { return false }
                inflight = [:]
                if changed { pauseChanged = true }
                pending = patch.merging(pending) { _, newer in newer }
                syncError = "Нет синхронизации настроек. Повторяю…"
                flushTask = Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled else { return }
                    await self.flush()
                }
                return false
            }
        }
        return true
    }

    private func settle() {
        guard !isPreview else { return }
        if !settling {
            settling = true
            pauseChanged = true
        }
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.settling = false
            self.pauseChanged = true
            await self.flush()
        }
    }

    private var hasUnfinishedNumber: Bool {
        unfinishedNumbers["seed"] != nil || (draft.size == "custom" && !unfinishedNumbers.isEmpty)
    }

    /// Смена чекпоинта: сервер подставляет сохранённый профиль его движка.
    func switchModel(_ model: String) async {
        guard model != draft.model, ready, !switching else { return }
        Haptics.tap()
        if isPreview {
            draft.model = model
            return
        }
        guard let api else { return }
        switching = true
        defer { switching = false }
        guard await flush() else { return }
        do {
            accept(try await api.json("/api/images/settings", method: "PATCH",
                                      body: ["values": ["model": model], "source_tab": tab]))
            syncError = nil
        } catch {
            syncError = (error as? APIError)?.message ?? "Не удалось сменить чекпоинт."
        }
    }

    /// Пресет или импорт из арта: цикл выключен, набранное сохранено, затем все значения уходят одной правкой.
    /// Прежние настройки можно вернуть.
    func applySaved(_ values: [String: Any], title: String) async throws {
        guard ready, !busy, !switching else { throw APIError(status: 0, message: "Дождитесь загрузки настроек.") }
        let previous = draft
        if isPreview {
            draft.apply(values)
            if previous != draft { showUndo(.settings(previous, title)) }
            return
        }
        guard let api else { throw APIError.unreachable }
        let owner = session
        switching = true
        defer { if owner == session { switching = false } }
        // Выключение подтверждает сервер: опрос на телефоне мог отстать, и цикл взял бы новые настройки в работу.
        guard await setLoop(false) else {
            throw APIError(status: 0, message: "Не удалось выключить цикл. Настройки не применены. Повторите попытку.")
        }
        guard await flush() else {
            throw APIError(status: 0, message: "Не удалось сохранить текущие настройки. Проверьте соединение и повторите.")
        }
        let result = try await api.json("/api/images/settings", method: "PATCH", body: ["values": values, "source_tab": tab])
        guard owner == session else { return }
        unfinishedNumbers = [:]
        accept(result)
        syncError = nil
        if previous != draft { showUndo(.settings(previous, title)) } else { show(title) }
    }

    // MARK: - Генерация

    /// Новый арт. Если уже что-то рисуется, задание встаёт в очередь (до `queueLimit`).
    func generate() async {
        guard valid, !busy, !queueFull, !loop else { return }
        Keyboard.hide()
        Haptics.tap()
        remember(draft.prompt)
        if isPreview {
            previewGenerate()
            return
        }
        guard let api else { return }
        busy = true
        error = nil
        defer { busy = false }
        let parameters = draft.parameters
        guard await flush() else { return }
        do {
            let result = try await api.json("/api/images", method: "POST", body: parameters, timeout: 30)
            if let raw = result["job"] as? [String: Any], let job = StudioJob(json: raw),
               !jobs.contains(where: { $0.id == job.id }) {
                jobs.insert(job, at: 0)
                activeIDs.insert(job.id)
            }
            selectedID = nil
            Task { await refreshJobs() }
        } catch {
            self.error = (error as? APIError)?.message ?? "Не удалось запустить генерацию."
            Haptics.error()
        }
    }

    /// Остановить задание: идущее (по умолчанию) или любое из очереди.
    func stop(_ target: StudioJob? = nil) async {
        guard let job = target ?? pendingJob, stopping.insert(job.id).inserted else { return }
        defer { stopping.remove(job.id) }
        Haptics.tap()
        if isPreview {
            jobs.removeAll { $0.id == job.id }
            loop = false
            return
        }
        guard let api else { return }
        do {
            _ = try await api.json("/api/images/\(APIClient.pathSafe(job.id))/stop", method: "POST", timeout: 30)
            await refreshJobs()
        } catch {
            self.error = (error as? APIError)?.message ?? "Не удалось остановить генерацию."
        }
    }

    /// Непрерывная генерация: новый арт сразу после готового, с текущими настройками.
    func toggleLoop() async {
        guard loop || valid else { return }
        Haptics.tap()
        await setLoop(!loop)
    }

    /// `true` — сервер подтвердил состояние цикла.
    @discardableResult
    private func setLoop(_ enabled: Bool) async -> Bool {
        let before = loop
        loopRevision = max(Int(Date().timeIntervalSince1970 * 1000), loopRevision + 1)
        let revision = loopRevision
        loopPending = true
        loop = enabled
        defer { if revision == loopRevision { loopPending = false } }
        if isPreview { return true }
        guard let api else { return false }
        if enabled {
            remember(draft.prompt)
            guard await flush() else {
                if revision == loopRevision { loop = false }
                return false
            }
        }
        guard revision == loopRevision else { return false }
        var body: [String: Any] = ["enabled": enabled, "paused": enabled && !valid, "revision": revision, "source_tab": tab]
        if valid { body["parameters"] = draft.parameters }
        do {
            let result = try await api.json("/api/images/loop", method: "PUT", body: body, timeout: 30)
            guard revision == loopRevision else { return false }
            loop = (result["enabled"] as? Bool) == true
            loopPaused = (result["paused"] as? Bool) == true
            if loop != enabled { error = enabled ? "Не удалось включить цикл." : "Не удалось выключить цикл." }
            else if enabled { selectedID = nil }
            return loop == enabled
        } catch {
            if revision == loopRevision {
                self.error = (error as? APIError)?.message ?? "Не удалось переключить цикл."
                loop = before
                loopPending = false
                await refreshJobs()
            }
            return false
        }
    }

    // MARK: - История

    func history(_ filter: StudioHistoryFilter) async throws -> StudioHistoryPage {
        if isPreview { return StudioHistoryPage(preview: completed, filter: filter) }
        guard let api else { throw APIError.unreachable }
        let json = try await api.json("/api/images/history/search", method: "POST", body: filter.parameters())
        return StudioHistoryPage(json: json)
    }

    /// Фильтры и страница сохраняются, пока пользователь листает выбранную выдачу. Опрос очереди
    /// не должен сбрасывать выбор арта, которого уже нет среди последних ста.
    func select(_ job: StudioJob, from page: [StudioJob]? = nil) {
        Haptics.tap()
        historySelection = page
        selectedID = page == nil && job.id == completed.first?.id ? nil : job.id
    }

    func selectNeighbor(_ job: StudioJob) { select(job, from: historySelection) }

    /// Замок seed у «Создать»: закрепить seed арта на сцене (или новый случайный) либо вернуть случайный.
    func toggleSeedLock() {
        Haptics.tap()
        if seedLocked {
            edit { $0.seed = "-1" }
            show("Seed снова случайный")
        } else {
            let seed = selected?.seed ?? Int.random(in: 0...4_294_967_295)
            edit { $0.seed = String(seed) }
            show("Seed закреплён · \(seed)")
        }
    }

    /// Запомнить промпт в «последних» (чипы над полем).
    private func remember(_ prompt: String) {
        let next = StudioPromptHistory.add(prompt, to: recentPrompts)
        guard next != recentPrompts else { return }
        recentPrompts = next
        if !isPreview { StudioPromptHistory.save(next) }
    }

    /// Короткое подтверждение под «Создать».
    func show(_ text: String) {
        flash = text
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            if self.flash == text { self.flash = nil }
        }
    }

    /// «Сохранить в Фото» из меню арта: файл с сервера как есть, вместе с настройками генерации внутри.
    func saveToPhotos(_ job: StudioJob) async {
        guard let app else { return }
        guard let file = await app.artFile(job.id) else {
            Haptics.error()
            show("Не удалось загрузить арт.")
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            Haptics.error()
            show("Разрешите доступ к «Фото» в настройках iPhone.")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: file, options: nil)
            }
            Haptics.success()
            show("Сохранено в «Фото»")
        } catch {
            Haptics.error()
            show("Не удалось сохранить арт.")
        }
    }

    /// «Поделиться» из меню арта — тот же файл.
    func share(_ job: StudioJob) async {
        guard let app, let file = await app.artFileURL(job.id) else {
            Haptics.error()
            show("Не удалось загрузить арт.")
            return
        }
        ChatShare.present(items: [file])
    }

    func toggleFavorite(_ job: StudioJob) async {
        guard favoritePending.insert(job.id).inserted else { return }
        defer { favoritePending.remove(job.id) }
        Haptics.tap()
        var updated = jobs.first { $0.id == job.id } ?? job
        updated.favorite.toggle()
        if !isPreview {
            guard let api else { return }
            do {
                let result = try await api.json("/api/images/\(APIClient.pathSafe(job.id))/favorite", method: "PATCH",
                                                body: ["favorite": updated.favorite])
                if let raw = result["job"] as? [String: Any], let value = StudioJob(json: raw) { updated = value }
            } catch {
                self.error = (error as? APIError)?.message ?? "Не удалось изменить избранное."
                return
            }
        }
        if let index = historySelection?.firstIndex(where: { $0.id == job.id }) { historySelection?[index] = updated }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index] = updated }
        else { historyVersion += 1 }
    }

    func delete(_ job: StudioJob) async {
        guard !deleting else { return }
        deleting = true
        defer { deleting = false }
        if !isPreview {
            guard let api else { return }
            do {
                _ = try await api.json("/api/images/\(APIClient.pathSafe(job.id))", method: "DELETE")
            } catch {
                self.error = (error as? APIError)?.message ?? "Не удалось удалить арт."
                Haptics.error()
                return
            }
        }
        historySelection?.removeAll { $0.id == job.id }
        if selectedID == job.id { selectedID = historySelection?.first?.id }
        if !jobs.contains(where: { $0.id == job.id }) { historyVersion += 1 }
        jobs.removeAll { $0.id == job.id }
        showUndo(.single(job))
    }

    /// Отмеченные в истории арты удаляются одной пачкой: и возвращаются тоже разом.
    @discardableResult
    func delete(_ picked: [StudioJob]) async -> Bool {
        guard !deleting, !picked.isEmpty else { return false }
        deleting = true
        error = nil
        defer { deleting = false }
        var removed = Set(picked.map(\.id))
        var batch = "preview"
        var count = removed.count
        if !isPreview {
            guard let api else { return false }
            do {
                let result = try await api.json("/api/images/history/delete", method: "POST", body: ["ids": picked.map(\.id)], timeout: 30)
                batch = result["batch"] as? String ?? ""
                count = StudioValue.int(result["count"]) ?? count
                if let ids = result["ids"] as? [String] { removed = Set(ids) }
            } catch {
                self.error = (error as? APIError)?.message ?? "Не удалось удалить выбранные арты."
                Haptics.error()
                return false
            }
        }
        historySelection?.removeAll { removed.contains($0.id) }
        if let id = selectedID, removed.contains(id) { selectedID = historySelection?.first?.id }
        if !jobs.contains(where: { removed.contains($0.id) }) { historyVersion += 1 }
        jobs.removeAll { removed.contains($0.id) }
        showUndo(.batch(batch, count))
        return true
    }

    /// Очистка истории: избранное и идущие задания остаются, вернуть можно сразу после.
    func clearHistory() async {
        guard !deleting else { return }
        deleting = true
        defer { deleting = false }
        let removable = jobs.filter { !$0.favorite && ["done", "error", "cancelled"].contains($0.status) }
        var batch = "preview"
        var count = removable.count
        if !isPreview {
            guard let api else { return }
            do {
                let result = try await api.json("/api/images/history", method: "DELETE", timeout: 30)
                batch = result["batch"] as? String ?? ""
                count = StudioValue.int(result["count"]) ?? count
            } catch {
                self.error = (error as? APIError)?.message ?? "Не удалось очистить историю."
                Haptics.error()
                return
            }
        }
        jobs.removeAll { job in removable.contains { $0.id == job.id } }
        selectedID = nil
        historyVersion += 1
        showUndo(.batch(batch, count))
    }

    var canReuse: Bool { ready && !busy && !loop && pendingJob == nil && !switching && !importing }

    var canRestore: Bool {
        if deleting { return false }
        // Идущая генерация свои настройки уже взяла; цикл забрал бы возвращённые в следующий арт.
        if case .settings? = undo { return ready && !loop && !switching && !importing }
        return undo != nil
    }

    func restore() async {
        guard let undo, canRestore else { return }
        if case .settings(let saved, _) = undo {
            edit { $0 = saved }
            self.undo = nil
            Haptics.tap()
            return
        }
        deleting = true
        defer { deleting = false }
        Haptics.tap()
        if isPreview {
            self.undo = nil
            loadPreview()
            return
        }
        guard let api else { return }
        do {
            switch undo {
            case .settings: return
            case .single(let job):
                let result = try await api.json("/api/images/\(APIClient.pathSafe(job.id))/restore", method: "POST")
                if let raw = result["job"] as? [String: Any], let restored = StudioJob(json: raw) {
                    jobs.removeAll { $0.id == restored.id }
                    jobs.append(restored)
                    jobs.sort { $0.created > $1.created }
                }
            case .batch(let batch, _):
                _ = try await api.json("/api/images/history/\(APIClient.pathSafe(batch))/restore", method: "POST")
                await refreshJobs()
            }
            historyVersion += 1
            if self.undo == undo { self.undo = nil }
        } catch {
            self.error = (error as? APIError)?.message ?? "Не удалось вернуть арт."
        }
    }

    func showUndo(_ value: Undo) {
        undo = value
        Haptics.success()
        undoTask?.cancel()
        undoTask = Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            if self.undo == value { self.undo = nil }
        }
    }

    /// «Повторить настройки»: всё, кроме seed, — как у выбранного арта. `keepSeed` — и seed тоже
    /// (пункт меню арта «Взять настройки и seed»): так получается тот же арт с правками промпта.
    func reuse(_ job: StudioJob, keepSeed: Bool = false) {
        guard canReuse else { return }
        let previous = draft
        edit { $0.reuse(job, keepSeed: keepSeed) }
        if previous != draft { showUndo(.settings(previous, "Настройки повторены")) }
    }

    private func replace(_ id: String, _ change: (inout StudioJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    // MARK: - LoRA

    func loadLoras() async {
        if isPreview { return }
        guard let api else { return }
        lorasLoading = true
        defer { lorasLoading = false }
        let owner = session
        let revision = libraryRevision
        do {
            let data = try await api.json("/api/images/loras", timeout: 20)
            var entries = ((data["loras"] as? [[String: Any]]) ?? []).compactMap { item -> LoraEntry? in
                guard let name = item["name"] as? String else { return nil }
                return LoraEntry(name: name, description: item["description"] as? String ?? "",
                                 triggers: item["triggers"] as? String ?? "")
            }
            let library = try? await api.json("/api/lora-library", timeout: 20)
            guard owner == session else { return }
            if let library, revision == libraryRevision {
                let notes = ((library["notes"] as? [Any]) ?? []).compactMap(LoraNote.init(json:))
                loraNotes = Dictionary(notes.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
                loraSets = ((library["sets"] as? [Any]) ?? []).compactMap(LoraSet.init(json:))
                libraryReady = true
            }
            // Своя карточка заменяет описание из ComfyUI целиком: стёртое на сайте или здесь не возвращается.
            entries = entries.map { entry in loraNotes[entry.name].map { LoraEntry(note: $0) } ?? entry }
            catalog = entries.sorted { ($0.favorite ? 0 : 1, $0.title.lowercased()) < ($1.favorite ? 0 : 1, $1.title.lowercased()) }
            lorasError = nil
        } catch {
            guard owner == session else { return }
            lorasError = "Не удалось загрузить LoRA из ComfyUI."
        }
    }

    func toggleLora(_ name: String) {
        Haptics.tap()
        edit { draft in
            if draft.loras.contains(where: { $0.name == name }) {
                draft.loras.removeAll { $0.name == name }
            } else if draft.loras.count < 8 {
                draft.loras.append(StudioLora(name: name))
            }
        }
    }

    /// Применить набор; `false` — каких-то LoRA из набора нет в ComfyUI.
    func applySet(_ set: LoraSet) -> Bool {
        guard set.architecture == StudioModels.engine(draft.model),
              set.loras.allSatisfy({ item in catalog.contains { $0.name == item.name } }) else { return false }
        Haptics.tap()
        edit { $0.loras = set.loras }
        return true
    }

    func addTriggers(_ text: String) {
        edit { draft in
            draft.prompt = [draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines), text]
                .filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    // MARK: - Картинки

    /// Миниатюра для ленты и истории (320 px).
    func thumbnail(_ id: String) async -> UIImage? {
        let key = "art:\(id):t"
        if let ready = ImageStore.image(key) { return ready }
        guard let data = try? await app?.storedPicture("art-\(id)-t", {
            try await $0.data("/api/images/\(APIClient.pathSafe(id))/image/0?preview=true&preview_size=320")
        }) else { return nil }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let decoded = UIImage(data: data) else { return nil }
            return decoded.preparingForDisplay() ?? decoded
        }.value
        if let image { ImageStore.put(image, key: key) }
        return image
    }

    // MARK: - Снимки для симулятора

    func loadPreview() {
        historyReady = true
        config = StudioConfig()
        config?.online = true
        config?.models = ["anima_baseV10.safetensors", "anima-3.8B-v1.1.safetensors",
                          "waiIllustriousSDXL_v170.safetensors", "noctqa_v1_int8_convrot.safetensors"]
        config?.samplers = ["er_sde", "euler_ancestral", "dpmpp_2m_sde"]
        config?.schedulers = ["normal", "karras", "sgm_uniform"]
        draft = StudioDraft()
        draft.prompt = "девушка-рыцарь в серебряных доспехах на краю утёса, закат, ветер, детальный фон"
        draft.loras = [StudioLora(name: "silvana-style-AB10-01.safetensors")]
        recentPrompts = [draft.prompt, "дракон в облаках над горами, рассвет", "уютная кофейня в дождь, тёплый свет"]
        ready = true
        catalog = [
            LoraEntry(name: "silvana-style-AB10-01.safetensors", description: "Мягкий акварельный стиль", triggers: "silvana style", favorite: true),
            LoraEntry(name: "Alya_Kujou_Official_Art_Anima.safetensors", triggers: "alya kujou"),
            LoraEntry(name: "detail_tweaker_anima.safetensors"),
        ]
        loraNotes = Dictionary(uniqueKeysWithValues: catalog.map { entry in
            var note = LoraNote(name: entry.name, description: entry.description, triggers: entry.triggers)
            note.favorite = entry.favorite
            return (entry.name, note)
        })
        libraryReady = true
        recipes = [["id": "r1", "name": "Портрет", "version": 1, "values": draft.values] as [String: Any],
                   ["id": "r2", "name": "Пейзаж", "version": 1, "values": ["prompt": "горы, рассвет", "size": "1216x832"]] as [String: Any]]
            .compactMap(StudioRecipe.init(json:))
        recipesReady = true
        loraSets = [LoraSet(id: "s1", name: "Акварель", architecture: "anima", loras: [StudioLora(name: "silvana-style-AB10-01.safetensors", strength: 0.8)])]
        let palette: [(UInt32, UInt32)] = [(0x3B2A4D, 0xE29A6B), (0x1F3B4D, 0x9FD3C7), (0x4D2A2A, 0xF2C46D),
                                           (0x23304A, 0xB9A3E3), (0x2E4031, 0xD9E3A3), (0x402B3A, 0xE3A3C4)]
        jobs = palette.enumerated().map { index, colors in
            var job = StudioJob(id: "p\(index)")
            job.prompt = draft.prompt
            job.status = "done"
            job.images = 1
            job.width = index % 3 == 1 ? 832 : 1024
            job.height = index % 3 == 1 ? 1216 : 1024
            job.steps = 30
            job.seed = 418_204_771 + index * 97
            job.model = "anima_baseV10.safetensors"
            job.created = 1_700_000_000 - Double(index) * 60
            job.favorite = index == 2
            Self.paint(job, colors)
            return job
        }
    }

    /// Снимки окон Klein: референсы — арты студии, две рамки.
    func previewKlein() {
        config?.models.append("flux3-image-klein-9b.safetensors")
        config?.upsampler = true
        draft.model = "flux3-image-klein-9b.safetensors"
        draft.references = jobs.prefix(2).map(StudioReference.init(art:))
        var knight = StudioBox(x: 0.12, y: 0.2, w: 0.4, h: 0.62)
        knight.desc = "рыцарь в серебряных доспехах"
        var sign = StudioBox(x: 0.6, y: 0.08, w: 0.32, h: 0.16)
        sign.type = "text"
        sign.text = "Рассвет"
        draft.boxes = [knight, sign]
    }

    private func previewGenerate() {
        var job = StudioJob(id: "p\(Int(Date().timeIntervalSince1970 * 1000))")
        job.prompt = draft.prompt
        job.status = "generating"
        job.progress = 0
        job.model = draft.model
        (job.width, job.height) = draft.dimensions
        job.steps = draft.steps
        jobs.insert(job, at: 0)
        selectedID = nil
        Task {
            // ~3.6 с: автотест успевает увидеть «Создаю арт» (стеклу iOS 26 нужно время «успокоиться»).
            for step in 1...4 {
                try? await Task.sleep(nanoseconds: 900_000_000)
                replace(job.id) { $0.progress = step * 25 }
            }
            replace(job.id) { item in
                item.status = "done"
                item.images = 1
                item.seed = 77_123_456
                Self.paint(item, (0x1D2B45, 0xF0B37E))
            }
            Haptics.success()
        }
    }

    /// Градиент вместо арта: в симуляторе нет сервера.
    private static func paint(_ job: StudioJob, _ colors: (UInt32, UInt32)) {
        let size = CGSize(width: CGFloat(job.width) / 4, height: CGFloat(job.height) / 4)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let space = CGColorSpaceCreateDeviceRGB()
            let start = UIColor(Color(hex: colors.0)).cgColor
            let end = UIColor(Color(hex: colors.1)).cgColor
            if let gradient = CGGradient(colorsSpace: space, colors: [start, end] as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            UIColor.white.withAlphaComponent(0.18).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: size.width * 0.55, y: size.height * 0.12,
                                                     width: size.width * 0.28, height: size.width * 0.28))
        }
        for suffix in ["t", "p", "o"] { ImageStore.put(image, key: "art:\(job.id):\(suffix)") }
    }
}

extension StudioDraft {
    /// Все числа черновика — как набраны.
    var numbers: [String] { [seed, width, height, String(steps), String(cfg), String(denoise)] }

    /// Значения в формате сервера — для сравнения правок.
    var values: [String: Any] {
        var result: [String: Any] = [
            "prompt": prompt, "negative": negative, "model": model, "sampler": sampler, "scheduler": scheduler,
            "denoise": denoise, "size": size, "width": Int(width).map { $0 as Any } ?? width,
            "height": Int(height).map { $0 as Any } ?? height, "steps": steps, "cfg": cfg, "seed": seed,
            "loras": loras.map(\.json),
        ]
        if StudioModels.isKlein(model) {
            result["upsample_prompt"] = upsample
            result["references"] = references.map(\.json)
            result["bboxes"] = boxes.map(\.json)
        }
        return result
    }
}
