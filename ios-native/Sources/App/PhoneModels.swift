import CryptoKit
import Foundation
import Observation
import UIKit

/// Модели на самом iPhone: список файлов, скачивание с Hugging Face, токен, загрузка в движок и выгрузка.
@MainActor
@Observable
final class PhoneModels {
    /// Идущая или прерванная загрузка файла.
    struct Download: Identifiable, Equatable {
        enum State: Equatable {
            case preparing, running
            /// Скачано, сверяется контрольная сумма.
            case checking
            case failed(String)
        }

        /// Имя файла модели (у модели из частей — первой) или `Vision/<модель>`.
        let file: String
        let repo: String
        /// Что качается — для повтора; после перезапуска приложения неизвестно.
        var source: HFFile?
        var received: Int64 = 0
        var total: Int64 = 0
        var state: State = .preparing
        var meter = TransferMeter()
        /// Сколько получено у каждой части и какие части уже проверены.
        var pieces: [String: Int64] = [:]
        var checked: Set<String> = []
        var id: String { file }
        var progress: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
        var isFailed: Bool {
            if case .failed = state { return true }
            return false
        }
    }

    /// С каким контекстом и сжатием кэша загрузится модель.
    struct Plan: Equatable {
        var context: Int
        var cache: PhoneCacheTypes
        /// Контекст уменьшен: в прошлый раз приложение закрылось при работе с этой моделью.
        var reduced = false
    }

    var installed: [PhoneModel] = []
    var downloads: [String: Download] = [:] {
        didSet {
            let active = downloads.values.contains { !$0.isFailed }
            if active != hasActiveDownloads { hasActiveDownloads = active }
            let keys = downloads.keys.sorted()
            if keys != downloadKeys { downloadKeys = keys }
        }
    }
    /// Какие загрузки есть — для окон: сами `downloads` меняются четыре раза в секунду.
    private(set) var downloadKeys: [String] = []
    /// Файл, который сейчас копируется из «Файлов».
    private(set) var importing: String?
    /// Идёт хотя бы одна загрузка (упавшая не считается). Для шторки: она перерисовывается, только когда
    /// загрузки начались или кончились, а не на каждый кусок файла (аудит 20.11.2026).
    private(set) var hasActiveDownloads = false
    var hasToken = false

    var query = ""
    var results: [HFRepo] = []
    var searching = false
    var searchError: String?
    var files: [String: [HFFile]] = [:]
    var filesError: [String: String] = [:]
    /// Проекторы картинок (`mmproj`) в репозиториях: качаются вместе с моделью.
    var projectors: [String: [HFFile]] = [:]
    /// Модели, у которых на телефоне есть проектор картинок (файл `Models/Vision/<модель>`).
    var visionModels: Set<String> = []

    /// Модель в памяти движка и её контекст.
    private(set) var loadedFile: String?
    private(set) var contextSize = 0
    /// Чем сжат кэш загруженной модели.
    private(set) var loadedCache: PhoneCacheTypes?
    /// Модель, которая сейчас загружается, и сколько сделано (0…1).
    private(set) var loadingFile: String?
    private(set) var loadProgress = 0.0
    var loading: Bool { loadingFile != nil }
    /// Сколько ответов модели телефона готовится или пишется.
    private var running = 0
    var generating: Bool { running > 0 }
    /// Какая модель отвечает: пока это не кончится, другую не загрузить.
    @ObservationIgnored private var runningFile: String?
    /// Пока читается заголовок, выбор пользователя может измениться.
    @ObservationIgnored private var preloadToken: UUID?
    var notice: String?
    /// Сведения из заголовков файлов (шаблон, рассуждения, обучающий контекст).
    var infos: [String: GGUFInfo] = [:]
    /// Замеры памяти и итоги проверки скорости — по моделям.
    private(set) var measures: [String: PhoneMeasure] = [:]
    private(set) var benches: [String: PhoneBench] = [:]
    /// Модель, которую сейчас проверяют.
    private(set) var checking: String?
    /// «Загружать заранее» и «Держать в памяти».
    var preloadEnabled = UserDefaults.standard.object(forKey: PhoneKeep.preloadKey) as? Bool ?? true {
        didSet {
            guard !isPreview else { return }
            UserDefaults.standard.set(preloadEnabled, forKey: PhoneKeep.preloadKey)
        }
    }
    var keep = PhoneKeep(rawValue: UserDefaults.standard.string(forKey: PhoneKeep.key) ?? "") ?? .auto {
        didSet {
            guard !isPreview else { return }
            UserDefaults.standard.set(keep.rawValue, forKey: PhoneKeep.key)
            rearm()
        }
    }

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored let runner = LlamaRunner()
    @ObservationIgnored private var resumeData: [String: DownloadCenter.Resume] = [:]
    /// Начатая загрузка: по ней после перезапуска видно, что докачать и что сверить.
    private struct Pending: Codable {
        var repo: String
        var parts: [HFFile.Part]
    }
    @ObservationIgnored private var pending: [String: Pending] = [:]
    /// Отменённые загрузки: их запоздавшие события не нужны.
    @ObservationIgnored private var cancelled: Set<String> = []
    @ObservationIgnored private var started = false
    /// С какими настройками загружена модель: другие — загрузить заново.
    @ObservationIgnored private var loadedKey = ""
    @ObservationIgnored private var loadTask: Task<Void, Error>?
    /// Модель уходит из памяти: новая загрузка ждёт, иначе замер памяти «до загрузки» был бы неверным.
    @ObservationIgnored private var unloadTask: Task<Void, Never>?
    @ObservationIgnored private var keepTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundToken = UIBackgroundTaskIdentifier.invalid
    /// Сколько приложение могло занять, когда модели в памяти не было.
    @ObservationIgnored private var idleAvailable: Int64 = 0
    @ObservationIgnored private var visionSizes: [String: Int64] = [:]
    @ObservationIgnored private var lastWarning = Date.distantPast
    @ObservationIgnored private var warnings = 0
    /// Отметка защиты от вылета; в фоне она снята только на диске.
    @ObservationIgnored private var guarded: [String: Any]?

    static let tokenKey = "hf_token"
    /// Ключ размера контекста в параметрах модели (`model_configs` на ПК). Нет значения — «Авто».
    static let contextKey = "phone_context"
    static let contextChoices = [2048, 4096, 8192, 16384, 32768, 65536]
    /// Из чего выбирает «Авто».
    private static let autoContexts = [4096, 8192, 16384, 32768, 65536]
    private static let guardKey = "phone_guard"
    private static let safeKey = "phone_safe"
    private static let countedKey = "phone_weights_counted"
    private static let measuresKey = "phone_measures"
    private static let benchesKey = "phone_benches"

    private var isPreview: Bool { app?.preview != nil }

    /// Пункты группы «На телефоне» в выборе модели — со своим именем, если его задали.
    var options: [ModelOption] {
        let profiles = app?.settings.modelProfiles ?? [:]
        return installed.map { ModelOption(id: $0.chatID, name: ChatConfig.modelName($0.chatID, profiles: profiles),
                                           group: .phone, loaded: $0.file == loadedFile) }
    }

    // MARK: - Запуск

    func start() {
        guard !started, !isPreview else { return }
        started = true
        hasToken = !(Keychain.get(Self.tokenKey) ?? "").isEmpty
        restoreRecords()
        if let data = try? Data(contentsOf: Self.pendingURL) {
            pending = (try? JSONDecoder().decode([String: Pending].self, from: data)) ?? [:]
        }
        reloadInstalled()
        checkGuard()
        DownloadCenter.shared.owner = self
        // Без начатых загрузок обращаться к системной службе незачем: каждая записана в `pending` ещё до старта.
        if !pending.isEmpty { DownloadCenter.shared.reattach() }
        Task { await restoreDownloads() }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.memoryWarning() }
        }
        // Шторка уведомлений, переключение приложений — ответ ждёт и продолжается сам.
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.runner.pause() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        // В фоне iOS не даёт работать видеочипу: память разговора — в файл, ответ продолжится после возвращения.
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enterBackground() }
        }
    }

    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appendingPathComponent("Models", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // Модели весят гигабайты — в резервную копию iCloud их не кладём.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return url
    }

    nonisolated private static var indexURL: URL { folder.appendingPathComponent("models.json") }
    nonisolated private static var pendingURL: URL { folder.appendingPathComponent("downloads.json") }

    nonisolated static func path(of file: String) -> URL { folder.appendingPathComponent(file) }

    /// Загрузки проекторов помечены этой папкой: `Vision/<файл модели>`.
    nonisolated static let visionPrefix = "Vision/"

    nonisolated static func visionKey(for model: String) -> String { visionPrefix + model }

    /// Файл проектора картинок модели (может ещё не существовать).
    nonisolated static func visionPath(for model: String) -> URL { path(of: visionKey(for: model)) }

    /// Проектор картинок скачанной модели — если он есть на телефоне.
    func visionFile(for model: String) -> URL? {
        visionModels.contains(model) ? Self.visionPath(for: model) : nil
    }

    nonisolated private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// Список сверяется с папкой: файлы без записи добавляются, записи без файлов убираются. Модель из частей —
    /// одна запись по первой части, если на месте все.
    func reloadInstalled() {
        let written = (try? JSONDecoder().decode([PhoneModel].self, from: Data(contentsOf: Self.indexURL))) ?? []
        var list = written
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [])
        // Файлы начатых загрузок моделью ещё не считаются: их сперва надо докачать и сверить.
        let unfinished = Set(pending.values.flatMap { $0.parts.map(\.file) })
        let models = names.filter { name in
            guard name.lowercased().hasSuffix(".gguf"), !unfinished.contains(name) else { return false }
            guard let part = PhoneSplit.parse(name), part.count > 1 else { return true }
            return part.index == 1 && PhoneSplit.names(name).allSatisfy { names.contains($0) }
        }
        list.removeAll { !models.contains($0.file) }
        for name in models where !list.contains(where: { $0.file == name }) {
            list.append(PhoneModel(file: name, repo: nil, size: Self.modelSize(name), added: Date().timeIntervalSince1970))
        }
        installed = list.sorted { $0.added > $1.added }
        let projectors = (try? FileManager.default.contentsOfDirectory(atPath: Self.path(of: "Vision").path)) ?? []
        visionModels = Set(projectors).intersection(installed.map(\.file))
        visionSizes = [:]
        for model in visionModels { visionSizes[model] = Self.fileSize(Self.visionPath(for: model)) }
        // Файл зрения, у которого нет ни модели, ни её загрузки: в списке его не видно, удалить нечем.
        for name in projectors where !visionModels.contains(name) && pending[name] == nil && pending[Self.visionKey(for: name)] == nil {
            try? FileManager.default.removeItem(at: Self.visionPath(for: name))
        }
        if installed != written { saveIndex() }
    }

    nonisolated private static func modelSize(_ file: String) -> Int64 {
        PhoneSplit.names(file).reduce(0) { $0 + fileSize(path(of: $1)) }
    }

    private func saveIndex() {
        guard !isPreview, let data = try? JSONEncoder().encode(installed) else { return }
        try? data.write(to: Self.indexURL, options: .atomic)
    }

    // MARK: - Память

    /// Пределы телефона для модели: сколько свободно приложению без неё и сколько даёт видеочип.
    var limits: PhoneMemory.Limits {
        if isPreview { return PhoneMemory.Limits(app: 6_400_000_000, metal: 8_590_000_000) }
        // Пока модель в памяти, свободного меньше — берём то, что было до её загрузки.
        let free = loadedFile == nil && loadingFile == nil ? PhoneMemoryProbe.available() : idleAvailable
        return PhoneMemory.Limits(app: free, metal: PhoneMemoryProbe.metalLimit,
                                  weightsCounted: UserDefaults.standard.bool(forKey: Self.countedKey))
    }

    var diskFree: Int64 {
        let values = try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    var diskUsed: Int64 { installed.reduce(0) { $0 + $1.size } }

    /// Сколько памяти нужно модели с таким контекстом. `file` — уже скачанная: тогда кэш считается по её заголовку.
    func need(_ size: Int64, context: Int, cache: PhoneCacheTypes, file: String? = nil) -> PhoneMemory.Need {
        let info = file.flatMap { infos[$0] }
        return PhoneMemory.Need(weights: max(0, size - (info?.lazyBytes ?? 0)),
                                cache: info?.kvBytes(context: context, cache: cache) ?? PhoneMemory.roughCache(context, cache),
                                vision: file.flatMap { visionSizes[$0] } ?? 0)
    }

    /// Хватит ли памяти на ещё не скачанный файл — с наименьшим контекстом «Авто».
    func fit(_ size: Int64) -> PhoneMemory.Fit {
        PhoneMemory.fit(need(size, context: Self.autoContexts[0], cache: .q8), limits)
    }

    /// Сколько займёт скачанная модель с её настройками и хватит ли памяти.
    func outlook(_ model: PhoneModel) -> (need: PhoneMemory.Need, fit: PhoneMemory.Fit) {
        let chosen = plan(model.file)
        let bytes = need(model.size, context: chosen.context, cache: chosen.cache, file: model.file)
        return (bytes, PhoneMemory.fit(bytes, limits))
    }

    // MARK: - Сведения о модели

    /// Читает заголовок файла один раз (в фоне: у больших словарей это десятки миллисекунд).
    func loadInfo(_ file: String) async {
        guard infos[file] == nil else { return }
        if isPreview {
            infos[file] = PreviewScene.phoneInfo(file)
            return
        }
        let url = Self.path(of: file)
        if let info = await Task.detached(priority: .utility, operation: { GGUFInfo.read(url: url) }).value {
            infos[file] = info
        }
    }

    private func saved(_ file: String) -> [String: Any] {
        ChatConfig.dict(app?.settings.modelConfigs[PhoneModelID.make(file: file)])
    }

    /// Варианты контекста не больше обучающего.
    func contextChoices(_ file: String) -> [Int] { Self.fitting(Self.contextChoices, infos[file]?.trainContext) }

    private static func fitting(_ choices: [Int], _ trained: Int?) -> [Int] {
        let list = choices.filter { $0 <= trained ?? choices.last! }
        return list.isEmpty ? [choices[0]] : list
    }

    /// Размер контекста из настроек модели; `nil` — «Авто».
    func contextSetting(_ file: String) -> Int? {
        guard let value = ChatParameters.number(saved(file)[Self.contextKey]).map({ Int($0) }),
              Self.contextChoices.contains(value) else { return nil }
        return value
    }

    /// «KV-кэш» из настроек модели.
    func kvSetting(_ file: String) -> PhoneKV {
        PhoneKV(rawValue: ChatConfig.text(saved(file)[PhoneKV.key]) ?? "") ?? .auto
    }

    /// С каким контекстом и сжатием кэша загрузится модель.
    func plan(_ file: String) -> Plan {
        // Загруженная — с тем, с чем загружена: свободной памяти сейчас меньше, и «Авто» насчитало бы другое.
        if loadedFile == file, loadedKey == key(file), contextSize > 0 {
            return Plan(context: contextSize, cache: loadedCache ?? .q8)
        }
        let size = installed.first { $0.file == file }?.size ?? 0
        let trained = infos[file]?.trainContext
        let choices = contextSetting(file).map { Self.fitting([$0], nil) } ?? Self.fitting(Self.autoContexts, trained)
        let best = PhoneMemory.plan(contexts: choices, order: kvSetting(file).order, limits: limits) { context, cache in
            need(size, context: context, cache: cache, file: file)
        }
        var plan = Plan(context: best.context, cache: best.cache)
        if let safe = safeContexts[file], safe < plan.context {
            plan.context = safe
            plan.reduced = true
        }
        return plan
    }

    /// Настройки, от которых зависит загрузка.
    private func key(_ file: String) -> String {
        let context = contextSetting(file).map(String.init) ?? "auto"
        return [file, context, kvSetting(file).rawValue, mtpWanted(file) ? "mtp" : "", visionModels.contains(file) ? "eye" : "",
                safeContexts[file].map(String.init) ?? ""].joined(separator: "|")
    }

    // MARK: - Защита от вылета

    private var safeContexts: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: Self.safeKey) as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.safeKey) }
    }

    /// Контекст выбрали заново — прежнее уменьшение больше не действует.
    func clearSafe(_ file: String) {
        safeContexts[file] = nil
    }

    /// Отметка стоит с начала загрузки до первого ответа: осталась — приложение закрылось посреди работы.
    private func setGuard(_ file: String, context: Int) {
        guarded = ["file": file, "context": context]
        UserDefaults.standard.set(guarded, forKey: Self.guardKey)
    }

    private func clearGuard() {
        guarded = nil
        UserDefaults.standard.removeObject(forKey: Self.guardKey)
    }

    private func checkGuard() {
        guard let mark = UserDefaults.standard.dictionary(forKey: Self.guardKey) else { return }
        clearGuard()
        guard let file = mark["file"] as? String, let context = mark["context"] as? Int,
              installed.contains(where: { $0.file == file }) else { return }
        let half = max(2048, context / 2)
        safeContexts[file] = half
        notice = "В прошлый раз приложение закрылось, пока работала модель «\(PhoneModelNames.title(file))», — похоже, не хватило памяти. Контекст уменьшен до \(half / 1024)K."
    }

    // MARK: - Замеры

    private func restoreRecords() {
        func read<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        measures = read(Self.measuresKey, [String: PhoneMeasure].self) ?? [:]
        benches = read(Self.benchesKey, [String: PhoneBench].self) ?? [:]
    }

    private func saveRecords() {
        guard !isPreview else { return }
        if let data = try? JSONEncoder().encode(measures) { UserDefaults.standard.set(data, forKey: Self.measuresKey) }
        if let data = try? JSONEncoder().encode(benches) { UserDefaults.standard.set(data, forKey: Self.benchesKey) }
    }

    /// Первый ответ после загрузки: замер памяти закончен, приложение цело.
    private func answered() {
        clearGuard()
        guard let file = loadedFile, var measure = measures[file], measure.answered == nil,
              let model = installed.first(where: { $0.file == file }) else { return }
        measure.answered = PhoneMemoryProbe.sample()
        measures[file] = measure
        let bytes = need(model.size, context: measure.context, cache: loadedCache ?? .q8, file: file)
        if let counted = measure.weightsCounted(need: bytes) { UserDefaults.standard.set(counted, forKey: Self.countedKey) }
        saveRecords()
    }

    /// «Проверить на этом iPhone»: загрузка с нуля, чтение 512 токенов и 64 токена ответа.
    func check(_ file: String) async {
        guard checking == nil, !generating, installed.contains(where: { $0.file == file }) else { return }
        if isPreview { return }
        checking = file
        defer { checking = nil }
        await unload()
        let started = Date()
        do {
            try await ensureLoaded(file)
            let seconds = Date().timeIntervalSince(started)
            running += 1
            runningFile = file
            stayAwake()
            defer {
                running -= 1
                if running == 0 { runningFile = nil }
                stayAwake()
            }
            let speed = try await runner.bench()
            benches[file] = PhoneBench(date: Date().timeIntervalSince1970, loadSeconds: seconds, readPerSecond: speed.readPerSecond,
                                       answerPerSecond: speed.answerPerSecond, peak: speed.peak, left: speed.left,
                                       metal: speed.metal, context: contextSize, cache: (loadedCache ?? .q8).title)
            answered()
            saveRecords()
            Haptics.success()
        } catch is PhoneLoadCancelled {
        } catch {
            notice = (error as? PhoneEngineError)?.message ?? error.localizedDescription
            Haptics.error()
        }
        rearm()
    }

    // MARK: - Токен

    func setToken(_ raw: String?) {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Keychain.set(token.isEmpty ? nil : token, for: Self.tokenKey)
        hasToken = !token.isEmpty
        files = [:]
        filesError = [:]
    }

    private var token: String? {
        let value = Keychain.get(Self.tokenKey) ?? ""
        return value.isEmpty ? nil : value
    }

    // MARK: - Hugging Face

    private func hfRequest(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("LLMChat-iOS", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPreview {
            results = PreviewScene.phoneRepos.filter { text.isEmpty || $0.id.localizedCaseInsensitiveContains(text) }
            return
        }
        var components = URLComponents(string: "https://huggingface.co/api/models")!
        components.queryItems = [
            URLQueryItem(name: "filter", value: "gguf"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "40"),
        ] + (text.isEmpty ? [] : [URLQueryItem(name: "search", value: text)])
        searching = true
        searchError = nil
        defer { searching = false }
        do {
            let (data, response) = try await URLSession.shared.data(for: hfRequest(components.url!))
            try Self.check(response, data: data)
            let list = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
            results = list.compactMap(HFRepo.init(json:))
            searchError = results.isEmpty ? "Ничего не нашлось. Попробуйте другое название." : nil
        } catch where Self.wasCancelled(error) {
        } catch {
            searchError = (error as? PhoneEngineError)?.message ?? "Hugging Face недоступен. Проверьте интернет."
        }
    }

    func loadFiles(_ repo: String) async {
        if isPreview {
            files[repo] = PreviewScene.phoneFiles
            return
        }
        let path = repo.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        guard let url = URL(string: "https://huggingface.co/api/models/\(path)/tree/main?recursive=true") else { return }
        filesError[repo] = nil
        do {
            let (data, response) = try await URLSession.shared.data(for: hfRequest(url))
            try Self.check(response, data: data)
            let tree = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            let list = HFFile.list(tree)
            projectors[repo] = HFFile.projectors(tree)
            files[repo] = list
            filesError[repo] = list.isEmpty ? "В репозитории нет файлов GGUF, которые можно скачать на телефон." : nil
        } catch where Self.wasCancelled(error) {
        } catch {
            filesError[repo] = (error as? PhoneEngineError)?.message ?? "Не удалось получить список файлов."
        }
    }

    /// Ушли со страницы раньше ответа: это не сбой. `URLSession` сообщает об отмене своей ошибкой.
    private static func wasCancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    private static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403:
            throw PhoneEngineError(message: "Модель закрыта. Добавьте токен Hugging Face и примите условия модели на её странице.")
        case 404: throw PhoneEngineError(message: "Не найдено на Hugging Face.")
        case 429: throw PhoneEngineError(message: "Hugging Face просит подождать. Попробуйте через минуту.")
        default: throw PhoneEngineError(message: "Hugging Face ответил ошибкой \(http.statusCode).")
        }
    }

    // MARK: - Скачивание

    private func busy(_ key: String) -> Bool { downloads[key].map { !$0.isFailed } ?? false }

    /// Запоминает начатую загрузку (или забывает законченную) и на случай перезапуска.
    private func note(_ key: String, _ item: Pending?) {
        pending[key] = item
        guard !isPreview, let data = try? JSONEncoder().encode(pending) else { return }
        try? data.write(to: Self.pendingURL, options: .atomic)
    }

    /// Загрузки, начатые до перезапуска: идущие видны, скачанные сверяются, прерванные ждут «Повторить».
    private func restoreDownloads() async {
        for (key, item) in pending {
            let file = HFFile(parts: item.parts)
            let active = await DownloadCenter.shared.active(key: key)
            if downloads[key] != nil {
                downloads[key]?.source = file
                continue
            }
            let vision = key.hasPrefix(Self.visionPrefix)
            let targets = item.parts.map { vision ? key : $0.file }
            var row = Download(file: key, repo: item.repo, source: file, total: file.size)
            if !active.isEmpty {
                row.state = .running
                downloads[key] = row
            } else if zip(item.parts, targets).allSatisfy({ present($0, at: $1) }) {
                row.state = .checking
                row.received = file.size
                for (part, target) in zip(item.parts, targets) { row.pieces[target] = part.size }
                downloads[key] = row
                for (part, target) in zip(item.parts, targets) {
                    await accept(DownloadCenter.Tag(file: target, repo: item.repo, path: part.path, group: key, total: file.size, sha: part.sha))
                }
            } else {
                row.state = .failed("Загрузка прервалась.")
                downloads[key] = row
            }
        }
    }

    /// Часть уже скачана раньше (загрузку прерывали).
    private func present(_ part: HFFile.Part, at target: String) -> Bool {
        part.size > 0 && Self.fileSize(Self.path(of: target)) == part.size
    }

    func download(repo: String, file: HFFile) async {
        let name = file.file
        guard !busy(name) else { return }
        if installed.contains(where: { $0.file == name }) {
            notice = "Эта модель уже на телефоне."
            return
        }
        let left = file.parts.reduce(Int64(0)) { $0 + (present($1, at: $1.file) ? 0 : $1.size) }
        if !isPreview, left > 0, diskFree > 0, left + 500_000_000 > diskFree {
            notice = "Не хватает места: нужно \(PhoneMemory.gigabytes(left)), свободно \(PhoneMemory.gigabytes(diskFree))."
            return
        }
        Haptics.tap()
        downloads[name] = Download(file: name, repo: repo, source: file, total: file.size)
        if isPreview {
            downloads[name]?.state = .running
            downloads[name]?.received = file.size * 2 / 5
            return
        }
        cancelled.remove(name)
        note(name, Pending(repo: repo, parts: file.parts))
        guard await fetch(file, key: name, repo: repo, place: { $0.file }) else { return }
        // Модель умеет смотреть на картинки — проектор (mmproj) из того же репозитория качается следом.
        if let projector = HFFile.bestProjector(projectors[repo] ?? []) {
            await downloadVision(repo: repo, projector: projector, model: name)
        }
    }

    /// Ставит в загрузку все части файла. `place` — под каким именем положить часть.
    private func fetch(_ file: HFFile, key: String, repo: String, place: (HFFile.Part) -> String) async -> Bool {
        do {
            // При повторе другие части могли качаться дальше — второй раз они не нужны, как и уже скачанные.
            let active = await DownloadCenter.shared.active(key: key)
            for part in file.parts {
                let target = place(part)
                if active.contains(target) { continue }
                if file.parts.count > 1, present(part, at: target) {
                    downloads[key]?.pieces[target] = part.size
                    downloads[key]?.checked.insert(target)
                    continue
                }
                let tag = DownloadCenter.Tag(file: target, repo: repo, path: part.path, group: key, total: file.size, sha: part.sha)
                guard try await begin(tag) else { return false }
            }
            if downloads[key]?.isFailed == false { downloads[key]?.state = .running }
            return true
        } catch {
            downloads[key]?.state = .failed((error as? PhoneEngineError)?.message ?? "Не удалось начать скачивание.")
            return false
        }
    }

    /// Качает файл по свежей ссылке — с того места, где он прервался. `false` — загрузку отменили, пока спрашивали адрес.
    private func begin(_ tag: DownloadCenter.Tag) async throws -> Bool {
        let url = try await resolve(repo: tag.repo, path: tag.path ?? tag.file)
        guard downloads[tag.key] != nil else { return false }
        var tag = tag
        tag.until = DownloadCenter.deadline(url)
        DownloadCenter.shared.start(url: url, tag: tag, resume: resumeData.removeValue(forKey: tag.file))
        return true
    }

    /// Ссылка истекла раньше, чем файл скачался (связь пропадала надолго): загрузка идёт дальше по новой.
    func renew(_ tag: DownloadCenter.Tag) {
        guard !cancelled.contains(tag.key), downloads[tag.key]?.isFailed != true else { return }
        var item = downloads[tag.key] ?? Download(file: tag.key, repo: tag.repo, total: tag.total ?? 0)
        item.pieces[tag.file] = 0
        item.received = item.pieces.values.reduce(0, +)
        item.state = .running
        downloads[tag.key] = item
        Task {
            do {
                _ = try await begin(tag)
            } catch {
                failed(tag, message: (error as? PhoneEngineError)?.message ?? "Не удалось продолжить скачивание.", resume: nil)
            }
        }
    }

    /// Проектор картинок для уже скачанной модели (её репозиторий известен).
    func addVision(for item: PhoneModel) async {
        guard let repo = item.repo else {
            notice = "Модель добавлена из «Файлов» — откуда брать файл зрения, неизвестно."
            return
        }
        if projectors[repo] == nil { await loadFiles(repo) }
        guard let projector = HFFile.bestProjector(projectors[repo] ?? []) else {
            notice = "В репозитории этой модели нет файла зрения (mmproj) — она понимает только текст."
            return
        }
        await downloadVision(repo: repo, projector: projector, model: item.file)
    }

    private func downloadVision(repo: String, projector: HFFile, model: String) async {
        let key = Self.visionKey(for: model)
        guard !busy(key), !visionModels.contains(model) else { return }
        downloads[key] = Download(file: key, repo: repo, source: projector, total: projector.size)
        if isPreview {
            downloads[key]?.state = .running
            return
        }
        cancelled.remove(key)
        note(key, Pending(repo: repo, parts: projector.parts))
        try? FileManager.default.createDirectory(at: Self.path(of: "Vision"), withIntermediateDirectories: true)
        _ = await fetch(projector, key: key, repo: repo, place: { _ in key })
    }

    /// Адрес файла на CDN. Токен нужен только самому Hugging Face: подписанная ссылка CDN
    /// с заголовком авторизации не работает, а фоновая загрузка не даёт его убрать на переадресации.
    private func resolve(repo: String, path: String) async throws -> URL {
        let encoded = (repo + "/resolve/main/" + path).split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        guard let url = URL(string: "https://huggingface.co/" + encoded) else {
            throw PhoneEngineError(message: "Неверный адрес файла.")
        }
        let (data, response) = try await URLSession.shared.data(for: hfRequest(url, method: "HEAD"), delegate: RedirectStopper())
        guard let http = response as? HTTPURLResponse else { return url }
        if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location"),
           let target = URL(string: location, relativeTo: url)?.absoluteURL {
            return target
        }
        try Self.check(response, data: data)
        return url
    }

    func cancelDownload(_ key: String) {
        DownloadCenter.shared.cancel(key: key)
        cancelled.insert(key)
        downloads[key] = nil
        note(key, nil)
        let names = PhoneSplit.names(key)
        for name in names { resumeData[name] = nil }
        // Скачанные части без остальных и файл, который ещё сверялся, не нужны.
        let vision = key.hasPrefix(Self.visionPrefix)
        let accepted = vision ? visionModels.contains(String(key.dropFirst(Self.visionPrefix.count)))
                              : installed.contains { $0.file == key }
        guard !isPreview, !accepted else { return }
        for name in names { try? FileManager.default.removeItem(at: Self.path(of: name)) }
        if !vision { dropVision(key) }
    }

    /// Файл зрения качается вместе с моделью и без неё не нужен — ни скачанный, ни начатый.
    private func dropVision(_ model: String) {
        let key = Self.visionKey(for: model)
        visionModels.remove(model)
        visionSizes[model] = nil
        if downloads[key] != nil { cancelDownload(key) }
        if !isPreview { try? FileManager.default.removeItem(at: Self.visionPath(for: model)) }
    }

    func retry(_ item: Download) async {
        // Второе нажатие, пока спрашивается список файлов, начало бы загрузку дважды.
        guard downloads[item.file]?.isFailed == true else { return }
        downloads[item.file]?.state = .preparing
        func stop() {
            let text = filesError[item.repo] ?? "Не удалось найти этот файл на Hugging Face."
            notice = text
            downloads[item.file]?.state = .failed(text)
        }
        if item.file.hasPrefix(Self.visionPrefix) {
            let model = String(item.file.dropFirst(Self.visionPrefix.count))
            if item.source == nil, projectors[item.repo] == nil { await loadFiles(item.repo) }
            guard let projector = item.source ?? HFFile.bestProjector(projectors[item.repo] ?? []) else { return stop() }
            downloads[item.file] = nil
            await downloadVision(repo: item.repo, projector: projector, model: model)
            return
        }
        // После перезапуска приложения состав файла неизвестен — спросить у Hugging Face.
        if item.source == nil, files[item.repo] == nil { await loadFiles(item.repo) }
        guard let file = item.source ?? files[item.repo]?.first(where: { $0.file == item.file }) else { return stop() }
        downloads[item.file] = nil
        await download(repo: item.repo, file: file)
    }

    // События фоновой загрузки (из `DownloadCenter`).
    func progress(_ tag: DownloadCenter.Tag, received: Int64, total: Int64) {
        guard !cancelled.contains(tag.key) else { return }
        var item = downloads[tag.key] ?? Download(file: tag.key, repo: tag.repo)
        item.pieces[tag.file] = received
        item.received = item.pieces.values.reduce(0, +)
        if let whole = tag.total, whole > 0 { item.total = whole } else if total > 0 { item.total = total }
        // Одна из частей не скачалась — загрузка ждёт «Повторить», даже если остальные ещё идут.
        if !item.isFailed { item.state = .running }
        item.meter.add(bytes: item.received, at: Date().timeIntervalSince1970)
        downloads[tag.key] = item
    }

    func finished(_ tag: DownloadCenter.Tag, size: Int64) {
        guard !cancelled.contains(tag.key) else {
            try? FileManager.default.removeItem(at: Self.path(of: tag.file))
            return
        }
        var item = downloads[tag.key] ?? Download(file: tag.key, repo: tag.repo, total: tag.total ?? size)
        item.pieces[tag.file] = size
        item.received = item.pieces.values.reduce(0, +)
        downloads[tag.key] = item
        Task { await accept(tag) }
    }

    /// Скачанное сверяется с контрольной суммой Hugging Face; когда на месте все части, модель готова.
    private func accept(_ tag: DownloadCenter.Tag) async {
        let key = tag.key
        let url = Self.path(of: tag.file)
        if let sha = tag.sha {
            if let item = downloads[key], !item.isFailed, item.total > 0, item.received >= item.total { downloads[key]?.state = .checking }
            let actual = await Task.detached(priority: .utility, operation: { PhoneModels.sha256(url) }).value
            // Загрузку отменили, пока шла сверка.
            guard downloads[key] != nil else { return }
            // Не прочитался — тоже ошибка: непроверенный файл моделью не считается.
            guard actual == sha else {
                try? FileManager.default.removeItem(at: url)
                downloads[key]?.pieces[tag.file] = nil
                downloads[key]?.state = .failed("Файл скачался с ошибкой. Скачайте его ещё раз.")
                return
            }
        }
        if key.hasPrefix(Self.visionPrefix) {
            downloads[key] = nil
            note(key, nil)
            let model = String(key.dropFirst(Self.visionPrefix.count))
            visionModels.insert(model)
            visionSizes[model] = Self.fileSize(url)
            Haptics.success()
            return
        }
        downloads[key]?.checked.insert(tag.file)
        // Части, скачанные до перезапуска приложения, просто лежат на месте; остальные должны быть проверены.
        let item = downloads[key]
        let ready = PhoneSplit.names(key).allSatisfy { name in
            guard FileManager.default.fileExists(atPath: Self.path(of: name).path) else { return false }
            return item?.pieces[name] == nil || item?.checked.contains(name) == true
        }
        guard ready else { return }
        note(key, nil)
        guard !installed.contains(where: { $0.file == key }) else {
            downloads[key] = nil
            return
        }
        downloads[key] = nil
        installed.insert(PhoneModel(file: key, repo: tag.repo, size: Self.modelSize(key), added: Date().timeIntervalSince1970), at: 0)
        infos[key] = nil
        saveIndex()
        Haptics.success()
    }

    func failed(_ tag: DownloadCenter.Tag, message: String, resume: Data?) {
        guard !cancelled.contains(tag.key) else { return }
        if let resume { resumeData[tag.file] = DownloadCenter.Resume(data: resume, until: tag.until) }
        var item = downloads[tag.key] ?? Download(file: tag.key, repo: tag.repo, total: tag.total ?? 0)
        item.state = .failed(message)
        downloads[tag.key] = item
    }

    /// Контрольная сумма файла; `nil` — прочитать не удалось.
    nonisolated static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let ended = autoreleasepool { () -> Bool? in
                do {
                    guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return true }
                    hash.update(data: data)
                    return false
                } catch {
                    return nil
                }
            }
            guard let ended else { return nil }
            if ended { break }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Добавление и удаление

    /// Файл из «Файлов»: копируется в папку моделей. С флешки или из облака это минуты, поэтому копия пишется в стороне и
    /// встаёт на место готовой: сорвётся — прежняя модель с тем же именем останется.
    func importFile(_ source: URL) async {
        let name = source.lastPathComponent
        guard name.lowercased().hasSuffix(".gguf") else {
            notice = "Нужен файл модели в формате GGUF."
            return
        }
        guard importing == nil else { return }
        importing = name
        defer { importing = nil }
        let target = Self.path(of: name)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gguf")
        do {
            try await Task.detached(priority: .userInitiated) {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                do {
                    try FileManager.default.copyItem(at: source, to: copy)
                } catch {
                    try? FileManager.default.removeItem(at: copy)
                    throw error
                }
            }.value
            // Под этим именем в памяти ещё прежние веса.
            if [loadedFile, loadingFile].compactMap({ $0 }).contains(where: { PhoneSplit.names($0).contains(name) }) { await unload() }
            do {
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.moveItem(at: copy, to: target)
            } catch {
                try? FileManager.default.removeItem(at: copy)
                throw error
            }
            if let part = PhoneSplit.parse(name), part.count > 1 {
                // Часть модели: запись появится, когда добавят все.
                reloadInstalled()
                let first = PhoneSplit.names(String(format: "%@-%05d-of-%05d.gguf", part.base, 1, part.count))
                let ready = first.filter { FileManager.default.fileExists(atPath: Self.path(of: $0).path) }.count
                if ready < part.count { notice = "Это часть \(part.index) из \(part.count). Добавьте остальные — сейчас есть \(ready)." }
                return
            }
            installed.removeAll { $0.file == name }
            infos[name] = nil
            installed.insert(PhoneModel(file: name, repo: nil, size: Self.fileSize(target), added: Date().timeIntervalSince1970), at: 0)
            saveIndex()
            Haptics.success()
        } catch {
            notice = "Не удалось скопировать файл: \(error.localizedDescription)"
        }
    }

    func delete(_ model: PhoneModel) async {
        if loadedFile == model.file || loadingFile == model.file { await unload() }
        if !isPreview {
            let files = PhoneSplit.names(model.file).map { Self.path(of: $0) }
            await Task.detached(priority: .userInitiated) { for url in files { try? FileManager.default.removeItem(at: url) } }.value
        }
        dropVision(model.file)
        installed.removeAll { $0.file == model.file }
        infos[model.file] = nil
        measures[model.file] = nil
        benches[model.file] = nil
        safeContexts[model.file] = nil
        saveRecords()
        saveIndex()
    }

    // MARK: - Загрузка и выгрузка

    func unload() async {
        preloadToken = nil
        if isPreview {
            loadedFile = nil
            contextSize = 0
            return
        }
        guard loadedFile != nil || loadTask != nil else {
            await unloadTask?.value
            return
        }
        keepTask?.cancel()
        runner.cancelBackground()
        cancelLoad()
        let previous = loadTask
        let leaving = unloadTask
        // Сразу, а не после выгрузки: вопрос в эту долю секунды посчитал бы, что модель ещё в памяти.
        loadedFile = nil
        loadedKey = ""
        loadedCache = nil
        contextSize = 0
        let task = Task {
            await leaving?.value
            if let previous { _ = try? await previous.value }
            await runner.unload()
            clearGuard()
        }
        unloadTask = task
        await task.value
        if unloadTask == task { unloadTask = nil }
    }

    /// Отменяет идущую загрузку: вопрос, который её ждал, вернётся в поле.
    func cancelLoad() {
        preloadToken = nil
        loadTask?.cancel()
        runner.cancelLoad()
    }

    /// Загружает модель в память, если в ней другая или настройки поменялись. Ошибка — уже текстом для пользователя,
    /// отмена — `PhoneLoadCancelled`.
    func ensureLoaded(_ file: String) async throws {
        if isPreview {
            loadedFile = file
            contextSize = Self.autoContexts[1]
            return
        }
        preloadToken = nil
        guard !Task.isCancelled else { throw PhoneLoadCancelled() }
        rearm()
        if loadTask == nil, unloadTask == nil, loadedFile == file, loadedKey == key(file) { return }
        try await scheduleLoad(file, inspect: { await self.loadInfo(file) }) {
            let wanted = self.key(file)
            if self.loadedFile == file, self.loadedKey == wanted { return }
            try await self.performLoad(file, key: wanted)
        }
    }

    /// Занимаем место до первого ожидания. Повторный запрос ждёт ту же задачу,
    /// смена модели отменяет предыдущую, даже если движок ещё не видел её файл.
    func scheduleLoad(_ file: String, inspect: @escaping @MainActor () async -> Void,
                      start: @escaping @MainActor () async throws -> Void) async throws {
        let previous = loadTask
        if let previous, loadingFile == file, !previous.isCancelled { return try await previous.value }
        if previous != nil { cancelLoad() }
        let leaving = unloadTask
        let task = Task {
            if let previous { _ = try? await previous.value }
            await leaving?.value
            guard !Task.isCancelled else { throw PhoneLoadCancelled() }
            await inspect()
            guard !Task.isCancelled else { throw PhoneLoadCancelled() }
            try await start()
        }
        loadTask = task
        loadingFile = file
        loadProgress = 0
        stayAwake()
        defer {
            if loadTask == task {
                loadTask = nil
                loadingFile = nil
                stayAwake()
            }
        }
        try await task.value
    }

    private func performLoad(_ file: String, key: String) async throws {
        runner.cancelBackground()
        guard let model = installed.first(where: { $0.file == file }) else {
            throw PhoneEngineError(message: "Модели «\(PhoneModelNames.title(file))» нет на этом телефоне. Скачайте её в окне «Модели на телефоне».")
        }
        // Другая модель сперва уходит из памяти: иначе замер «до загрузки» будет не пустым.
        if loadedFile != nil, loadedFile != file {
            await runner.unload()
            loadedFile = nil
            contextSize = 0
        }
        // Пока уходила прежняя, загрузку могли отменить.
        if Task.isCancelled { throw PhoneLoadCancelled() }
        let fresh = loadedFile == nil
        let before = PhoneMemoryProbe.sample()
        if fresh { idleAvailable = before.available }
        loadedKey = ""
        let chosen = plan(file)
        let bytes = need(model.size, context: chosen.context, cache: chosen.cache, file: file)
        // Оценка памяти только предупреждает: модель грузится всегда (веса читаются с диска
        // по мере надобности, и оценка бывает с запасом). Не хватит — iOS закроет приложение.
        let tooBig = PhoneMemory.fit(bytes, limits) == .tooBig
        let config = PhoneEngineConfig(path: Self.path(of: file).path, vision: visionFile(for: file)?.path, mtp: mtpWanted(file),
                                       context: chosen.context, cache: chosen.cache)
        setGuard(file, context: chosen.context)
        let steps = LoadSteps()
        do {
            let result = try await runner.load(config) { [weak self] value in
                guard let percent = steps.next(value) else { return }
                Task { @MainActor in
                    if self?.loadingFile == file { self?.loadProgress = percent }
                }
            }
            if Task.isCancelled {
                await runner.unload()
                throw PhoneLoadCancelled()
            }
            loadedFile = file
            loadedKey = key
            loadedCache = result.cache
            contextSize = result.context
            if fresh {
                measures[file] = PhoneMeasure(date: Date().timeIntervalSince1970, context: result.context, cache: result.cache.title,
                                              before: before, loaded: PhoneMemoryProbe.sample())
                saveRecords()
            }
            rearm()
        } catch {
            loadedFile = nil
            loadedCache = nil
            contextSize = 0
            clearGuard()
            guard tooBig, !(error is PhoneLoadCancelled) else { throw error }
            throw PhoneEngineError(message: "Модель не загрузилась — похоже, не хватило памяти: нужно около \(PhoneMemory.gigabytes(bytes.total)). Уменьшите контекст в настройках модели или выберите квантование ниже.")
        }
    }

    /// Загружает модель заранее: её выбрали или в её сессии поставили курсор. Ошибку покажет отправка.
    func preload(_ model: String) {
        preloadToken = nil
        guard preloadEnabled, PhoneModelID.isPhone(model), !isPreview else { return }
        let file = PhoneModelID.file(of: model)
        let device = ProcessInfo.processInfo
        // На горячем телефоне и в экономии энергии — только при отправке.
        guard !device.isLowPowerModeEnabled, device.thermalState == .nominal || device.thermalState == .fair,
              loadTask == nil, !generating, checking == nil, let item = installed.first(where: { $0.file == file }),
              loadedFile != file || loadedKey != key(file), UIApplication.shared.applicationState == .active else { return }
        let token = UUID()
        preloadToken = token
        Task {
            // Поле ввода и окно выбора в это время ещё движутся: чтение гигабайтов и смена вида чипа — после них.
            try? await Task.sleep(for: .milliseconds(450))
            guard preloadToken == token else { return }
            await loadInfo(file)
            // Не помещается — сама не грузится: вылет из-за одного касания поля хуже ожидания.
            guard preloadToken == token, preloadEnabled, loadTask == nil, unloadTask == nil,
                  !generating, checking == nil, UIApplication.shared.applicationState == .active,
                  outlook(item).fit != .tooBig else { return }
            try? await ensureLoaded(file)
        }
    }

    /// Включать ли голову MTP: она есть в файле и не выключена в настройках модели.
    func mtpWanted(_ file: String) -> Bool {
        guard infos[file]?.hasMTP == true else { return false }
        return (saved(file)["mtp"] as? Bool) ?? true
    }

    /// Отсчёт до выгрузки — заново: моделью воспользовались, сменили модель сессии или настройку.
    func rearm() {
        keepTask?.cancel()
        keepTask = nil
        guard !isPreview, loadedFile != nil, !generating,
              let seconds = keep.seconds(phoneModel: PhoneModelID.isPhone(app?.activeModelID ?? "")) else { return }
        keepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.generating, self.checking == nil else { return }
            await self.unload()
        }
    }

    /// Экран не гаснет, пока модель грузится или отвечает: блокировка прервала бы ответ.
    private func stayAwake() {
        guard !isPreview else { return }
        UIApplication.shared.isIdleTimerDisabled = generating || loading
    }

    private func becameActive() {
        if let guarded { UserDefaults.standard.set(guarded, forKey: Self.guardKey) }
        runner.resume()
        // Вернулись раньше, чем движок уложил память: следующий уход в фон должен начать это заново.
        endBackground()
        rearm()
    }

    private func enterBackground() {
        keepTask?.cancel()
        // В фоне приложение может закрыть сама iOS — это не вылет: отметка вернётся вместе с приложением.
        UserDefaults.standard.removeObject(forKey: Self.guardKey)
        app?.savePartialAnswers()
        app?.drafts.flush()
        app?.store.flush()
        guard loadedFile != nil || loadTask != nil, backgroundToken == .invalid else { return }
        let token = UIApplication.shared.beginBackgroundTask(withName: "phone.state") { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
        backgroundToken = token
        Task {
            await runner.suspend()
            // Прерванный ответ записан уже после ухода в фон.
            await app?.store.settled()
            if backgroundToken == token { endBackground() }
        }
    }

    private func endBackground() {
        guard backgroundToken != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundToken)
        backgroundToken = .invalid
    }

    /// Не хватает памяти: сперва картинки и ленты, и только потом модель (пока она не отвечает).
    private func memoryWarning() {
        let now = Date()
        warnings = now.timeIntervalSince(lastWarning) < 60 ? warnings + 1 : 1
        lastWarning = now
        ImageStore.dropImages()
        // Обычная уборка оставляет двадцать последних сессий — здесь нужна только открытая.
        if let app {
            app.recentChatIDs = Array(app.recentChatIDs.suffix(1))
            app.trimCaches()
        }
        let left = PhoneMemoryProbe.available()
        guard !generating, !loading, warnings > 1 || (left > 0 && left < 400_000_000) else { return }
        Task { await unload() }
    }

    // MARK: - Ответ

    private func engineSession(_ id: String) -> String { app?.store.engineSession(id) ?? id }

    /// Ответ модели кусками текста. В режиме снимков — заготовленный текст.
    func stream(session: String, messages: [(role: String, content: String)], images: [Data] = [], sampling: PhoneSampling,
                background: Bool = false,
                stats: @escaping @Sendable (PhoneRunStats) -> Void) -> AsyncThrowingStream<String, Error> {
        if isPreview { return Self.previewStream() }
        return runner.stream(session: engineSession(session), messages: messages, images: images, sampling: sampling,
                             background: background, stats: stats)
    }

    /// Служебный запрос целиком: короткий текст, который нужен самому приложению (выжимка, название, решение).
    /// `nil` — не получилось или прервали; `cut` — упёрлось в предел.
    func ask(session: String, messages: [(role: String, content: String)], sampling: PhoneSampling,
             background: Bool) async -> (text: String, cut: Bool)? {
        guard !isPreview else { return nil }
        let box = StatsBox()
        var text = ""
        do {
            for try await piece in runner.stream(session: engineSession(session), messages: messages, sampling: sampling, background: background,
                                                 stats: { box.set($0) }) {
                text += piece
            }
        } catch {
            return nil
        }
        guard !Task.isCancelled, let stats = box.value, !stats.cancelled else { return nil }
        return (text, stats.stoppedByLimit)
    }

    /// Можно ли занять модель между ответами: она в памяти и свободна, телефон не горячий и не экономит энергию.
    var idleReady: Bool {
        let device = ProcessInfo.processInfo
        return !isPreview && loadedFile != nil && !generating && !loading && checking == nil && !device.isLowPowerModeEnabled
            && (device.thermalState == .nominal || device.thermalState == .fair)
            && UIApplication.shared.applicationState == .active
    }

    /// Читает новое начало переписки заранее: следующий ответ начнётся без паузы.
    func prime(_ session: String, messages: [(role: String, content: String)], thinking: Bool) async {
        guard idleReady else { return }
        await runner.prime(session: engineSession(session), messages: messages, thinking: thinking)
    }

    func cancelBackground() {
        runner.cancelBackground()
    }

    /// Занимает модель для ответа: экран не гаснет, она не выгружается. Отвечает другая — ждёт её: в памяти всегда одна.
    func acquire(_ file: String, stopped: () -> Bool) async throws {
        while running > 0, runningFile != file {
            if stopped() { throw PhoneLoadCancelled() }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if stopped() { throw PhoneLoadCancelled() }
        runningFile = file
        running += 1
        keepTask?.cancel()
        stayAwake()
    }

    /// Ответ закончен (или не начался).
    func release(_ stats: PhoneRunStats?) {
        running = max(0, running - 1)
        if running == 0 { runningFile = nil }
        stayAwake()
        if let stats, stats.tokens > 0 { answered() }
        rearm()
    }

    func cancel(_ session: String? = nil) {
        runner.cancel(session.map(engineSession))
    }

    /// Сколько токенов займёт переписка. `nil` — модель не в памяти или занята (`busy` — считать и тогда). `session` — чей это
    /// подсчёт: «Стоп» этой сессии его прерывает.
    func count(_ file: String, session: String? = nil, messages: [(role: String, content: String)], thinking: Bool,
               busy: Bool = false) async -> Int? {
        guard !isPreview, loadedFile == file, !loading, busy || !generating else { return nil }
        return await runner.count(session: session.map(engineSession), messages: messages, thinking: thinking)
    }

    /// Сколько токенов в каждом из текстов — словарём загруженной модели.
    func count(_ file: String, session: String? = nil, texts: [String]) async -> [Int]? {
        guard !isPreview, loadedFile == file, !loading else { return nil }
        return await runner.count(session: session.map(engineSession), texts: texts)
    }

    /// Память удалённой сессии больше не нужна.
    func forget(_ session: String) {
        runner.discard(engineSession(session))
    }

    /// Сессия теперь под другим именем.
    func rename(_ old: String, to new: String) {
        runner.rename(engineSession(old), to: engineSession(new))
    }

    private static func previewStream() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let words = "Работаю прямо на телефоне, без связи с компьютером. Ответ считает llama.cpp на Metal — примерно 20 токенов в секунду для модели на 4 миллиарда параметров.".split(separator: " ")
                for word in words {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    continuation.yield(String(word) + " ")
                }
                continuation.finish()
            }
        }
    }

    // MARK: - Режим снимков

    func loadPreview(_ scene: PreviewScene) {
        installed = PreviewScene.phoneInstalled
        hasToken = false
        results = PreviewScene.phoneRepos
        files = [PreviewScene.phoneRepos[0].id: PreviewScene.phoneFiles]
        downloads = ["gemma-3-4b-it-Q4_K_M.gguf": Download(file: "gemma-3-4b-it-Q4_K_M.gguf", repo: "unsloth/gemma-3-4b-it-GGUF",
                                                            received: 1_120_000_000, total: 2_490_000_000, state: .running,
                                                            meter: TransferMeter(bytesPerSecond: 12_500_000))]
        let first = installed[0].file
        for item in installed { infos[item.file] = PreviewScene.phoneInfo(item.file) }
        benches = [first: PreviewScene.phoneBench]
        measures = [first: PreviewScene.phoneMeasure]
        switch scene {
        case .phoneModels, .phoneMemory, .phoneChat, .phoneOffline:
            loadedFile = first
            contextSize = 16_384
            loadedCache = .q8
            loadedKey = key(first)
        case .phoneLoading:
            loadingFile = first
            loadProgress = 0.4
        default:
            break
        }
    }

    /// Выход из аккаунта; `forget` — память разговоров тоже не нужна.
    func reset(forget: Bool, unload leaves: Bool = true) {
        results = []
        files = [:]
        filesError = [:]
        query = ""
        searchError = nil
        notice = nil
        guard leaves else { return }
        Task {
            await unload()
            if forget { LlamaRunner.removeStates() }
        }
    }
}

/// Ход загрузки целыми процентами: движок сообщает о нём сотни раз в секунду.
private final class LoadSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func next(_ value: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let percent = Int(value * 100)
        guard percent != last else { return nil }
        last = percent
        return Double(percent) / 100
    }
}

/// Не идти по переадресации: нужен сам адрес CDN, чтобы скачать файл уже без токена.
private final class RedirectStopper: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Фоновая загрузка моделей: продолжается, даже если приложение свернули.
final class DownloadCenter: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// Описание задачи: хранится в ней самой и переживает перезапуск приложения.
    struct Tag: Codable, Sendable {
        /// Куда положить файл — путь внутри папки моделей.
        let file: String
        let repo: String
        var path: String?
        /// Загрузка, частью которой он качается (у модели из частей — имя первой).
        var group: String?
        /// Размер всей загрузки и контрольная сумма этого файла.
        var total: Int64?
        var sha: String?
        /// До какого времени годится ссылка, по которой он качается.
        var until: Double?

        var key: String { group ?? file }
        var expired: Bool { (until ?? 0) < Date().timeIntervalSince1970 }
    }

    /// Данные докачки прерванного файла; годятся они, пока годится ссылка.
    struct Resume {
        let data: Data
        let until: Double?
    }

    static let shared = DownloadCenter()
    static let identifier = "app.llmchat.native.models"

    @MainActor weak var owner: PhoneModels?
    /// Система разбудила приложение ради завершившихся загрузок — вызвать, когда события обработаны.
    var backgroundCompletion: (() -> Void)?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.allowsCellularAccess = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private func tag(_ task: URLSessionTask) -> Tag? {
        guard let text = task.taskDescription, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Tag.self, from: data)
    }

    /// После перезапуска приложения: показать загрузки, которые система продолжала без него.
    func reattach() {
        session.getAllTasks { tasks in
            for task in tasks where task.state == .running {
                guard let tag = self.tag(task) else { continue }
                let received = task.countOfBytesReceived
                let total = task.countOfBytesExpectedToReceive
                Task { @MainActor in
                    self.owner?.progress(tag, received: received, total: total)
                }
            }
        }
    }

    func start(url: URL, tag: Tag, resume: Resume?) {
        // Данные докачки помнят прежнюю ссылку: с истёкшей сервер отказал бы, и скачанное пропало.
        let data = resume.flatMap { ($0.until ?? 0) > Date().timeIntervalSince1970 ? $0.data : Self.moved($0.data, to: url) }
        let task = data.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        if let data = try? JSONEncoder().encode(tag) {
            task.taskDescription = String(data: data, encoding: .utf8)
        }
        task.resume()
    }

    /// До какого времени годится подписанная ссылка CDN (CloudFront или S3); не сказано — около часа. Не меньше пяти минут:
    /// отказ по только что полученной ссылке — не её срок, и новая не поможет.
    static func deadline(_ url: URL, now: Date = Date()) -> Double {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let start = now.timeIntervalSince1970
        var until = start + 3600
        if let time = value("Expires").flatMap({ Double($0) }) {
            until = time
        } else if let life = value("X-Amz-Expires").flatMap({ Double($0) }) {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(identifier: "UTC")
            format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            until = (value("X-Amz-Date").flatMap { format.date(from: $0) } ?? now).timeIntervalSince1970 + life
        }
        return max(until, start + 300)
    }

    /// Те же данные докачки с новым адресом. Внутри них словарь (сам по себе или в архиве) с запросами к прежнему.
    /// `nil` — устроены иначе: файл качается сначала.
    static func moved(_ data: Data, to url: URL) -> Data? {
        guard let request = try? NSKeyedArchiver.archivedData(withRootObject: NSURLRequest(url: url), requiringSecureCoding: true) else { return nil }
        func patched(_ source: Any?) -> [String: Any]? {
            guard var info = source as? [String: Any], info["NSURLSessionResumeCurrentRequest"] is Data else { return nil }
            for key in ["NSURLSessionResumeCurrentRequest", "NSURLSessionResumeOriginalRequest"] where info[key] != nil { info[key] = request }
            if info["NSURLSessionDownloadURL"] != nil { info["NSURLSessionDownloadURL"] = url.absoluteString }
            return info
        }
        if let info = patched(try? PropertyListSerialization.propertyList(from: data, format: nil)) {
            return try? PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        }
        guard let reader = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        reader.requiresSecureCoding = false
        defer { reader.finishDecoding() }
        for root in ["NSKeyedArchiveRootObjectKey", NSKeyedArchiveRootObjectKey] where reader.containsValue(forKey: root) {
            guard let info = patched(reader.decodeObject(forKey: root)) else { continue }
            let writer = NSKeyedArchiver(requiringSecureCoding: true)
            writer.encode(info as NSDictionary, forKey: root)
            writer.finishEncoding()
            return writer.encodedData
        }
        return nil
    }

    func cancel(key: String) {
        session.getAllTasks { tasks in
            for task in tasks where self.tag(task)?.key == key { task.cancel() }
        }
    }

    /// Какие файлы этой загрузки ещё качаются.
    func active(key: String) async -> Set<String> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { task -> String? in
            guard task.state == .running, let tag = tag(task), tag.key == key else { return nil }
            return tag.file
        })
    }

    /// Когда прогресс загрузки последний раз уходил на экран и описание её задачи — по номеру задачи.
    /// Трогаются только из очереди делегата (она последовательная).
    private var reported: [Int: Date] = [:]
    private var tags: [Int: Tag] = [:]

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // Прогресс — не чаще 4 раз в секунду, а описание задачи разбирается из JSON один раз: раньше каждый
        // кусок файла разбирал JSON и перерисовывал шторку и окно моделей (аудит 20.11.2026).
        let id = downloadTask.taskIdentifier
        let now = Date()
        let complete = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        if !complete, let last = reported[id], now.timeIntervalSince(last) < 0.25 { return }
        reported[id] = now
        let known = tags[id]
        guard let tag = known ?? tag(downloadTask) else { return }
        if known == nil { tags[id] = tag }
        Task { @MainActor in
            self.owner?.progress(tag, received: totalBytesWritten, total: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let tag = tag(downloadTask) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            // Доступ к модели проверен ещё до загрузки: отказ здесь — это истёкшая ссылка, а не закрытая модель.
            let old = [401, 403, 410].contains(status) && tag.expired && tag.path != nil
            Task { @MainActor in
                if old { self.owner?.renew(tag) } else { self.owner?.failed(tag, message: "Сервер ответил ошибкой \(status).", resume: nil) }
            }
            return
        }
        // Временный файл живёт только до конца этого вызова — переносим сразу.
        let target = PhoneModels.path(of: tag.file)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: location, to: target)
            let size = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
            Task { @MainActor in self.owner?.finished(tag, size: size) }
        } catch {
            let message = "Не удалось сохранить файл: \(error.localizedDescription)"
            Task { @MainActor in self.owner?.failed(tag, message: message, resume: nil) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        reported[task.taskIdentifier] = nil
        tags[task.taskIdentifier] = nil
        guard let error, let tag = tag(task) else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled, nsError.userInfo[NSURLSessionDownloadTaskResumeData] == nil { return }
        let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = nsError.code == NSURLErrorNotConnectedToInternet
            ? "Нет интернета. Загрузка продолжится с того же места."
            : "Загрузка прервалась: \(error.localizedDescription)"
        Task { @MainActor in self.owner?.failed(tag, message: message, resume: resume) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
