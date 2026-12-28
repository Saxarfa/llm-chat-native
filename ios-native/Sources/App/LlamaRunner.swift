import CoreGraphics
import Foundation
import ImageIO
#if canImport(llama)
import llama
#endif

/// Скорость и память одной проверки «Проверить на этом iPhone».
struct PhoneSpeed: Equatable, Sendable {
    var readPerSecond: Double
    var answerPerSecond: Double
    var peak: Int64
    var left: Int64
    var metal: Int64
}

#if canImport(llama)
/// Поднятый флаг: сбой видеочипа приходит из журнала движка, из чужого потока.
private final class EngineFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = raised
        raised = false
        return value
    }
}

/// Обёртка над C API llama.cpp (релиз зафиксирован в workflow). Все вызовы — в своей
/// последовательной очереди: llama.cpp не потокобезопасен, а главный поток занят интерфейсом.
///
/// Память переписки (кэш контекста) живёт между ответами: следующий дочитывает только новое. Модели,
/// которые не умеют возвращаться назад (скользящее окно, рекуррентные слои), возвращаются снимками
/// (`Snapshot`). Когда контекст освобождают — фон, выгрузка, другая сессия, — память уходит в файл
/// и потом читается обратно.
final class LlamaRunner: @unchecked Sendable {
    /// Можно ли считать: приложение на экране, ненадолго не на экране (шторка уведомлений) или в фоне.
    private enum Hold {
        case run, pause, park
    }

    /// Один ответ: его можно остановить, не задев другие в очереди. Меняется под `gate`.
    private final class Run: @unchecked Sendable {
        let session: String?
        /// Работа между ответами: вопрос её прерывает.
        let background: Bool
        var cancelled = false
        /// Очередь дошла: до этого ответ можно закончить сразу.
        var started = false
        var abandon: (@Sendable () -> Void)?
        /// В памяти — вопрос с картинками: его токенами не записать (только в очереди движка).
        var pictures = false
        /// Сколько раз шаг не посчитался, хотя приложение с экрана не уходило (только в очереди движка).
        var failures = 0
        /// Сбой, который не удалось обойти: написанное остаётся, но ответ не закончен (только в очереди движка).
        var loss: PhoneEngineError?

        init(session: String?, background: Bool = false) {
            self.session = session
            self.background = background
        }
    }

    /// Выбор следующего токена: цепочка llama.cpp и грамматика к ней. Грамматика держит словарь модели, а в фоне модель
    /// могли выгрузить вместе с ним: тогда она собирается заново и проходит уже выбранное.
    private final class Picker {
        let chain: UnsafeMutablePointer<llama_sampler>
        private(set) var grammar: UnsafeMutablePointer<llama_sampler>?
        private let rules: String?
        private var vocab: OpaquePointer?
        private var accepted: [llama_token] = []

        init(chain: UnsafeMutablePointer<llama_sampler>, rules: String? = nil, vocab: OpaquePointer? = nil) {
            self.chain = chain
            self.rules = rules
            self.vocab = vocab
            grammar = rules.flatMap { llama_sampler_init_grammar(vocab, $0, "root") }
        }

        func follow(_ current: OpaquePointer) {
            guard let old = grammar, let rules, current != vocab else { return }
            llama_sampler_free(old)
            vocab = current
            grammar = llama_sampler_init_grammar(current, rules, "root")
            if let grammar { accepted.forEach { llama_sampler_accept(grammar, $0) } }
        }

        func accept(_ token: llama_token) {
            if let grammar {
                llama_sampler_accept(grammar, token)
                accepted.append(token)
            }
            llama_sampler_accept(chain, token)
        }

        func release() {
            llama_sampler_free(chain)
            if let grammar { llama_sampler_free(grammar) }
        }
    }

    /// Память, которую нельзя откатить, — на момент, когда прочитано `tokens` токенов.
    private struct Snapshot {
        var tokens: Int
        var data: [UInt8]
        /// Скрытое состояние последнего токена — для головы MTP.
        var pending: [Float]
    }

    /// Описание файла памяти переписки.
    private struct SavedState: Codable {
        var session: String
        var model: String
        var size: Int64
        var context: Int
        var cache: PhoneCacheTypes
        var tokens: Int
        var draftTokens: Int
        var time: Double
        var engine: String
    }

    /// Версия движка — как в `.github/actions/setup-native/action.yml`: память, записанная другой, не читается.
    static let engine = "b12931"

    private let queue = DispatchQueue(label: "app.llmchat.native.llama", qos: .userInitiated)
    private let folder: URL

    // Под `gate` — всё, что меняют и главный поток, и очередь движка.
    private let gate = NSCondition()
    private var hold = Hold.run
    /// Сколько раз приложение уходило с экрана: по нему сбой шага отличают от настоящего.
    private var marks = 0
    private var runs: [Run] = []
    private var loadStop = false
    private var waiters: [@Sendable () -> Void] = []

    // Дальше — только в очереди движка.
    private var config: PhoneEngineConfig?
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var batch: OpaquePointer?
    private var vocab: OpaquePointer?
    private var template: String?
    private var contextSize = 0
    private var cache = PhoneCacheTypes.q8
    /// Модель не умеет возвращаться назад: нужны снимки.
    private var needsSnapshots = false
    /// MTP: контекст головы черновиков и его пакет.
    private var draft: OpaquePointer?
    private var draftBatch: OpaquePointer?
    private var embd = 0
    /// Скрытое состояние модели для следующего токена черновика и место, для которого оно верно.
    private var pending: [Float] = []
    private var pendingAt = -1
    /// Строки скрытых состояний последнего пакета модели — по одной на токен.
    private var rows: [Float] = []
    /// Токены, которые лежат в памяти модели с позиции 0: следующий ответ дочитывает только то, что после
    /// совпавшего начала (`reuse`). Пусто — память модели пуста или в ней картинки.
    private var cached: [llama_token] = []
    /// Сколько первых позиций голова MTP прочитала вместе с моделью: её память совпадает с `cached` до этого места.
    private var draftCached = 0
    private var snapshots: [Snapshot] = []
    /// Чья переписка в памяти.
    private var session: String?
    /// Шаг не посчитался: прежний контекст больше не считает, в файл его память не пишется. Снимает только новый контекст.
    private var broken = false

    /// Сколько токенов черновика проверять за раз и с какой уверенностью головы их брать (тесты берут все).
    private static let draftMax = 3
    static var draftConfidence: Float = 0.6
    private static let batchSize = GGUFInfo.batch
    /// Сколько снимков держать и сколько памяти они могут занять вместе.
    private static let snapshotCount = 3
    private static let snapshotBytes = 128 << 20
    /// Память скольких последних сессий хранится в файлах.
    private static let savedSessions = 3
    /// Короче — быстрее прочитать заново.
    private static let savedTokens = 32
    /// Приложение в фоне не должно занимать больше: тогда выгружаются и веса (тесты выгружают их всегда).
    static var backgroundLimit: Int64 = 1_500_000_000
    /// Сколько сбоев видеочипа на экране прощается одному ответу: каждый — новый контекст и чтение переписки заново.
    private static let failuresAllowed = 2

    private static let away = PhoneEngineError(message: "Ответ прервался: приложение ушло в фон. Повторите вопрос.")
    private static let failed = PhoneEngineError(message: "Ответ прервался: сбой видеочипа. Повторите вопрос.")

    /// Сбой видеочипа: iOS прерывает его работу, когда приложение уходит в фон.
    private static let failure = EngineFlag()

    /// Для тестов: шаг, который идёт сейчас, не посчитался.
    static func breakStep() { failure.raise() }

    private static let backend: Void = {
        llama_backend_init()
        // Подробный журнал llama.cpp в консоль не нужен; из него важен только сбой видеочипа.
        llama_log_set({ level, text, _ in
            guard level == GGML_LOG_LEVEL_ERROR, let text, strstr(text, "command buffer") != nil else { return }
            LlamaRunner.failure.raise()
        }, nil)
    }()

    static var defaultFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PhoneState", isDirectory: true)
    }

    init(folder: URL = LlamaRunner.defaultFolder) {
        self.folder = folder
    }

    @discardableResult
    private func locked<T>(_ body: () -> T) -> T {
        gate.lock()
        defer { gate.unlock() }
        return body()
    }

    // MARK: - Загрузка

    /// Загружает модель (прежняя выгружается). `progress` — доля сделанного, из очереди движка.
    /// Отмена (`cancelLoad`) — `PhoneLoadCancelled`.
    func load(_ wanted: PhoneEngineConfig, progress: @escaping @Sendable (Double) -> Void) async throws -> PhoneLoaded {
        locked { loadStop = false }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.loadSync(wanted, progress: progress) })
            }
        }
    }

    func cancelLoad() {
        locked {
            loadStop = true
            gate.broadcast()
        }
    }

    private var loadStopped: Bool { locked { loadStop } }

    /// Выгружает модель; память переписки остаётся в файле.
    func unload() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.unloadSync()
                continuation.resume()
            }
        }
    }

    private var threads: Int32 {
        Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
    }

    private var loaded: PhoneLoaded { PhoneLoaded(context: contextSize, cache: cache, mtp: draft != nil) }

    private func loadSync(_ wanted: PhoneEngineConfig, progress: (Double) -> Void) throws -> PhoneLoaded {
        _ = Self.backend
        if model != nil, let current = config, current.path == wanted.path, current.mtp == wanted.mtp, current.gpu == wanted.gpu {
            // Та же модель: веса уже в памяти, меняется разве что контекст.
            let same = current.context == wanted.context && current.cache == wanted.cache
            config = wanted
            if same, context != nil { return loaded }
            let id = session
            if !same { saveSession() }
            freeContext()
            do {
                try makeContext()
            } catch {
                unloadSync()
                throw error
            }
            if let id { _ = loadSession(id) }
            progress(1)
            return loaded
        }
        unloadSync()
        sweepStates()
        progress(0)
        do {
            try warm(wanted.path) { progress($0 * 0.9) }
            try loadModel(wanted)
            progress(0.95)
            try loadTurn()
            config = wanted
            try makeContext()
        } catch {
            unloadSync()
            throw error
        }
        progress(1)
        return loaded
    }

    /// Читает файл модели в кэш системы кусками: веса отображаются в память из файла, и без этого движок «загружал»
    /// бы их мгновенно, а ждать пришлось бы первого слова. Так виден настоящий ход, и загрузку можно отменить.
    private func warm(_ path: String, report: (Double) -> Void) throws {
        struct Part {
            var path: String
            var size: Int
            var skip: Range<Int>?
        }
        let parts = PhoneSplit.paths(path).map { item -> Part in
            let size = ((try? FileManager.default.attributesOfItem(atPath: item)[.size]) as? NSNumber)?.intValue ?? 0
            return Part(path: item, size: size, skip: GGUFInfo.read(url: URL(fileURLWithPath: item))?.lazyTable)
        }
        let total = max(1, parts.reduce(0) { $0 + $1.size - ($1.skip?.count ?? 0) })
        let chunk = 8 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16_384)
        defer { buffer.deallocate() }
        var done = 0
        for part in parts {
            let descriptor = open(part.path, O_RDONLY)
            // Нет файла — об этом скажет сам движок.
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            var offset = 0
            while offset < part.size {
                try loadTurn()
                var want = min(chunk, part.size - offset)
                if let skip = part.skip {
                    if skip.contains(offset) {
                        offset = skip.upperBound
                        continue
                    }
                    if offset < skip.lowerBound { want = min(want, skip.lowerBound - offset) }
                }
                let got = pread(descriptor, buffer, want, off_t(offset))
                guard got > 0 else { break }
                offset += got
                done += got
                report(min(1, Double(done) / Double(total)))
            }
        }
    }

    /// Загрузка ждёт, пока приложение в фоне, и останавливается по просьбе.
    private func loadTurn() throws {
        while true {
            let now = locked { (stop: loadStop, parked: hold == .park) }
            if now.stop { throw PhoneLoadCancelled() }
            guard now.parked else { return }
            releaseWaiters()
            gate.lock()
            if hold == .park, !loadStop { gate.wait() }
            gate.unlock()
        }
    }

    private func loadModel(_ wanted: PhoneEngineConfig) throws {
        var params = llama_model_default_params()
        // Все слои — в Metal: на iPhone память общая, так быстрее всего.
        params.n_gpu_layers = wanted.gpu ? 999 : 0
        // Таблицу Gemma 4 (1,3–1,6 ГБ) движок читает с диска по строкам, в памяти она не лежит.
        params.lazy_mode = LLAMA_LAZY_MODE_ON
        // Слои MTP грузятся только если их будут использовать (это лишняя память).
        params.load_mtp = wanted.mtp
        params.progress_callback = { _, owner in
            guard let owner else { return true }
            return !Unmanaged<LlamaRunner>.fromOpaque(owner).takeUnretainedValue().loadStopped
        }
        params.progress_callback_user_data = Unmanaged.passUnretained(self).toOpaque()
        guard let opened = llama_model_load_from_file(wanted.path, params) else {
            if loadStopped { throw PhoneLoadCancelled() }
            throw PhoneEngineError(message: "Не удалось открыть модель. Файл повреждён или формат не поддерживается этой версией llama.cpp.")
        }
        model = opened
        vocab = llama_model_get_vocab(opened)
        template = llama_model_chat_template(opened, nil).map { String(cString: $0) }
        needsSnapshots = llama_model_n_swa(opened) > 0 || llama_model_is_hybrid(opened) || llama_model_is_recurrent(opened)
    }

    private func makeContext() throws {
        guard let model, let config else { throw PhoneEngineError(message: "Модель не загружена.") }
        let trained = Int(llama_model_n_ctx_train(model))
        let size = max(512, trained > 0 ? min(config.context, trained) : config.context)
        // Сначала со сжатым кэшем; сжатые значения требуют flash attention, и если Metal её для этой модели
        // не умеет, llama.cpp контекст не создаёт — тогда обычный кэш f16.
        var types = config.cache
        var attempt = llama_init_from_model(model, contextParams(size: size, types: types, config: config))
        if attempt == nil, types != .f16 {
            types = .f16
            attempt = llama_init_from_model(model, contextParams(size: size, types: types, config: config))
        }
        guard let created = attempt else {
            throw PhoneEngineError(message: "Не хватило памяти для контекста модели. Уменьшите контекст в настройках модели или закройте другие приложения.")
        }
        context = created
        batch = llama_batch_ext_init(created)
        cache = types
        contextSize = Int(llama_n_ctx(created))
        if config.mtp { attachDraft(config) }
        _ = Self.failure.take()
        broken = false
        forget()
    }

    private func contextParams(size: Int, types: PhoneCacheTypes, config: PhoneEngineConfig) -> llama_context_params {
        var params = llama_context_default_params()
        params.n_ctx = UInt32(size)
        params.n_batch = UInt32(Self.batchSize)
        params.n_ubatch = UInt32(Self.batchSize)
        // Вероятности нужны от силы для четырёх токенов сразу (проверка догадок MTP). По умолчанию движок
        // держал буфер на 512 — около 500 МБ впустую.
        params.n_outputs_max = UInt32(Self.draftMax + 1)
        // Отвергнутые догадки MTP у моделей с рекуррентными слоями (Qwen 3.5) убираются только так.
        if config.mtp { params.n_rs_seq = UInt32(Self.draftMax) }
        params.n_threads = threads
        params.n_threads_batch = threads
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
        params.type_k = Self.ggml(types.keys)
        params.type_v = Self.ggml(types.values)
        // Слои со скользящим окном хранят только окно: по умолчанию движок держит для них весь контекст
        // (Gemma 4 E4B при 32K — ещё 0,7 ГБ). Вернуться назад помогают снимки.
        params.swa_full = false
        if !config.gpu {
            params.offload_kqv = false
            params.op_offload = false
        }
        return params
    }

    private static func ggml(_ kind: PhoneCacheTypes.Kind) -> ggml_type {
        switch kind {
        case .f16: return GGML_TYPE_F16
        case .q8: return GGML_TYPE_Q8_0
        case .q4: return GGML_TYPE_Q4_0
        }
    }

    /// Голова MTP — отдельный контекст той же модели (`LLAMA_CONTEXT_TYPE_MTP`), как `draft-mtp` в llama.cpp
    /// (`common/speculative.cpp`). Поддержан вариант с одной головой и своим кэшем (Qwen 3.5/3.6 и похожие);
    /// остальные — без ускорения.
    private func attachDraft(_ config: PhoneEngineConfig) {
        guard let model, let context, llama_model_n_layer_nextn(model) == 1 else { return }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(contextSize)
        params.n_batch = UInt32(Self.batchSize)
        params.n_ubatch = UInt32(Self.batchSize)
        params.n_outputs_max = 1
        params.n_threads = threads
        params.n_threads_batch = threads
        params.ctx_type = LLAMA_CONTEXT_TYPE_MTP
        params.n_rs_seq = 0
        params.ctx_other = context
        if !config.gpu {
            params.offload_kqv = false
            params.op_offload = false
        }
        guard let head = llama_init_from_model(model, params) else { return }
        // Общий с моделью кэш (Gemma 4) устроен иначе — его не трогаем.
        guard llama_get_ctx_other(head) != context, let headBatch = llama_batch_ext_init(head) else {
            llama_free(head)
            return
        }
        llama_set_embeddings_nextn(context, true, false)
        llama_set_embeddings_nextn(head, true, true)
        embd = Int(llama_model_n_embd_out(model))
        draft = head
        draftBatch = headBatch
    }

    private func freeContext() {
        if let draftBatch { llama_batch_ext_free(draftBatch) }
        if let draft { llama_free(draft) }
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        draftBatch = nil
        draft = nil
        batch = nil
        context = nil
        embd = 0
        rows = []
        pending = []
        pendingAt = -1
        cached = []
        draftCached = 0
        snapshots = []
    }

    private func freeModel() {
        if let model { llama_model_free(model) }
        model = nil
        vocab = nil
        template = nil
    }

    private func unloadSync() {
        saveSession()
        freeContext()
        freeModel()
        config = nil
        session = nil
        contextSize = 0
        broken = false
    }

    /// Очищает память модели и головы MTP: следующий ответ читает переписку целиком.
    private func forget() {
        if let context { llama_memory_clear(llama_get_memory(context), true) }
        if let draft { llama_memory_clear(llama_get_memory(draft), true) }
        cached = []
        snapshots = []
        draftCached = 0
        pending = [Float](repeating: 0, count: embd)
        pendingAt = 0
    }

    // MARK: - Экран и фон

    /// Приложение не на экране (шторка уведомлений, переключение): ответ ждёт на границе шага.
    func pause() {
        locked {
            if hold == .run {
                hold = .pause
                marks += 1
            }
            gate.broadcast()
        }
    }

    /// Приложение снова на экране.
    func resume() {
        locked {
            hold = .run
            gate.broadcast()
        }
    }

    /// Приложение ушло в фон: видеочип там недоступен, а память нужна системе. Память разговора уходит в файл,
    /// контекст освобождается; ответ продолжится с того же места после возвращения.
    func suspend() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            locked {
                if hold == .run { marks += 1 }
                hold = .park
                waiters.append { continuation.resume() }
                gate.broadcast()
            }
            // Ответа нет — очередь свободна. Идёт — паркует сам ответ (`proceed`).
            queue.async { self.parkIfNeeded() }
        }
    }

    private func parkIfNeeded() {
        if locked({ hold == .park }) { park() }
        releaseWaiters()
    }

    private func releaseWaiters() {
        let list = locked { () -> [@Sendable () -> Void] in
            let list = waiters
            waiters = []
            return list
        }
        list.forEach { $0() }
    }

    private func park() {
        guard context != nil else { return }
        let id = session
        saveSession()
        freeContext()
        session = id
        // Веса отображаются из файла и обычно в счёт приложения не идут. Если на этом iPhone идут — в фоне
        // с ними приложение закроют первым.
        if PhoneMemoryProbe.footprint() > Self.backgroundLimit { freeModel() }
    }

    /// Возвращает веса, освобождённые в фоне. Словарь у них уже другой: прежний указатель хранить нельзя.
    private func reopen() throws {
        guard let config else { throw PhoneEngineError(message: "Модель не загружена.") }
        guard model == nil else { return }
        locked { loadStop = false }
        try loadModel(config)
    }

    /// Возвращает модель и контекст, освобождённые в фоне, и память переписки.
    private func wake() throws {
        try reopen()
        guard context == nil else { return }
        try makeContext()
        if let session { _ = loadSession(session) }
    }

    /// Начало работы. После сбоя видеочипа прежний контекст отвечал бы ошибкой на каждый вопрос — нужен новый.
    private func ready() throws {
        if broken { freeContext() }
        try wake()
    }

    /// Между шагами ответа: ждёт, пока приложение на экране. `false` — ответ остановили. `waking` — вернуть контекст,
    /// освобождённый в фоне; после сбоя его создаёт `rebuild`.
    private func proceed(_ run: Run, waking: Bool = true) throws -> Bool {
        var parked: [llama_token]?
        while true {
            let now = locked { (stop: run.cancelled, hold: hold) }
            if now.stop || now.hold == .run { break }
            if let context { llama_synchronize(context) }
            if now.hold == .park {
                if context != nil {
                    parked = cached
                    if run.pictures, run.session.map(PhoneService.keeps) ?? true { savePictures() }
                    park()
                }
                releaseWaiters()
            }
            gate.lock()
            if hold == now.hold, !run.cancelled { gate.wait() }
            gate.unlock()
        }
        if locked({ run.cancelled }) { return false }
        if waking, let tokens = parked {
            try wake()
            if run.pictures {
                if !loadPictures() { run.loss = Self.away }
                return run.loss == nil
            }
            // Файл памяти не прочитался — то же самое читается заново.
            if cached != tokens { return try readAgain(tokens, run: run) }
        }
        return true
    }

    private func left(since mark: Int) -> Bool { locked { marks != mark || hold != .run } }

    /// Шаг не посчитался: новый контекст и то, что было в памяти, — заново. Когда приложение уходило с экрана, это обычное
    /// дело; на экране — сбой видеочипа, и если он повторяется, помочь нечем.
    /// `false` — сбой повторяется или ответ остановили.
    private func recover(_ run: Run, since mark: Int) throws -> Bool {
        let tokens = cached
        broken = true
        if !left(since: mark) {
            run.failures += 1
            guard run.failures <= Self.failuresAllowed else {
                run.loss = Self.failed
                return false
            }
        }
        guard try proceed(run, waking: false) else { return false }
        return try rebuild(tokens, run: run)
    }

    /// Продолжить нельзя: следующий вопрос начнёт с нового контекста (`ready`).
    private func interrupted(since mark: Int) -> PhoneEngineError {
        broken = true
        return left(since: mark) ? Self.away : Self.failed
    }

    /// Новый контекст (после сбоя видеочипа прежний больше не считает) и те же токены в его памяти.
    private func rebuild(_ tokens: [llama_token], run: Run) throws -> Bool {
        freeContext()
        try reopen()
        try makeContext()
        return try readAgain(tokens, run: run)
    }

    private func readAgain(_ tokens: [llama_token], run: Run) throws -> Bool {
        forget()
        // Голова MTP вместе с моделью не читает: до конца ответа — без ускорения.
        pendingAt = -1
        while cached.count < tokens.count {
            // Приложение может уйти с экрана и тут: после возвращения чтение идёт с того, что уже в памяти.
            guard try proceed(run) else { return false }
            let position = cached.count
            let count = min(128, tokens.count - position)
            let part = tokens[position..<(position + count)]
            let mark = locked { marks }
            guard decode(part, at: position, outputs: position + count == tokens.count ? 1 : 0) == 0, settled() else {
                throw interrupted(since: mark)
            }
            cached += part
        }
        return true
    }

    /// Дождаться видеочипа. `false` — он прервал работу.
    private func settled() -> Bool {
        guard let context else { return false }
        llama_synchronize(context)
        return !Self.failure.take()
    }

    // MARK: - Память переписки в файле

    private func stateURL(_ session: String, _ kind: String) -> URL {
        folder.appendingPathComponent(PhoneStateFiles.name(session) + "." + kind)
    }

    /// Убирает файлы памяти сессии (её удалили); без имени — всех сессий.
    static func removeStates(_ session: String? = nil, folder: URL = LlamaRunner.defaultFolder) {
        guard let session else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        let name = PhoneStateFiles.name(session)
        for kind in ["json", "kv", "mtp", "snap"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + "." + kind))
        }
    }

    /// Сессия теперь под другим именем: память остаётся, файлы прежнего имени не нужны.
    func rename(_ old: String, to new: String) {
        queue.async {
            if self.session == old { self.session = new }
            Self.removeStates(old, folder: self.folder)
        }
    }

    /// Сессию удалили: её память не хранится.
    func discard(_ id: String) {
        queue.async {
            if self.session == id {
                self.session = nil
                self.forget()
            }
            Self.removeStates(id, folder: self.folder)
        }
    }

    private var modelSize: Int64 {
        guard let path = config?.path else { return 0 }
        return ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// Память переписки — в файл: её вернут после загрузки модели, возвращения из фона или в другую сессию.
    private func saveSession() {
        guard let session, PhoneService.keeps(session), let context, let config, !broken,
              cached.count >= Self.savedTokens else { return }
        llama_synchronize(context)
        let size = llama_state_seq_get_size(context, 0)
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize]) as? NSNumber
        guard size > 0, (free?.int64Value ?? 0) > Int64(size) + 1_000_000_000 else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = stateURL(session, "json")
        // Описание пишется последним: без него остальные файлы не читаются, недописанная память не подхватится.
        try? FileManager.default.removeItem(at: meta)
        guard llama_state_seq_save_file(context, stateURL(session, "kv").path, 0, cached, cached.count) > 0 else {
            Self.removeStates(session, folder: folder)
            return
        }
        var draftTokens = 0
        if let draft, draftCached == cached.count, pendingAt == cached.count {
            llama_synchronize(draft)
            let none: [llama_token] = [0]
            if llama_state_seq_save_file(draft, stateURL(session, "mtp").path, 0, none, 0) > 0 { draftTokens = draftCached }
        }
        let state = SavedState(session: session, model: URL(fileURLWithPath: config.path).lastPathComponent, size: modelSize,
                               context: contextSize, cache: cache, tokens: cached.count, draftTokens: draftTokens,
                               time: Date().timeIntervalSince1970, engine: Self.engine)
        do {
            try packSnapshots().write(to: stateURL(session, "snap"), options: .atomic)
            try JSONEncoder().encode(state).write(to: meta, options: .atomic)
        } catch {
            // Без описания память не прочитать: остальные файлы только занимали бы место.
            Self.removeStates(session, folder: folder)
        }
        trimStates()
    }

    private func loadSession(_ id: String) -> Bool {
        guard let context, let config,
              let data = try? Data(contentsOf: stateURL(id, "json")),
              let state = try? JSONDecoder().decode(SavedState.self, from: data),
              state.session == id, state.engine == Self.engine, state.cache == cache, state.size == modelSize,
              state.model == URL(fileURLWithPath: config.path).lastPathComponent, state.tokens <= contextSize else { return false }
        forget()
        var tokens = [llama_token](repeating: 0, count: contextSize)
        var count = 0
        guard llama_state_seq_load_file(context, stateURL(id, "kv").path, 0, &tokens, tokens.count, &count) > 0,
              count == state.tokens else {
            forget()
            return false
        }
        cached = Array(tokens.prefix(count))
        pendingAt = -1
        let resumable = (try? Data(contentsOf: stateURL(id, "snap"), options: .mappedIfSafe)).map { unpackSnapshots($0) } ?? false
        if let draft, state.draftTokens == count, resumable {
            var none = [llama_token](repeating: 0, count: 1)
            var ignored = 0
            if llama_state_seq_load_file(draft, stateURL(id, "mtp").path, 0, &none, 1, &ignored) > 0 {
                draftCached = count
                pendingAt = count
            } else {
                llama_memory_clear(llama_get_memory(draft), true)
            }
        }
        session = id
        return true
    }

    /// Память ответа с картинками на время фона: токенов у картинок нет, заново её не прочитать.
    private var picturesURL: URL { folder.appendingPathComponent("pictures.kv") }

    private func savePictures() {
        try? FileManager.default.removeItem(at: picturesURL)
        guard let context, !broken else { return }
        llama_synchronize(context)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let none: [llama_token] = [0]
        if llama_state_seq_save_file(context, picturesURL.path, 0, none, 0) == 0 {
            try? FileManager.default.removeItem(at: picturesURL)
        }
    }

    private func loadPictures() -> Bool {
        defer { try? FileManager.default.removeItem(at: picturesURL) }
        guard let context else { return false }
        forget()
        var none = [llama_token](repeating: 0, count: 1)
        var ignored = 0
        return llama_state_seq_load_file(context, picturesURL.path, 0, &none, 1, &ignored) > 0
    }

    /// Файлы без описания: приложение закрыли посреди записи или посреди ответа по картинке. Прочитать их нельзя.
    private func sweepStates() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var whole = Set<String>()
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let state = try? JSONDecoder().decode(SavedState.self, from: data) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            // Старые неоднозначные ключи нельзя использовать даже для удаления другой сессии.
            if name == PhoneStateFiles.name(state.session) { whole.insert(name) }
            else { try? FileManager.default.removeItem(at: url) }
        }
        for file in files where ["kv", "mtp", "snap"].contains(file.pathExtension)
            && !whole.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func trimStates() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let states = files.filter { $0.pathExtension == "json" }.compactMap { url -> SavedState? in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SavedState.self, from: $0) }
        }
        for old in states.sorted(by: { $0.time > $1.time }).dropFirst(Self.savedSessions) {
            Self.removeStates(old.session, folder: folder)
        }
    }

    /// Снимки и состояние головы MTP одним куском: число, затем для каждого — место, длины и данные.
    private func packSnapshots() -> Data {
        var data = Data()
        func put(_ value: Int) { withUnsafeBytes(of: Int64(value).littleEndian) { data.append(contentsOf: $0) } }
        let tail = Snapshot(tokens: cached.count, data: [], pending: pendingAt == cached.count ? pending : [])
        let all = snapshots + [tail]
        // Снимков бывает на сотню мегабайт: растущий буфер занимал бы вдвое больше.
        data.reserveCapacity(all.reduce(8) { $0 + 24 + $1.data.count + $1.pending.count * MemoryLayout<Float>.size })
        put(all.count)
        for item in all {
            put(item.tokens)
            put(item.data.count)
            put(item.pending.count)
            data.append(contentsOf: item.data)
            item.pending.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        return data
    }

    /// `true` — вместе со снимками прочитано состояние для головы MTP.
    private func unpackSnapshots(_ data: Data) -> Bool {
        var offset = 0
        func take(_ count: Int) -> Data? {
            guard count >= 0, count <= data.count - offset else { return nil }
            defer { offset += count }
            return data[offset..<(offset + count)]
        }
        func number() -> Int? {
            guard let bytes = take(8) else { return nil }
            var value: Int64 = 0
            for byte in bytes.reversed() { value = value << 8 | Int64(byte) }
            return Int(value)
        }
        func floats(_ count: Int) -> [Float]? {
            guard let bytes = take(count * 4) else { return nil }
            return Array(bytes).withUnsafeBytes { buffer in (0..<count).map { buffer.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        }
        guard let total = number(), total > 0, total <= 64 else { return false }
        var list: [Snapshot] = []
        for _ in 0..<total {
            guard let tokens = number(), let size = number(), let rows = number(), rows >= 0, rows < 1 << 20,
                  let body = take(size), let state = floats(rows) else { return false }
            list.append(Snapshot(tokens: tokens, data: Array(body), pending: state))
        }
        guard let tail = list.popLast(), tail.tokens == cached.count else { return false }
        snapshots = list
        guard embd > 0, tail.pending.count == embd else { return false }
        pending = tail.pending
        return true
    }

    // MARK: - Что читать заново

    /// Снимок памяти на этом месте: сюда можно будет вернуться, когда придёт следующий вопрос.
    private func snapshot() {
        guard needsSnapshots, let context, !cached.isEmpty, snapshots.last?.tokens != cached.count else { return }
        llama_synchronize(context)
        let flags = llama_state_seq_flags(LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY)
        let size = llama_state_seq_get_size_ext(context, 0, flags)
        guard size > 0, size <= Self.snapshotBytes else { return }
        var data = [UInt8](repeating: 0, count: size)
        guard llama_state_seq_get_data_ext(context, &data, size, 0, flags) == size else { return }
        snapshots.append(Snapshot(tokens: cached.count, data: data, pending: pendingAt == cached.count ? pending : []))
        while snapshots.count > Self.snapshotCount
            || (snapshots.count > 1 && snapshots.reduce(0) { $0 + $1.data.count } > Self.snapshotBytes) {
            snapshots.removeFirst()
        }
    }

    /// Возвращает память к последнему снимку не дальше `limit`. `nil` — подходящего нет.
    private func rewind(_ limit: Int) -> Int? {
        guard let context, let point = snapshots.last(where: { $0.tokens <= limit }) else { return nil }
        llama_synchronize(context)
        let flags = llama_state_seq_flags(LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY)
        let read = point.data.withUnsafeBufferPointer {
            llama_state_seq_set_data_ext(context, $0.baseAddress, point.data.count, 0, flags)
        }
        guard read == point.data.count,
              llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(point.tokens), -1) else { return nil }
        pending = point.pending
        pendingAt = point.pending.isEmpty ? -1 : point.tokens
        return point.tokens
    }

    /// Сколько первых токенов промпта уже лежит в памяти с прошлого ответа — модель их не читает заново,
    /// а всё, что в памяти после совпавшего начала, убирается. Последний токен промпта читается всегда:
    /// от него модель начинает ответ. Откатить нельзя (рекуррентные слои, ушедшее окно) — память возвращается
    /// к снимку; нет и его — промпт читается целиком.
    private func reuse(_ tokens: [llama_token], drafting: inout Bool) -> Int {
        guard let context, let model, !tokens.isEmpty else { return 0 }
        let memory = llama_get_memory(context)
        let limit = min(cached.count, tokens.count - 1)
        var from = 0
        while from < limit, cached[from] == tokens[from] { from += 1 }
        guard from > 0 else {
            forget()
            return 0
        }
        if from < cached.count {
            // Слои со скользящим окном помнят только его ширину: откат возможен, пока окно перед `from` цело.
            let window = Int(llama_model_n_swa(model))
            let whole = window == 0 || Int(llama_memory_seq_pos_min(memory, 0)) <= max(0, from - window)
            if whole, llama_memory_seq_rm(memory, 0, llama_pos(from), -1) {
                if pendingAt > from { pendingAt = -1 }
            } else if let point = rewind(from) {
                from = point
            } else {
                forget()
                return 0
            }
            cached.removeSubrange(from...)
            snapshots.removeAll { $0.tokens > from }
        }
        if drafting {
            switch alignDraft(from) {
            case .ready: break
            case .off: drafting = false
            case .lost:
                forget()
                return 0
            }
        }
        return from
    }

    private enum DraftState {
        case ready, off, lost
    }

    /// Память головы MTP — к тому же месту. `off` — до конца ответа без ускорения, `lost` — память модели
    /// пришлось бы читать заново.
    private func alignDraft(_ from: Int) -> DraftState {
        guard let draft, let context, embd > 0, draftCached >= from else { return .off }
        if pendingAt != from {
            // Последний общий токен модель читает ещё раз: его скрытое состояние нужно голове.
            guard let token = cached.last,
                  llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(from - 1), -1) else { return .off }
            guard decode([token], at: from - 1, outputs: 0) == 0, settled(), let row = llama_get_embeddings_nextn(context) else { return .lost }
            pending = Array(UnsafeBufferPointer(start: row, count: embd))
            pendingAt = from
        }
        guard llama_memory_seq_rm(llama_get_memory(draft), 0, llama_pos(from), -1) else { return .off }
        draftCached = from
        return .ready
    }

    // MARK: - Ответ

    /// Останавливает ответ сессии; без имени — все. Ответ, до которого очередь не дошла, заканчивается сразу.
    func cancel(_ session: String? = nil) {
        let waiting = locked { () -> [@Sendable () -> Void] in
            var list: [@Sendable () -> Void] = []
            for run in runs where session == nil || run.session == session {
                run.cancelled = true
                if !run.started, let abandon = run.abandon {
                    run.abandon = nil
                    list.append(abandon)
                }
            }
            gate.broadcast()
            return list
        }
        waiting.forEach { $0() }
    }

    /// Прерывает работу между ответами: очередь нужна вопросу, загрузке или выгрузке.
    func cancelBackground() {
        locked {
            for run in runs where run.background { run.cancelled = true }
            gate.broadcast()
        }
    }

    /// Потоковый ответ: каждый элемент — очередной кусок текста. `images` — картинки
    /// последнего вопроса (нужен проектор зрения). `session` — чья это переписка: её память хранится между ответами.
    func stream(session: String? = nil, messages: [(role: String, content: String)], images: [Data] = [], sampling: PhoneSampling,
                background: Bool = false,
                stats: @escaping @Sendable (PhoneRunStats) -> Void) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let run = Run(session: session, background: background)
            run.abandon = {
                var stopped = PhoneRunStats()
                stopped.cancelled = true
                stats(stopped)
                continuation.finish()
            }
            locked { runs.append(run) }
            queue.async {
                defer { self.locked { self.runs.removeAll { $0 === run } } }
                let skipped = self.locked { () -> Bool in
                    run.started = true
                    return run.cancelled
                }
                guard !skipped else {
                    run.abandon?()
                    return
                }
                do {
                    let result = try self.generate(run, messages: messages, images: images, sampling: sampling) { piece in
                        continuation.yield(piece)
                    }
                    stats(result)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [weak self] reason in
                guard case .cancelled = reason, let self else { return }
                self.locked {
                    run.cancelled = true
                    self.gate.broadcast()
                }
            }
        }
    }

    /// Прогоняет токены через модель; `outputs` — у скольких последних нужны вероятности. 0 — успех.
    private func decode(_ tokens: ArraySlice<llama_token>, at position: Int, outputs: Int) -> Int32 {
        guard let context, let batch else { return -1 }
        llama_batch_ext_clear(batch)
        let first = tokens.count - outputs
        for (index, token) in tokens.enumerated() {
            let slot = llama_batch_ext_add_token(batch, 0, token)
            guard slot >= 0 else { return -1 }
            var place = llama_pos(position + index)
            _ = llama_batch_ext_set_pos(batch, slot, &place)
            if index >= first { _ = llama_batch_ext_set_output_logits(batch, slot, true) }
        }
        return llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
    }

    /// Следующий токен по вероятностям места `index` последнего пакета. `nil` — шаг не посчитался или грамматике
    /// не подходит ни один токен.
    private func sample(_ picker: Picker, _ index: Int32) -> llama_token? { settled() ? choose(picker, index) : nil }

    /// То же после `settled`: второй раз сбой тут не спрашивают. Пришедший между двумя вопросами обрывал ответ молча, а так он
    /// повторит следующий шаг.
    private func choose(_ picker: Picker, _ index: Int32) -> llama_token? {
        guard let context, let vocab else { return nil }
        picker.follow(vocab)
        guard let grammar = picker.grammar else { return llama_sampler_sample(picker.chain, context, index) }
        guard let logits = llama_get_logits_ith(context, index) else { return nil }
        let count = Int(llama_vocab_n_tokens(vocab))

        func choose(strict: Bool) -> llama_token? {
            var list = (0..<count).map { llama_token_data(id: llama_token($0), logit: logits[$0], p: 0) }
            return list.withUnsafeMutableBufferPointer { buffer -> llama_token? in
                var all = llama_token_data_array(data: buffer.baseAddress, size: count, selected: -1, sorted: false)
                if strict {
                    llama_sampler_apply(grammar, &all)
                    guard buffer.contains(where: { $0.logit > -Float.infinity }) else { return nil }
                }
                llama_sampler_apply(picker.chain, &all)
                guard all.selected >= 0 else { return nil }
                return all.data[Int(all.selected)].id
            }
        }

        // Грамматика проверяет выбранный токен, и только если он не подошёл — весь словарь: у Gemma 4 в нём 262 тысячи
        // токенов, и на каждом шаге это дольше самого ответа.
        guard var token = choose(strict: false) else { return nil }
        var single = llama_token_data(id: token, logit: 1, p: 0)
        let fits = withUnsafeMutablePointer(to: &single) { pointer -> Bool in
            var one = llama_token_data_array(data: pointer, size: 1, selected: -1, sorted: false)
            llama_sampler_apply(grammar, &one)
            return pointer.pointee.logit > -Float.infinity
        }
        if !fits {
            guard let other = choose(strict: true) else { return nil }
            token = other
        }
        picker.accept(token)
        return token
    }

    /// Дочитывает `token` и выбирает следующий. Сорвавшийся шаг повторяется с новым контекстом.
    private func advance(_ token: llama_token, picker: Picker, run: Run) throws -> llama_token? {
        for _ in 0..<3 {
            let mark = locked { marks }
            if decode([token], at: cached.count, outputs: 1) == 0, settled() {
                guard let next = choose(picker, -1) else { return nil }
                cached.append(token)
                return next
            }
            guard try recover(run, since: mark) else { return nil }
        }
        return nil
    }

    /// Читает переписку; совпавшее с прошлым ответом начало уже в памяти. Возвращает, сколько не пришлось читать;
    /// `nil` — ответ остановили.
    private func read(_ tokens: [llama_token], boundaries: [Int], drafting: inout Bool, run: Run) throws -> Int? {
        let reused = reuse(tokens, drafting: &drafting)
        // Шаг — не дольше ~0,6 с: приложение уходит с экрана, и видеочип должен успеть закончить.
        var size = 128
        var attempts = 0
        while cached.count < tokens.count {
            guard try proceed(run) else { return nil }
            let position = cached.count
            var count = min(size, tokens.count - position)
            if let next = boundaries.first(where: { $0 > position }) { count = min(count, next - position) }
            let part = tokens[position..<(position + count)]
            let mark = locked { marks }
            let started = Date()
            let status = decode(part, at: position, outputs: position + count == tokens.count ? 1 : 0)
            guard status == 0, settled() else {
                attempts += 1
                if attempts < 4, try recover(run, since: mark) {
                    drafting = false
                    continue
                }
                let loss = interrupted(since: mark)
                if locked({ run.cancelled }) { return nil }
                throw status == 0 ? loss : PhoneEngineError(message: "Модель не смогла прочитать переписку (код \(status)).")
            }
            cached += part
            if drafting { drafting = feedDraft(Array(part), start: position) }
            if boundaries.contains(cached.count) { snapshot() }
            let speed = Double(count) / max(0.001, Date().timeIntervalSince(started))
            size = [512, 256, 128].first { Double($0) / speed <= 0.6 } ?? 64
        }
        return reused
    }

    private func generate(_ run: Run, messages: [(role: String, content: String)], images: [Data], sampling: PhoneSampling,
                          emit: @escaping (String) -> Void) throws -> PhoneRunStats {
        guard try proceed(run) else {
            var stats = PhoneRunStats()
            stats.cancelled = true
            return stats
        }
        try ready()
        enter(run.session)
        let began = locked { marks }
        // Место под ответ; не помещается — старые сообщения уходят первыми.
        let reserve = PhoneBudget.reserve(capacity: contextSize, maxTokens: sampling.maxTokens)
        var drafting = draft != nil && sampling.mtp && sampling.grammar == nil && images.isEmpty

        var result = PhoneRunStats()
        var used = 0
        let readStarted = Date()
        if images.isEmpty {
            let prompt = try fit(messages, sampling: sampling, reserve: reserve)
            result.promptTokens = prompt.tokens.count
            guard let reused = try read(prompt.tokens, boundaries: prompt.boundaries, drafting: &drafting, run: run) else {
                result.cancelled = true
                return result
            }
            result.reusedTokens = reused
            used = prompt.tokens.count
        } else {
            used = try readImages(messages, images: images, sampling: sampling, reserve: reserve)
            result.promptTokens = used
        }
        result.readSeconds = Date().timeIntervalSince(readStarted)
        result.used = used

        let picker = makePicker(sampling)
        defer { picker.release() }
        let started = Date()
        let limit = sampling.maxTokens > 0 ? sampling.maxTokens : contextSize - used
        var bytes: [UInt8] = []
        // Стоп-строки из параметров и метки конца реплики: модель, начавшая писать
        // `<|im_end|>` или следующую реплику пользователя, свой ответ уже закончила.
        var scanner = StopScanner(stops: sampling.stop + PhoneChatFormat.turnMarkers)
        var finished = false
        // Предел рассуждений: сколько их уже и чем их закрыть.
        let kind = PhoneThinking.kind(template: template)
        var thoughts = 0
        var thinking = kind == .always && !sampling.direct
        var opening = ""
        var forced: [llama_token] = []

        /// Следит, рассуждает ли модель; предел исчерпан — дальше в ответ пойдёт закрывающая метка.
        func watchThinking(_ text: String) {
            guard sampling.reasoningLimit > 0 else { return }
            opening = String((opening + text).suffix(24))
            if opening.contains("</think>") {
                thinking = false
                opening = ""
            } else if !thinking, opening.contains("<think>") {
                thinking = true
                opening = ""
            }
            guard thinking else { return }
            thoughts += 1
            if thoughts >= sampling.reasoningLimit {
                forced = (try? tokenize(PhoneChatFormat.closeThinking(gemma: kind == .gemma4), special: false)) ?? []
                thinking = false
            }
        }

        /// Выдать токен в ответ. `false` — ответ закончен (конец реплики, стоп-строка, предел).
        func take(_ token: llama_token) -> Bool {
            if isEnd(token) { return false }
            // Служебный токен границы реплики, который llama.cpp не считает концом. Обычным текстом служебный токен не бывает.
            let special = String(decoding: piece(token, special: true), as: UTF8.self)
            let plain = piece(token)
            if PhoneChatFormat.turnMarkers.contains(special) || (special == PhoneChatFormat.endOfText && plain.isEmpty) { return false }
            result.tokens += 1
            // Служебные токены Gemma 4 (размышления, инструменты) — в теги, понятные приложению.
            if let tag = PhoneChatFormat.tags[special] { bytes += Array(tag.utf8) } else { bytes += plain }
            var text: String?
            if let decoded = String(bytes: bytes, encoding: .utf8) {
                text = decoded
            } else if bytes.count > 8 {
                // Не UTF-8 даже после нескольких токенов — показываем как есть.
                text = String(decoding: bytes, as: UTF8.self)
            }
            if let text {
                bytes = []
                watchThinking(text)
                let visible = scanner.feed(text)
                if !visible.isEmpty { emit(visible) }
                if scanner.stopped {
                    finished = true
                    return false
                }
            }
            return result.tokens < limit
        }

        guard var token = sample(picker, -1) else { throw interrupted(since: began) }
        // С картинками память переписки не восстановить: `cached` пуст, позиции считаются отдельно.
        let plain = images.isEmpty
        run.pictures = !plain
        // Память модели разошлась с `cached` (не убрались отвергнутые догадки, отказ Metal) — после ответа
        // она очищается, следующий читает переписку целиком.
        var stale = false
        while used < contextSize - 1, try proceed(run), take(token) {
            if drafting, forced.isEmpty, pendingAt == used, !pending.isEmpty {
                // MTP: голова угадывает до трёх токенов вперёд, модель проверяет их одним пакетом;
                // совпавшие принимаются, первый несовпавший токен модели идёт дальше.
                let room = min(Self.draftMax, contextSize - used - 2, limit - result.tokens)
                let guesses = room > 0 ? makeDraft(after: token, at: used, limit: room) : []
                if !guesses.isEmpty {
                    let sequence = [token] + guesses
                    let mark = locked { marks }
                    guard decode(sequence[...], at: used, outputs: sequence.count) == 0, let first = sample(picker, 0) else {
                        guard try recover(run, since: mark), let next = try advance(token, picker: picker, run: run) else {
                            stale = true
                            break
                        }
                        drafting = false
                        used += 1
                        token = next
                        continue
                    }
                    let fed = feedDraft(sequence, start: used)
                    var accepted = 0
                    var next = first
                    var stop = false
                    while accepted < guesses.count, next == guesses[accepted], !isEnd(next), let context {
                        accepted += 1
                        guard take(next) else {
                            stop = true
                            break
                        }
                        next = llama_sampler_sample(picker.chain, context, Int32(accepted))
                    }
                    result.draftedAccepted += accepted
                    used += 1 + accepted
                    cached += sequence.prefix(1 + accepted)
                    // Отвергнутые догадки — из кэша модели и головы.
                    let clean = context.map { llama_memory_seq_rm(llama_get_memory($0), 0, llama_pos(used), -1) } ?? false
                    if let draft { llama_memory_seq_rm(llama_get_memory(draft), 0, llama_pos(used), -1) }
                    if fed, rows.count >= (accepted + 1) * embd {
                        pending = Array(rows[(accepted * embd)..<((accepted + 1) * embd)])
                        pendingAt = used
                        draftCached = used
                    } else {
                        pendingAt = -1
                        drafting = false
                    }
                    if stop { break }
                    if !clean {
                        // Догадки не убрались: память — заново, дальше без ускорения.
                        guard try rebuild(cached, run: run) else { break }
                        drafting = false
                    }
                    token = next
                    continue
                }
            }
            if plain {
                let before = cached.count
                guard let next = try advance(token, picker: picker, run: run) else {
                    stale = true
                    break
                }
                if drafting {
                    // Обычный шаг: голова читает его вместе с моделью.
                    if pendingAt != before || !feedDraft([token], start: before) { drafting = false }
                }
                used += 1
                token = forced.isEmpty ? next : forced.removeFirst()
            } else {
                // Память картинок заново не прочитать: после сбоя остаётся то, что успели.
                let mark = locked { marks }
                guard decode([token], at: used, outputs: 1) == 0, let next = sample(picker, -1) else {
                    run.loss = interrupted(since: mark)
                    break
                }
                used += 1
                token = forced.isEmpty ? next : forced.removeFirst()
            }
        }
        if stale { forget() }
        if !plain { forget() }
        if !finished {
            let rest = scanner.flush()
            if !rest.isEmpty { emit(rest) }
        }
        result.cancelled = locked { run.cancelled }
        result.stoppedByLimit = !result.cancelled && (result.tokens >= limit || used >= contextSize - 1)
        result.seconds = Date().timeIntervalSince(started)
        result.used = used
        // Без ошибки оборванный ответ выглядел бы законченным.
        if let loss = run.loss, !result.cancelled { throw loss }
        return result
    }

    /// Ответ другой сессии: память прежней — в файл, память этой — из файла, если она там есть.
    private func enter(_ id: String?) {
        guard id != session else { return }
        saveSession()
        // Память служебных прогонов и «Инкогнито» другой сессии не достаётся.
        if let session, !PhoneService.keeps(session) { forget() }
        session = id
        // Файла нет — в памяти остаётся прежнее: общее начало (инструкцию) читать заново не придётся.
        if let id { _ = loadSession(id) }
    }

    // MARK: - Проверка на этом iPhone

    /// Чтение 512 токенов и 64 токена ответа: скорость и наибольшее, сколько занимала память.
    func bench() async throws -> PhoneSpeed {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.benchSync() })
            }
        }
    }

    private func benchSync() throws -> PhoneSpeed {
        try ready()
        enter(nil)
        forget()
        let mark = locked { marks }
        let interrupted = PhoneEngineError(message: "Проверка прервалась. Не сворачивайте приложение до её конца.")
        var tokens: [llama_token] = []
        while tokens.count < Self.batchSize { tokens += try tokenize("Скорость чтения и ответа модели на этом телефоне. ") }
        tokens = Array(tokens.prefix(Self.batchSize))
        var worst = PhoneMemoryProbe.sample()
        func look() {
            let now = PhoneMemoryProbe.sample()
            worst.footprint = max(worst.footprint, now.footprint)
            worst.metal = max(worst.metal, now.metal)
            if now.available > 0 { worst.available = min(worst.available > 0 ? worst.available : now.available, now.available) }
        }
        let readStarted = Date()
        guard decode(tokens[...], at: 0, outputs: 1) == 0, settled(), locked({ marks }) == mark else {
            broken = true
            throw interrupted
        }
        let readSeconds = max(0.001, Date().timeIntervalSince(readStarted))
        look()
        let picker = Picker(chain: llama_sampler_chain_init(llama_sampler_chain_default_params())!)
        llama_sampler_chain_add(picker.chain, llama_sampler_init_greedy())
        defer { picker.release() }
        let count = min(64, contextSize - tokens.count - 1)
        let started = Date()
        for index in 0..<max(1, count) {
            guard let token = sample(picker, -1), decode([token], at: tokens.count + index, outputs: 1) == 0,
                  locked({ marks }) == mark else {
                broken = true
                throw interrupted
            }
        }
        _ = settled()
        let seconds = max(0.001, Date().timeIntervalSince(started))
        look()
        forget()
        return PhoneSpeed(readPerSecond: Double(tokens.count) / readSeconds, answerPerSecond: Double(max(1, count)) / seconds,
                          peak: worst.footprint, left: worst.available, metal: worst.metal)
    }

    /// Сколько токенов займёт переписка в контексте загруженной модели. `nil` — модель не загружена или сессию остановили.
    func count(session: String? = nil, messages: [(role: String, content: String)], thinking: Bool) async -> Int? {
        await counted(session) { try? self.tokenize(self.render(messages, thinking: thinking).full).count }
    }

    /// Сколько токенов в каждом из текстов. `nil` — модель не загружена или сессию остановили.
    func count(session: String? = nil, texts: [String]) async -> [Int]? {
        await counted(session) { texts.map { (try? self.tokenize($0, special: false).count) ?? 0 } }
    }

    /// Подсчёт ждёт очереди: в ней может идти ответ другой сессии, и «Стоп» этой до его конца не ждёт.
    private func counted<Value: Sendable>(_ session: String?, _ work: @escaping @Sendable () -> Value?) async -> Value? {
        let run = Run(session: session)
        return await withCheckedContinuation { continuation in
            run.abandon = { continuation.resume(returning: nil) }
            locked { runs.append(run) }
            queue.async {
                let skipped = self.locked { () -> Bool in
                    self.runs.removeAll { $0 === run }
                    run.started = true
                    return run.cancelled
                }
                guard !skipped else {
                    run.abandon?()
                    return
                }
                continuation.resume(returning: self.vocab == nil ? nil : work())
            }
        }
    }

    /// Читает переписку в память заранее, без ответа: следующий вопрос дочитает только новое. Прерывается, как ответ.
    func prime(session: String, messages: [(role: String, content: String)], thinking: Bool) async {
        let run = Run(session: session, background: true)
        locked { runs.append(run) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                try? self.primeSync(run, messages: messages, thinking: thinking)
                self.locked { self.runs.removeAll { $0 === run } }
                continuation.resume()
            }
        }
    }

    private func primeSync(_ run: Run, messages: [(role: String, content: String)], thinking: Bool) throws {
        guard try proceed(run) else { return }
        try ready()
        enter(run.session)
        let tokens = try tokenize(render(messages, thinking: thinking).base)
        guard tokens.count > 1, tokens.count < contextSize - 1 else { return }
        var drafting = draft != nil
        _ = try read(tokens, boundaries: [tokens.count], drafting: &drafting, run: run)
    }

    // MARK: - MTP

    /// Голова MTP читает те же токены, что только что прочитала модель, в паре со скрытыми
    /// состояниями модели со сдвигом на один: первый токен — с состоянием, оставшимся с прошлого
    /// раза, токен k — с состоянием токена k-1. Строки модели запоминаются (`rows`).
    private func feedDraft(_ tokens: [llama_token], start: Int) -> Bool {
        guard let draft, let draftBatch, let context, embd > 0, !tokens.isEmpty, pendingAt == start,
              pending.count == embd, let source = llama_get_embeddings_nextn(context) else { return false }
        let count = tokens.count
        rows = Array(UnsafeBufferPointer(start: source, count: count * embd))
        var states = pending
        if count > 1 { states += rows[0..<((count - 1) * embd)] }
        llama_batch_ext_clear(draftBatch)
        let status: Int32 = states.withUnsafeBufferPointer { buffer in
            for (index, token) in tokens.enumerated() {
                let slot = llama_batch_ext_add_token(draftBatch, 0, token)
                guard slot >= 0 else { return -1 }
                var position = llama_pos(start + index)
                _ = llama_batch_ext_set_pos(draftBatch, slot, &position)
                _ = llama_batch_ext_set_embd_state(draftBatch, slot,
                                                   llama_embd(data: buffer.baseAddress! + index * embd, n_rows: 1, n_embd: embd))
            }
            return llama_process(draft, LLAMA_PROCESS_TYPE_DECODE, draftBatch)
        }
        guard status == 0 else {
            pendingAt = -1
            return false
        }
        pending = Array(rows[((count - 1) * embd)..<(count * embd)])
        pendingAt = start + count
        draftCached = start + count
        return true
    }

    /// Черновик до `limit` токенов: голова уверенно предсказывает следующий токен — он идёт
    /// в черновик, её скрытое состояние — на следующий шаг.
    private func makeDraft(after last: llama_token, at position: Int, limit: Int) -> [llama_token] {
        guard let draft, let draftBatch, let vocab else { return [] }
        let vocabSize = Int(llama_vocab_n_tokens(vocab))
        var guesses: [llama_token] = []
        var token = last
        var state = pending
        while guesses.count < limit {
            llama_batch_ext_clear(draftBatch)
            let status: Int32 = state.withUnsafeBufferPointer { buffer in
                let slot = llama_batch_ext_add_token(draftBatch, 0, token)
                guard slot >= 0 else { return -1 }
                var place = llama_pos(position + guesses.count)
                _ = llama_batch_ext_set_pos(draftBatch, slot, &place)
                _ = llama_batch_ext_set_output_logits(draftBatch, slot, true)
                _ = llama_batch_ext_set_embd_state(draftBatch, slot,
                                                   llama_embd(data: buffer.baseAddress, n_rows: 1, n_embd: embd))
                return llama_process(draft, LLAMA_PROCESS_TYPE_DECODE, draftBatch)
            }
            guard status == 0, let logits = llama_get_logits_ith(draft, 0) else { break }
            let best = Self.confident(logits, count: vocabSize)
            guard best.probability >= Self.draftConfidence, !llama_vocab_is_eog(vocab, best.token),
                  let row = llama_get_embeddings_nextn_ith(draft, 0) else { break }
            guesses.append(best.token)
            state = Array(UnsafeBufferPointer(start: row, count: embd))
            token = best.token
        }
        // Ячейки черновика в кэше головы не нужны: после проверки туда лягут принятые токены.
        llama_memory_seq_rm(llama_get_memory(draft), 0, llama_pos(position), -1)
        return guesses
    }

    /// Лучший токен и его вероятность среди десяти лучших (как сэмплер top-k 10 у llama.cpp).
    private static func confident(_ logits: UnsafeMutablePointer<Float>, count: Int) -> (token: llama_token, probability: Float) {
        var best = -Float.infinity
        var index = 0
        for i in 0..<count where logits[i] > best {
            best = logits[i]
            index = i
        }
        var near: [Float] = []
        for i in 0..<count where logits[i] > best - 12 { near.append(logits[i]) }
        near.sort(by: >)
        let sum = near.prefix(10).reduce(Float(0)) { $0 + exp($1 - best) }
        return (llama_token(index), sum > 0 ? 1 / sum : 0)
    }

    // MARK: - Картинки

    /// Читает переписку с картинками последнего вопроса через mtmd. Возвращает, сколько
    /// позиций заняла переписка в контексте. Проектор зрения (0,7–1 ГБ) живёт только здесь.
    private func readImages(_ messages: [(role: String, content: String)], images: [Data],
                            sampling: PhoneSampling, reserve: Int) throws -> Int {
        guard let model, let context, let file = config?.vision, FileManager.default.fileExists(atPath: file) else {
            throw PhoneEngineError(message: "Эта модель на телефоне не видит картинки: нет файла зрения (mmproj). Добавьте его в «Модели на телефоне».")
        }
        // Картинки в `cached` не записать: переписка с ними читается целиком, и следующий ответ — тоже.
        forget()
        var params = mtmd_context_params_default()
        params.use_gpu = config?.gpu ?? true
        params.n_threads = threads
        params.print_timings = false
        params.warmup = false
        guard let vision = mtmd_init_from_file(file, model, params) else {
            throw PhoneEngineError(message: "Не удалось открыть файл зрения этой модели: он ей не подходит или не хватило памяти.")
        }
        defer { mtmd_free(vision) }
        guard mtmd_support_vision(vision) else {
            throw PhoneEngineError(message: "Файл зрения этой модели картинки не читает.")
        }
        var bitmaps: [OpaquePointer?] = []
        defer { for bitmap in bitmaps { if let bitmap { mtmd_bitmap_free(bitmap) } } }
        for data in images {
            guard let picture = Self.pixels(data) else { continue }
            let bitmap = picture.rgb.withUnsafeBufferPointer { buffer in
                mtmd_bitmap_init(UInt32(picture.width), UInt32(picture.height), buffer.baseAddress)
            }
            if let bitmap { bitmaps.append(bitmap) }
        }
        guard !bitmaps.isEmpty else { throw PhoneEngineError(message: "Не удалось прочитать картинку.") }
        let marker = String(cString: mtmd_default_marker())
        var history = messages
        // Метки картинок — в начало последнего вопроса: на их место mtmd подставит изображения.
        if let last = history.lastIndex(where: { $0.role == "user" }) {
            history[last].content = String(repeating: marker + "\n", count: bitmaps.count) + history[last].content
        }
        while true {
            let text = render(history, thinking: sampling.thinking, direct: sampling.direct).full + sampling.prefix
            guard let chunks = mtmd_input_chunks_init() else { throw PhoneEngineError(message: "Не хватило памяти для картинки.") }
            defer { mtmd_input_chunks_free(chunks) }
            let special = addsSpecial(text)
            let count = bitmaps.count
            let status: Int32 = text.withCString { raw in
                var input = mtmd_input_text(text: raw, text_len: strlen(raw), add_special: special, parse_special: true)
                return mtmd_tokenize(vision, chunks, &input, &bitmaps, count)
            }
            guard status == 0 else {
                throw PhoneEngineError(message: "Модель не смогла прочитать картинку (код \(status)).")
            }
            if Int(mtmd_helper_get_n_tokens(chunks)) > contextSize - reserve {
                let lastUser = history.lastIndex { $0.role == "user" } ?? history.count - 1
                guard let index = history.firstIndex(where: { $0.role != "system" }), index < lastUser else {
                    throw PhoneEngineError(message: "Картинка с вопросом не помещается в контекст модели (\(contextSize) токенов). Увеличьте контекст в настройках модели.")
                }
                history.remove(at: index)
                continue
            }
            var past: llama_pos = 0
            let read = mtmd_helper_eval_chunks(vision, context, chunks, 0, 0, Int32(Self.batchSize), true, &past)
            guard read == 0 else {
                broken = true
                throw PhoneEngineError(message: "Модель не смогла прочитать картинку (код \(read)).")
            }
            return Int(past)
        }
    }

    /// Пиксели RGB (по три байта), длинная сторона не больше 1536 — дальше mtmd всё равно уменьшит.
    private static func pixels(_ data: Data) -> (rgb: [UInt8], width: Int, height: Int)? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let canvas = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            canvas.interpolationQuality = .high
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            rgb[index * 3] = rgba[index * 4]
            rgb[index * 3 + 1] = rgba[index * 4 + 1]
            rgb[index * 3 + 2] = rgba[index * 4 + 2]
        }
        return (rgb, width, height)
    }

    private func makePicker(_ sampling: PhoneSampling) -> Picker {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        let picker = Picker(chain: chain, rules: sampling.grammar, vocab: vocab)
        // Порядок звеньев — как в llama.cpp: штрафы, DRY, top-n-sigma, top-k, typical, top-p, min-p, XTC, температура.
        if sampling.repeatLastN > 0,
           sampling.repeatPenalty != 1 || sampling.presencePenalty != 0 || sampling.frequencyPenalty != 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(
                llama_vocab_n_tokens(vocab), sampling.repeatLastN, max(0.01, sampling.repeatPenalty),
                sampling.frequencyPenalty, sampling.presencePenalty))
        }
        if sampling.dryMultiplier > 0, sampling.dryPenaltyLastN > 0 {
            // Разрыв последовательностей, как в llama.cpp по умолчанию: перевод строки, двоеточие, кавычка, звёздочка.
            // Типы указаны явно: без них Swift пытался превратить строки литерала прямо в указатели (сборка 0.15.0).
            let words: [String] = ["\n", ":", "\"", "*"]
            let breakers: [UnsafeMutablePointer<CChar>?] = words.map { word in strdup(word) }
            defer { breakers.forEach { free($0) } }
            var pointers: [UnsafePointer<CChar>?] = breakers.map { copy in copy.map { UnsafePointer<CChar>($0) } }
            llama_sampler_chain_add(chain, llama_sampler_init_dry(
                vocab, sampling.dryMultiplier, sampling.dryBase, sampling.dryAllowedLength,
                sampling.dryPenaltyLastN, &pointers, pointers.count))
        }
        if sampling.temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
            return picker
        }
        let seed = sampling.seed < 0 ? UInt32.random(in: 0...UInt32.max - 1) : UInt32(truncatingIfNeeded: sampling.seed)
        if sampling.topNSigma > 0 { llama_sampler_chain_add(chain, llama_sampler_init_top_n_sigma(sampling.topNSigma)) }
        if sampling.topK > 0 { llama_sampler_chain_add(chain, llama_sampler_init_top_k(sampling.topK)) }
        if sampling.typicalP > 0, sampling.typicalP < 1 { llama_sampler_chain_add(chain, llama_sampler_init_typical(sampling.typicalP, 1)) }
        if sampling.topP > 0, sampling.topP < 1 { llama_sampler_chain_add(chain, llama_sampler_init_top_p(sampling.topP, 1)) }
        if sampling.minP > 0 { llama_sampler_chain_add(chain, llama_sampler_init_min_p(sampling.minP, 1)) }
        if sampling.xtcProbability > 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_xtc(sampling.xtcProbability, sampling.xtcThreshold, 1, seed))
        }
        llama_sampler_chain_add(chain, llama_sampler_init_temp(sampling.temperature))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(seed))
        return picker
    }

    // MARK: - Текст и токены

    /// Промпт, который помещается в контекст: лишнее уходит с начала переписки. `boundaries` — места, куда модели без
    /// отката понадобится вернуться: конец переписки перед вопросом (служебный запрос, другой вопрос) и конец вопроса.
    private func fit(_ messages: [(role: String, content: String)], sampling: PhoneSampling, reserve: Int) throws
        -> (tokens: [llama_token], boundaries: [Int]) {
        let thinking = sampling.thinking
        var history = messages
        while true {
            let text = render(history, thinking: thinking, direct: sampling.direct)
            let tokens = try tokenize(text.full + sampling.prefix)
            if tokens.count <= contextSize - reserve {
                guard needsSnapshots else { return (tokens, []) }
                var boundaries: [Int] = []
                if history.count > 2 {
                    boundaries.append(Self.common(try tokenize(render(Array(history.dropLast()), thinking: thinking).base), tokens))
                }
                boundaries.append(Self.common(try tokenize(text.base), tokens))
                return (tokens, boundaries.filter { $0 > 0 })
            }
            let firstTurn = history.firstIndex { $0.role != "system" }
            guard let index = firstTurn, history.count - index > 1 else {
                throw PhoneEngineError(message: "Сообщение не помещается в контекст модели (\(contextSize) токенов). Сократите его.")
            }
            history.remove(at: index)
        }
    }

    /// Сколько первых токенов у двух промптов общие; последний токен второго — всегда нет: от него начинается ответ.
    private static func common(_ a: [llama_token], _ b: [llama_token]) -> Int {
        var count = 0
        while count < min(a.count, b.count - 1), a[count] == b[count] { count += 1 }
        return count
    }

    /// Промпт по шаблону чата из самой модели (Gemma 4 — своим кодом, её шаблон только Jinja);
    /// незнакомый шаблон — ChatML. `base` — то же без начала ответа. `direct` — отвечать сразу, без рассуждений.
    private func render(_ messages: [(role: String, content: String)], thinking: Bool, direct: Bool = false)
        -> (full: String, base: String) {
        let kind = PhoneThinking.kind(template: template)
        // Границы реплик ставит только шаблон. Инструкция — наша: в ней бывают метки инструментов Gemma 4.
        let messages = messages.map { $0.role == "system" ? $0 : (role: $0.role, content: PhoneMarkup.boundaries($0.content)) }
        if let custom = PhoneChatFormat.render(template: template, messages: messages,
                                               thinking: thinking && kind == .gemma4) {
            return (custom, String(custom.dropLast(PhoneChatFormat.answerStart.count)))
        }
        let full = templated(messages, answer: true)
        let base = templated(messages, answer: false)
        // Qwen3 и похожие: пустой блок размышлений в начале ответа выключает их.
        return (kind == .switchable && (direct || !thinking) ? full + PhoneChatFormat.thinkingOff : full, base)
    }

    private func templated(_ messages: [(role: String, content: String)], answer: Bool) -> String {
        let roles = messages.map { strdup($0.role) }
        let contents = messages.map { strdup($0.content) }
        defer {
            roles.forEach { free($0) }
            contents.forEach { free($0) }
        }
        var chat = zip(roles, contents).map { llama_chat_message(role: UnsafePointer($0), content: UnsafePointer($1)) }
        let length = messages.reduce(0) { $0 + $1.content.utf8.count } * 2 + 1024
        var buffer = [CChar](repeating: 0, count: length)
        var written = llama_chat_apply_template(template, &chat, chat.count, answer, &buffer, Int32(buffer.count))
        if written > buffer.count {
            buffer = [CChar](repeating: 0, count: Int(written) + 1)
            written = llama_chat_apply_template(template, &chat, chat.count, answer, &buffer, Int32(buffer.count))
        }
        guard written > 0 else { return chatML(messages, answer: answer) }
        let bytes = buffer.prefix(Int(written)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func chatML(_ messages: [(role: String, content: String)], answer: Bool) -> String {
        messages.map { "<|im_start|>\($0.role)\n\($0.content)<|im_end|>\n" }.joined() + (answer ? "<|im_start|>assistant\n" : "")
    }

    /// Добавлять ли BOS: если шаблон уже начинается с него, второй не нужен. У части моделей
    /// BOS нет (-1) — такой токен в текст не превращаем: llama.cpp упал бы на неверном номере.
    private func addsSpecial(_ text: String) -> Bool {
        guard let vocab else { return true }
        let bosToken = llama_vocab_bos(vocab)
        if bosToken >= 0, llama_vocab_get_add_bos(vocab) {
            let bos = String(decoding: piece(bosToken, special: true), as: UTF8.self)
            if !bos.isEmpty, text.hasPrefix(bos) { return false }
        }
        return true
    }

    /// `special` — с токеном начала текста, если модель его ждёт.
    private func tokenize(_ text: String, special: Bool = true) throws -> [llama_token] {
        guard let vocab else { throw PhoneEngineError(message: "Модель не загружена.") }
        let addSpecial = special && addsSpecial(text)
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 16)
        var count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addSpecial, true)
        if count < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-count))
            count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addSpecial, true)
        }
        guard count >= 0 else { throw PhoneEngineError(message: "Не удалось разобрать текст на токены.") }
        return Array(tokens.prefix(Int(count)))
    }

    /// Конец ответа. Словарь берётся каждый раз заново: в фоне модель могла смениться вместе с ним.
    private func isEnd(_ token: llama_token) -> Bool { vocab.map { llama_vocab_is_eog($0, token) } ?? true }

    private func piece(_ token: llama_token, special: Bool = false) -> [UInt8] {
        guard let vocab else { return [] }
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, special)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, special)
        }
        guard count > 0 else { return [] }
        return buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }
    }
}
#else
/// Симулятор: в релизе llama.cpp нет слоя для него, движок не подключается.
/// Режим снимков отвечает заготовленным текстом и сюда не обращается.
final class LlamaRunner: @unchecked Sendable {
    private static let unavailable = PhoneEngineError(message: "В симуляторе движка llama.cpp нет — модели на телефоне работают только на iPhone.")

    static var defaultFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PhoneState", isDirectory: true)
    }

    init(folder: URL = LlamaRunner.defaultFolder) {}

    static func removeStates(_ session: String? = nil, folder: URL = LlamaRunner.defaultFolder) {}

    func rename(_ old: String, to new: String) {}

    func discard(_ id: String) {}

    func load(_ wanted: PhoneEngineConfig, progress: @escaping @Sendable (Double) -> Void) async throws -> PhoneLoaded {
        throw Self.unavailable
    }

    func cancelLoad() {}

    func unload() async {}

    func pause() {}

    func resume() {}

    func suspend() async {}

    func cancel(_ session: String? = nil) {}

    func cancelBackground() {}

    func bench() async throws -> PhoneSpeed { throw Self.unavailable }

    func count(session: String? = nil, messages: [(role: String, content: String)], thinking: Bool) async -> Int? { nil }

    func count(session: String? = nil, texts: [String]) async -> [Int]? { nil }

    func prime(session: String, messages: [(role: String, content: String)], thinking: Bool) async {}

    func stream(session: String? = nil, messages: [(role: String, content: String)], images: [Data] = [], sampling: PhoneSampling,
                background: Bool = false,
                stats: @escaping @Sendable (PhoneRunStats) -> Void) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: Self.unavailable) }
    }
}
#endif
