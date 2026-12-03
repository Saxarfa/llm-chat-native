import Foundation

/// Модели, которые работают прямо на iPhone (этап 8): файлы GGUF и движок llama.cpp.
/// В чатах такая модель записывается как `phone/<имя файла>`.
enum PhoneModelID {
    static let prefix = "phone/"

    static func isPhone(_ id: String) -> Bool { id.hasPrefix(prefix) }

    static func make(file: String) -> String { prefix + file }

    static func file(of id: String) -> String { String(id.dropFirst(prefix.count)) }
}

/// Скачанная или добавленная модель. Список хранится рядом с файлами (`models.json`).
struct PhoneModel: Codable, Identifiable, Equatable {
    /// Имя файла в папке моделей — оно же часть id в чатах. У модели из нескольких файлов — имя первого.
    var file: String
    /// Откуда скачана (`автор/репозиторий` на Hugging Face); `nil` — добавлена из «Файлов».
    var repo: String?
    /// Размер всех файлов модели.
    var size: Int64
    var added: Double

    var id: String { file }
    var chatID: String { PhoneModelID.make(file: file) }
    var name: String { PhoneModelNames.title(file) }
    var quant: String? { PhoneModelNames.quant(file) }
}

/// Репозиторий в поиске Hugging Face.
struct HFRepo: Identifiable, Equatable {
    let id: String
    let downloads: Int
    let likes: Int

    init(id: String, downloads: Int = 0, likes: Int = 0) {
        self.id = id
        self.downloads = downloads
        self.likes = likes
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        downloads = (json["downloads"] as? NSNumber)?.intValue ?? 0
        likes = (json["likes"] as? NSNumber)?.intValue ?? 0
    }

    var author: String { id.split(separator: "/").first.map(String.init) ?? "" }
    var name: String { id.split(separator: "/").dropFirst().joined(separator: "/") }
}

/// Файл GGUF в репозитории. Модель из нескольких частей — одна строка: размер общий, качаются все части.
struct HFFile: Identifiable, Equatable {
    /// Один файл на Hugging Face.
    struct Part: Codable, Equatable {
        let path: String
        let size: Int64
        /// SHA-256 содержимого (`lfs.oid`): по нему проверяется скачанное.
        var sha: String?

        var file: String { (path as NSString).lastPathComponent }
    }

    let parts: [Part]

    init(path: String, size: Int64, sha: String? = nil) {
        parts = [Part(path: path, size: size, sha: sha)]
    }

    init(parts: [Part]) {
        self.parts = parts
    }

    /// Путь внутри репозитория (бывает в подпапке, например `Q4_K_M/model.gguf`); у частей — путь первой.
    var path: String { parts.first?.path ?? "" }
    var size: Int64 { parts.reduce(0) { $0 + $1.size } }
    var id: String { path }
    var file: String { (path as NSString).lastPathComponent }
    var quant: String? { PhoneModelNames.quant(file) }

    /// Из дерева репозитория — только модели: без проекторов картинок (`mmproj`) и отдельных голов MTP.
    /// Части многофайловой модели собираются в одну строку; неполный набор не предлагается.
    static func list(_ tree: [[String: Any]]) -> [HFFile] {
        var whole: [HFFile] = []
        var split: [String: [Int: Part]] = [:]
        for part in parts(tree) where isUsable(part.path) {
            guard let number = PhoneSplit.parse(part.file), number.count > 1 else {
                whole.append(HFFile(parts: [part]))
                continue
            }
            let folder = (part.path as NSString).deletingLastPathComponent
            split["\(folder)/\(number.base)/\(number.count)", default: [:]][number.index] = part
        }
        for (key, items) in split {
            guard let count = Int(key.split(separator: "/").last ?? ""), items.count == count else { continue }
            whole.append(HFFile(parts: items.sorted { $0.key < $1.key }.map(\.value)))
        }
        return whole.sorted { $0.size < $1.size }
    }

    /// Проекторы картинок (`mmproj`): с ними модель видит изображения (библиотека mtmd llama.cpp).
    static func projectors(_ tree: [[String: Any]]) -> [HFFile] {
        parts(tree).filter { part in
            let name = part.file.lowercased()
            return name.hasSuffix(".gguf") && name.contains("mmproj") && PhoneSplit.parse(name) == nil
        }
        .map { HFFile(parts: [$0]) }
    }

    private static func parts(_ tree: [[String: Any]]) -> [Part] {
        tree.compactMap { item -> Part? in
            guard (item["type"] as? String) == "file", let path = item["path"] as? String else { return nil }
            let lfs = item["lfs"] as? [String: Any]
            let size = (lfs?["size"] as? NSNumber)?.int64Value ?? (item["size"] as? NSNumber)?.int64Value ?? 0
            let sha = (lfs?["oid"] as? String).flatMap { $0.count == 64 ? $0.lowercased() : nil }
            return Part(path: path, size: size, sha: sha)
        }
    }

    /// Какой проектор качать: F16 (лучше всего работает на Metal), затем BF16, Q8_0, самый лёгкий.
    static func bestProjector(_ list: [HFFile]) -> HFFile? {
        func name(_ file: HFFile) -> String { file.file.lowercased() }
        return list.first { name($0).contains("f16") && !name($0).contains("bf16") }
            ?? list.first { name($0).contains("bf16") }
            ?? list.first { name($0).contains("q8") }
            ?? list.min { $0.size < $1.size }
    }

    static func isUsable(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        guard name.hasSuffix(".gguf") else { return false }
        if name.contains("mmproj") { return false }
        // Отдельные «головы» MTP (`MTP/mtp-gemma-4-…gguf`, ~77 МБ) — не модель: сами по себе не отвечают
        // (снимок пользователя 16.11.2026: их предлагали скачать как Q4_0). Модели со встроенным MTP
        // (`…-MTP-Q4_K_M.gguf`) остаются.
        if name.hasPrefix("mtp-") || name.hasPrefix("mtp_") { return false }
        let folders = (path as NSString).deletingLastPathComponent.lowercased().split(separator: "/")
        if folders.contains(where: { $0 == "mtp" }) { return false }
        return true
    }
}

enum PhoneModelNames {
    private static let quantPattern = #"(?i)(?:^|[-_.])((?:I?Q\d(?:_[A-Z0-9]+)*)|BF16|F16|F32|MXFP4(?:_MOE)?)(?=\.gguf$|[-_.])"#
    /// Собирается один раз: `quant` зовут строки списков на каждой перерисовке (раньше — новый разбор шаблона
    /// на каждый вызов, аудит 20.11.2026). `NSRegularExpression` неизменяем и потокобезопасен.
    private static let quantRegex = try? NSRegularExpression(pattern: quantPattern)

    /// Квантование из имени файла: `Q4_K_M`, `IQ3_XXS`, `Q8_0`, `F16`.
    static func quant(_ raw: String) -> String? {
        guard let regex = quantRegex else { return nil }
        let file = whole(raw)
        let range = NSRange(file.startIndex..., in: file)
        guard let match = regex.matches(in: file, range: range).last,
              let found = Range(match.range(at: 1), in: file) else { return nil }
        return file[found].uppercased()
    }

    /// Имя модели без номера части: `модель-00001-of-00002.gguf` → `модель.gguf`.
    private static func whole(_ file: String) -> String {
        PhoneSplit.parse(file).map { $0.base + ".gguf" } ?? file
    }

    /// Имя для списка: без `.gguf` и квантования, с пробелами вместо дефисов.
    static func title(_ raw: String) -> String {
        let file = whole(raw)
        var name = file
        if name.lowercased().hasSuffix(".gguf") { name = String(name.dropLast(5)) }
        if let quant = quant(file), let range = name.range(of: quant, options: [.caseInsensitive, .backwards]) {
            name.removeSubrange(range)
        }
        // Разделитель перед квантованием может быть и точкой («Qwen3.5-9B.Q4_K_M.gguf»): без этого
        // в имени оставалась точка — «Qwen3.5 9B. · Q4_K_M» (снимок пользователя 16.11.2026).
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
        name = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        name = name.split(separator: " ").joined(separator: " ")
        return name.isEmpty ? file : name
    }

    /// Имя в выборе модели и в чате: `Qwen3 4B Instruct · Q4_K_M`.
    static func display(_ id: String) -> String {
        let file = PhoneModelID.file(of: id)
        guard let quant = quant(file) else { return title(file) }
        return title(file) + " · " + quant
    }
}

/// Хватит ли телефону памяти на модель. Пределов два, и считаются они отдельно: предел приложения (за него iOS
/// закрывает приложение) и предел видеочипа. Веса модели отображаются из файла: в предел видеочипа они входят
/// всегда, в предел приложения — только если так показал замер на этом телефоне.
enum PhoneMemory {
    /// Сколько нужно модели с таким контекстом.
    struct Need: Equatable {
        /// Веса, которые держит видеочип (без таблицы, которую движок читает с диска).
        var weights: Int64
        /// Кэш контекста.
        var cache: Int64
        /// Рабочие буферы движка.
        var buffers: Int64 = PhoneMemory.buffers
        /// Файл зрения: занимает память, пока модель смотрит на картинку.
        var vision: Int64 = 0

        var total: Int64 { weights + cache + buffers + vision }

        /// Сколько войдёт в предел приложения.
        func app(_ weightsCounted: Bool) -> Int64 { cache + buffers + vision + (weightsCounted ? weights : 0) }
    }

    /// Что есть у телефона. Ноль — предел неизвестен.
    struct Limits: Equatable {
        /// Сколько приложению можно занять ещё — без модели в памяти.
        var app: Int64
        var metal: Int64
        /// Веса модели идут в предел приложения.
        var weightsCounted = false
    }

    enum Fit: Equatable {
        case fits, tight, tooBig
    }

    static let buffers: Int64 = 220_000_000
    /// Сколько должно остаться приложению, чтобы iOS его не закрыла.
    static let spare: Int64 = 700_000_000
    private static let least: Int64 = 250_000_000

    static func fit(_ need: Need, _ limits: Limits) -> Fit {
        let app = need.app(limits.weightsCounted)
        guard limits.app > 0 || limits.metal > 0 else { return .tight }
        if limits.metal > 0, need.total > limits.metal { return .tooBig }
        if limits.app > 0, app > limits.app - least { return .tooBig }
        if limits.metal > 0, need.total > limits.metal * 85 / 100 { return .tight }
        if limits.app > 0, app > limits.app - spare { return .tight }
        return .fits
    }

    /// Грубая оценка кэша, пока заголовок файла не прочитан.
    static func roughCache(_ context: Int, _ cache: PhoneCacheTypes) -> Int64 {
        Int64(context) * 80_000 * (cache.keys.sixteenths + cache.values.sixteenths) / 32
    }

    /// Контекст «Авто» и сжатие кэша к нему: наибольший контекст, с которым модель помещается с запасом; кэш сжимается
    /// сильнее, только если выбранный контекст иначе не помещается. Не помещается ничего — наименьший контекст
    /// с самым сильным сжатием.
    static func plan(contexts: [Int], order: [PhoneCacheTypes], limits: Limits,
                     need: (Int, PhoneCacheTypes) -> Need) -> (context: Int, cache: PhoneCacheTypes) {
        let sorted = contexts.sorted()
        let first = order.first ?? .q8
        guard let smallest = sorted.first else { return (4096, first) }
        // «Авто»: размер растёт, пока хватает обычного сжатия.
        if sorted.count > 1 {
            if let best = sorted.last(where: { fit(need($0, first), limits) == .fits }) { return (best, first) }
        }
        for wanted in [Fit.fits, .tight] {
            if let cache = order.first(where: { fit(need(smallest, $0), limits) == wanted }) { return (smallest, cache) }
        }
        return (smallest, order.last ?? first)
    }

    static func gigabytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / 1_000_000_000
        if value >= 10 { return String(format: "%.0f ГБ", value) }
        if value >= 1 { return String(format: "%.1f ГБ", value).replacingOccurrences(of: ".", with: ",") }
        return String(format: "%.0f МБ", value * 1000)
    }
}

/// «Держать в памяти»: когда выгружать модель, которой не пользуются.
enum PhoneKeep: String, CaseIterable {
    case auto, five, thirty, open

    static let key = "phone_keep"
    static let preloadKey = "phone_preload"

    var title: String {
        switch self {
        case .auto: return "Авто"
        case .five: return "5 минут"
        case .thirty: return "30 минут"
        case .open: return "Пока открыто приложение"
        }
    }

    /// Через сколько секунд без вопросов выгрузить; `nil` — не выгружать. `phoneModel` — сейчас выбрана модель телефона.
    func seconds(phoneModel: Bool) -> Double? {
        switch self {
        case .auto: return phoneModel ? 600 : 120
        case .five: return 300
        case .thirty: return 1800
        case .open: return nil
        }
    }
}

/// Замеры памяти одной модели: до загрузки, после неё и после первого ответа.
struct PhoneMeasure: Codable, Equatable {
    var date: Double
    var context: Int
    var cache: String
    var before: PhoneMemorySample
    var loaded: PhoneMemorySample
    var answered: PhoneMemorySample?

    /// Сколько модель заняла в пределе приложения.
    var app: Int64 { max(0, before.available - (answered ?? loaded).available) }

    /// Идут ли веса в предел приложения: занято заметно больше кэша и буферов. `nil` — по замеру не понять.
    func weightsCounted(need: PhoneMemory.Need) -> Bool? {
        guard before.available > 0, answered != nil, need.weights > 500_000_000 else { return nil }
        let extra = app - need.cache - need.buffers
        if extra > need.weights / 2 { return true }
        if extra < need.weights / 4 { return false }
        return nil
    }
}

/// Скорость загрузки: сглаженная за последние секунды, чтобы цифра не прыгала.
struct TransferMeter: Equatable {
    private(set) var bytesPerSecond: Double
    private var lastBytes: Int64 = 0
    private var lastTime: TimeInterval = 0
    /// Когда байты прибавлялись в последний раз.
    private var changedAt: TimeInterval = 0

    init(bytesPerSecond: Double = 0) {
        self.bytesPerSecond = bytesPerSecond
    }

    mutating func add(bytes: Int64, at time: TimeInterval) {
        if lastTime == 0 || bytes < lastBytes {
            lastBytes = bytes
            lastTime = time
            changedAt = time
            return
        }
        if bytes > lastBytes { changedAt = time }
        let elapsed = time - lastTime
        guard elapsed >= 0.5 else { return }
        let rate = Double(bytes - lastBytes) / elapsed
        bytesPerSecond = bytesPerSecond == 0 ? rate : bytesPerSecond * 0.7 + rate * 0.3
        lastBytes = bytes
        lastTime = time
    }

    /// Данные давно не приходят: скорость и время уже неправда.
    func stalled(at time: TimeInterval) -> Bool {
        changedAt > 0 && time - changedAt > 5
    }

    /// Строка под полосой загрузки.
    func line(received: Int64, total: Int64, at time: TimeInterval) -> String {
        var parts = ["\(PhoneMemory.gigabytes(received)) из \(PhoneMemory.gigabytes(total))"]
        if stalled(at: time) {
            parts.append("нет данных…")
        } else if bytesPerSecond > 0 {
            parts.append(Self.speed(bytesPerSecond))
            if total > received { parts.append("осталось " + Self.remaining(Double(total - received) / bytesPerSecond)) }
        } else if total > 0 {
            parts.append("\(Int(Double(received) / Double(total) * 100))%")
        }
        return parts.joined(separator: " · ")
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        let megabytes = bytesPerSecond / 1_000_000
        if megabytes >= 100 { return String(format: "%.0f МБ/с", megabytes) }
        if megabytes >= 1 { return String(format: "%.1f МБ/с", megabytes).replacingOccurrences(of: ".", with: ",") }
        return String(format: "%.0f КБ/с", bytesPerSecond / 1000)
    }

    static func remaining(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds < 60 { return "~\(max(1, Int(seconds.rounded()))) с" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "~\(minutes) мин" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "~\(hours) ч" : "~\(hours) ч \(rest) мин"
    }
}

/// Делит вывод модели на размышления (`<think>…</think>`) и ответ — как это делает сервер.
enum ThinkSplitter {
    static func split(_ raw: String) -> (reasoning: String, text: String) {
        let parts = splitTags(raw)
        return (stripHeader(parts.reasoning), parts.text)
    }

    /// Gemma 4 начинает размышление строкой «thought».
    private static func stripHeader(_ reasoning: String) -> String {
        guard reasoning.hasPrefix("thought") else { return reasoning }
        let rest = reasoning.dropFirst("thought".count)
        guard rest.isEmpty || rest.first?.isNewline == true else { return reasoning }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitTags(_ raw: String) -> (reasoning: String, text: String) {
        var body = raw
        let trimmed = body.drop { $0.isWhitespace }
        guard trimmed.hasPrefix("<think>") else {
            // Шаблон Qwen сам открывает размышление — в выводе остаётся только закрывающий тег.
            if let close = body.range(of: "</think>") {
                return (String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                        String(body[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return ("", raw)
        }
        body = String(trimmed.dropFirst("<think>".count))
        if let close = body.range(of: "</think>") {
            return (String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                    String(body[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Размышление ещё идёт.
        return (body.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }
}

/// Параметры выборки из настроек модели (сама структура — в `PhoneEngineTypes.swift`).
extension PhoneSampling {
    init(config: [String: Any]) {
        self.init()
        func number(_ key: String) -> Double? { ChatParameters.number(config[key]) }
        if let value = number("temperature") { temperature = Float(value) }
        if let value = number("top_p") { topP = Float(value) }
        if let value = number("top_k") { topK = Int32(max(0, value)) }
        if let value = number("min_p") { minP = Float(value) }
        if let value = number("repeat_penalty") { repeatPenalty = Float(value) }
        if let value = number("presence_penalty") { presencePenalty = Float(value) }
        if let value = number("frequency_penalty") { frequencyPenalty = Float(value) }
        if let value = number("repeat_last_n") { repeatLastN = Int32(max(0, min(value, 100_000))) }
        if let value = number("typical_p") { typicalP = Float(value) }
        if let value = number("top_n_sigma") { topNSigma = Float(max(0, value)) }
        if let value = number("xtc_probability") { xtcProbability = Float(value) }
        if let value = number("xtc_threshold") { xtcThreshold = Float(value) }
        if let value = number("dry_multiplier") { dryMultiplier = Float(max(0, value)) }
        if let value = number("dry_base") { dryBase = Float(max(1, value)) }
        if let value = number("dry_allowed_length") { dryAllowedLength = Int32(max(1, min(value, 1000))) }
        if let value = number("dry_penalty_last_n") { dryPenaltyLastN = Int32(max(0, min(value, 100_000))) }
        if let value = number("seed") { seed = Int64(value) }
        if let value = number("max_tokens") { maxTokens = Int(value) }
        stop = ((config["stop"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
        thinking = (config["thinking"] as? Bool) ?? false
        mtp = (config["mtp"] as? Bool) ?? true
        if let value = number(Self.reasoningKey), value > 0 { reasoningLimit = Int(value) }
    }

    /// «Предел рассуждений» в параметрах модели. Нет значения — без предела.
    static let reasoningKey = "phone_reasoning"
    static let reasoningChoices = [256, 512, 1024, 2048, 4096]
}
