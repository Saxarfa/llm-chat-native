import Foundation
import CoreFoundation

/// Данные студии картинок — те же, что у сайта (`studioTypes.ts`, `useImageDraft.ts`,
/// `imageModels.tsx`, `imageLoras.ts`). Менять вместе с сайтом.

/// LoRA в черновике: имя файла в ComfyUI и сила для модели и CLIP.
struct StudioLora: Equatable, Identifiable {
    var name: String
    var strength: Double = 1
    var strengthClip: Double?

    var id: String { name }
    var clip: Double { strengthClip ?? strength }

    init(name: String, strength: Double = 1, strengthClip: Double? = 1) {
        self.name = name
        self.strength = strength
        self.strengthClip = strengthClip
    }

    init?(json: Any?) {
        guard let item = json as? [String: Any], let name = item["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        strength = StudioValue.double(item["strength"]) ?? 1
        strengthClip = StudioValue.double(item["strength_clip"])
    }

    var json: [String: Any] {
        var item: [String: Any] = ["name": name, "strength": strength]
        item["strength_clip"] = strengthClip ?? strength
        return item
    }

    static func list(_ raw: Any?) -> [StudioLora] {
        ((raw as? [Any]) ?? []).compactMap(StudioLora.init(json:))
    }
}

/// Настройки генерации — общий черновик аккаунта (`/api/images/settings`).
struct StudioDraft: Equatable {
    var prompt = ""
    var negative = ""
    var model = "anima_baseV10.safetensors"
    var sampler = "er_sde"
    var scheduler = "normal"
    var denoise: Double = 1
    var size = "1024x1024"
    var width = "1024"
    var height = "1024"
    var steps = 30
    var cfg: Double = 4
    var seed = "-1"
    var loras: [StudioLora] = []

    init() {}

    init(json: [String: Any]) {
        self.init()
        apply(json)
    }

    mutating func apply(_ values: [String: Any]) {
        if let text = values["prompt"] as? String { prompt = text }
        if let text = values["negative"] as? String { negative = text }
        if let text = values["model"] as? String, !text.isEmpty { model = text }
        if let text = values["sampler"] as? String, !text.isEmpty { sampler = text }
        if let text = values["scheduler"] as? String, !text.isEmpty { scheduler = text }
        if let number = StudioValue.double(values["denoise"]) { denoise = number }
        if let text = values["size"] as? String, !text.isEmpty { size = text }
        if let text = StudioValue.text(values["width"]) { width = text }
        if let text = StudioValue.text(values["height"]) { height = text }
        if let raw = values["steps"] { steps = StudioValue.double(raw).flatMap { Int(exactly: $0) } ?? 0 }
        if let number = StudioValue.double(values["cfg"]) { cfg = number }
        if let text = StudioValue.text(values["seed"]) { seed = text }
        if values.keys.contains("loras") { loras = StudioLora.list(values["loras"]) }
    }

    /// Ширина и высота, которые уйдут на сервер.
    var dimensions: (Int, Int) {
        if size == "custom" { return (Int(width) ?? 0, Int(height) ?? 0) }
        let parts = size.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return (0, 0) }
        return (width, height)
    }

    func isCompleteNumber(_ key: String) -> Bool {
        switch key {
        case "seed":
            return Int(seed).map { (-1...9_007_199_254_740_991).contains($0) } ?? false
        case "width", "height":
            let alignment = StudioModels.alignment(model)
            return Int(key == "width" ? width : height).map { (256...4096).contains($0) && $0 % alignment == 0 } ?? false
        default:
            return true
        }
    }

    /// Тело `POST /api/images` и параметров цикла.
    var parameters: [String: Any] {
        let (w, h) = dimensions
        return [
            "prompt": prompt, "negative": negative, "model": model, "sampler": sampler,
            "scheduler": scheduler, "denoise": denoise, "loras": loras.map(\.json),
            "width": w, "height": h, "steps": steps, "cfg": cfg, "seed": Int(seed) ?? -1,
        ]
    }

    /// Ошибка параметров словами сайта (`ImageStudio.tsx`, `localParameterError`).
    func problem(models: [String]?) -> String? {
        let (w, h) = dimensions
        let align = StudioModels.alignment(model)
        if ![w, h].allSatisfy({ $0 >= 256 && $0 <= 4096 && $0 % align == 0 }) {
            return "Размеры должны быть от 256 до 4096 px и кратны \(align)."
        }
        if !(1...80).contains(steps) { return "Шаги: целое число от 1 до 80." }
        if !(0...20).contains(cfg) { return "CFG должен быть от 0 до 20." }
        if !(0...1).contains(denoise) { return "Denoise должен быть от 0 до 1." }
        guard isCompleteNumber("seed") else {
            return "Seed: -1 или целое число до 9007199254740991."
        }
        if let models, !models.isEmpty, !models.contains(model) {
            return "Выбранный чекпоинт недоступен. Выбери установленную модель."
        }
        return nil
    }
}

/// Задание студии: арт, апскейл или правка.
struct StudioJob: Identifiable, Equatable {
    let id: String
    var prompt = ""
    var status = "queued"
    var width = 1024
    var height = 1024
    var steps: Int?
    var seed: Int?
    var created: Double = 0
    var favorite = false
    var model = ""
    var provider = ""
    var negative: String?
    var cfg: Double?
    var sampler: String?
    var scheduler: String?
    var denoise: Double?
    var loras: [StudioLora]?
    var error: String?
    var progress: Int?
    var images = 0
    var operation: String?
    var upscaleScale: Int?
    var imageSize: String?
    var sourceWidth: Int?
    var sourceHeight: Int?

    init(id: String) { self.id = id }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String else { return nil }
        self.id = id
        prompt = json["prompt"] as? String ?? ""
        status = json["status"] as? String ?? "queued"
        width = StudioValue.int(json["width"]) ?? 1024
        height = StudioValue.int(json["height"]) ?? 1024
        steps = StudioValue.int(json["steps"])
        seed = StudioValue.int(json["seed"])
        created = StudioValue.double(json["created"]) ?? 0
        favorite = (json["favorite"] as? Bool) == true
        model = json["model"] as? String ?? ""
        provider = json["provider"] as? String ?? ""
        negative = json["negative"] as? String
        cfg = StudioValue.double(json["cfg"])
        sampler = json["sampler"] as? String
        scheduler = json["scheduler"] as? String
        denoise = StudioValue.double(json["denoise"])
        loras = json["loras"] == nil ? nil : StudioLora.list(json["loras"])
        error = json["error"] as? String
        progress = StudioValue.int(json["progress"])
        images = (json["images"] as? [Any])?.count ?? 0
        operation = json["operation"] as? String
        upscaleScale = StudioValue.int(json["upscale_scale"])
        imageSize = json["image_size"] as? String
        sourceWidth = StudioValue.int(json["source_width"])
        sourceHeight = StudioValue.int(json["source_height"])
    }

    var isActive: Bool { ["queued", "preparing", "generating"].contains(status) }
    var isDone: Bool { status == "done" && images > 0 }
    var isCloud: Bool { provider == "aistudio" || model.hasPrefix("aistudio/") }

    /// Подпись хода работы, как в мобильной студии сайта.
    var statusText: String {
        if operation == "upscale", status == "generating" { return "Увеличиваю арт" }
        switch status {
        case "queued": return "В очереди"
        case "preparing": return "Подготовка"
        case "generating": return "Создаю арт"
        case "error": return "Ошибка"
        case "cancelled": return "Остановлено"
        default: return "Генерация"
        }
    }
}

/// Состояние ComfyUI и списки для выбора (`/api/images/config`).
struct StudioConfig: Equatable {
    var online = false
    var model = ""
    var models: [String] = []
    var samplers: [String] = []
    var schedulers: [String] = []

    init() {}

    init(json: [String: Any]) {
        online = (json["online"] as? Bool) == true
        model = json["model"] as? String ?? ""
        models = json["models"] as? [String] ?? []
        samplers = json["samplers"] as? [String] ?? []
        schedulers = json["schedulers"] as? [String] ?? []
    }
}

/// LoRA из ComfyUI (`/api/images/loras`) с карточкой из библиотеки.
struct LoraEntry: Identifiable, Equatable {
    let name: String
    var description = ""
    var triggers = ""
    var favorite = false

    var id: String { name }
    var title: String { StudioModels.loraName(name) }
}

/// Сохранённый набор LoRA (`/api/lora-library`).
struct LoraSet: Identifiable, Equatable {
    let id: String
    let name: String
    let architecture: String
    let loras: [StudioLora]
}

/// Готовые форматы мобильной студии.
struct StudioFormat: Identifiable {
    let value: String
    let name: String
    let width: Int
    let height: Int
    var id: String { value }

    static let all: [StudioFormat] = [
        StudioFormat(value: "1024x1024", name: "Квадрат", width: 1024, height: 1024),
        StudioFormat(value: "832x1216", name: "Портрет", width: 832, height: 1216),
        StudioFormat(value: "1216x832", name: "Альбом", width: 1216, height: 832),
        StudioFormat(value: "512x512", name: "Маленький", width: 512, height: 512),
        StudioFormat(value: "1248x1824", name: "Большой портрет", width: 1248, height: 1824),
    ]
}

/// Названия чекпоинтов и их движки — перенос `imageModels.tsx`.
enum StudioModels {
    private static func file(_ model: String) -> String {
        model.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)?.lowercased() ?? ""
    }

    static let sdxlNames: [String: String] = [
        "waiillustrioussdxl_v170.safetensors": "WAI Illustrious · v17.0",
        "prefectillustriousxl_v8.safetensors": "Prefect Illustrious XL · v8",
        "cyberrealisticpony_v180coreshift.safetensors": "CyberRealistic Pony · v18.0 CoreShift",
    ]

    static func isNoctQ(_ model: String) -> Bool { file(model) == "noctqa_v1_int8_convrot.safetensors" }
    static func isAnima29B(_ model: String) -> Bool { file(model) == "anima-2.9b-preview-v1.safetensors" }
    static func isAnima38B(_ model: String) -> Bool { file(model) == "anima-3.8b-v1.1.safetensors" }
    static func isMiaoMiao(_ model: String) -> Bool { file(model) == "miaomiaorealskin_cknepsve10.safetensors" }
    static func isSDXL(_ model: String) -> Bool { isMiaoMiao(model) || sdxlNames[file(model)] != nil }

    static func engine(_ model: String) -> String {
        isNoctQ(model) ? "noct-q" : isSDXL(model) ? "sdxl" : isAnima38B(model) ? "anima-38b" : isAnima29B(model) ? "anima-29b" : "anima"
    }

    static func alignment(_ model: String) -> Int { isNoctQ(model) ? 32 : 8 }

    static func name(_ model: String) -> String {
        if let sdxl = sdxlNames[file(model)] { return sdxl }
        if model == "MiaoMiao_Harem_Anima_v1.6.safetensors" { return "MiaoMiao Harem · Anima 1.6" }
        if isNoctQ(model) { return "Noct Q Anime · INT8" }
        if isMiaoMiao(model) { return "MiaoMiao RealSkin · EPS VE1.0" }
        if isAnima38B(model) { return "Anima 3.8B · v1.1" }
        if isAnima29B(model) { return "Anima 2.9B · Preview V1" }
        return model.replacingOccurrences(of: ".safetensors", with: "", options: [.caseInsensitive, .anchored, .backwards])
    }

    /// Группы для выбора чекпоинта, как `ImageModelOptions`.
    struct ModelGroup: Identifiable {
        let title: String
        let models: [String]
        var id: String { title }
    }

    static func groups(_ models: [String]) -> [ModelGroup] {
        [
            ModelGroup(title: "Anima", models: models.filter { !isNoctQ($0) && !isSDXL($0) }),
            ModelGroup(title: "SDXL · Illustrious / Pony", models: models.filter(isSDXL)),
            ModelGroup(title: "Noct Q · Qwen Image 2.1", models: models.filter(isNoctQ)),
        ].filter { !$0.models.isEmpty }
    }

    static func loraName(_ name: String) -> String {
        if name == "Amona_Jeane_Illustrious.safetensors" { return "Амона Джин · Illustrious" }
        if name == "Alya_Kujou_Official_Art_Anima.safetensors" { return "Аля Кудзё · официальный арт" }
        return name.replacingOccurrences(of: ".safetensors", with: "", options: [.caseInsensitive, .anchored, .backwards])
            .replacingOccurrences(of: "_", with: " ")
    }
}

/// Сервер присылает числа то строкой, то числом.
enum StudioValue {
    static func double(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            // `raw is Bool` истинно и для чисел 0 и 1 из JSONSerialization — так CLIP 0 терялся.
            // Настоящие true/false отличаем по типу CFBoolean.
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.doubleValue
        }
        if let text = raw as? String { return Double(text) }
        return nil
    }

    static func int(_ raw: Any?) -> Int? {
        double(raw).flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    static func text(_ raw: Any?) -> String? {
        if let text = raw as? String { return text }
        if let number = double(raw), number.isFinite {
            if let integer = Int(exactly: number) { return String(integer) }
            return String(number)
        }
        return nil
    }
}

/// Поле промпта студии: клавиша ввода подписана «Готово» и прячет клавиатуру.
enum StudioPromptInput {
    /// Новый текст отличается от прежнего ровно одним вставленным переводом строки —
    /// это нажатие клавиши ввода, а не вставка многострочного текста.
    static func isReturnPress(old: String, new: String) -> Bool {
        guard new.count == old.count + 1 else { return false }
        var index = new.startIndex
        var oldIndex = old.startIndex
        while oldIndex < old.endIndex, new[index] == old[oldIndex] {
            index = new.index(after: index)
            oldIndex = old.index(after: oldIndex)
        }
        guard new[index].isNewline else { return false }
        return new[new.index(after: index)...] == old[oldIndex...]
    }
}

/// Последние промпты студии — чипы над полем, пока идёт набор (16.11.2026). Хранятся только на телефоне.
enum StudioPromptHistory {
    static let key = "studio.recentPrompts"
    static let limit = 8

    /// Новый промпт — первым; повтор поднимается наверх, пустые не запоминаются.
    static func add(_ prompt: String, to list: [String]) -> [String] {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return list }
        return Array(([text] + list.filter { $0 != text }).prefix(limit))
    }

    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func save(_ list: [String]) { UserDefaults.standard.set(list, forKey: key) }
}

/// Пресеты «Быстро / Баланс / Качество» в настройках генерации (16.11.2026). Меняют только число шагов:
/// CFG, семплер и scheduler у каждого движка свои (профиль на сервере), их пресеты не трогают.
struct StudioPreset: Identifiable, Equatable {
    let id: String
    let title: String
    let steps: Int

    static func list(for model: String) -> [StudioPreset] {
        let sdxl = StudioModels.engine(model) == "sdxl"
        return [
            StudioPreset(id: "fast", title: "Быстро", steps: 20),
            StudioPreset(id: "balance", title: "Баланс", steps: sdxl ? 28 : 30),
            StudioPreset(id: "quality", title: "Качество", steps: 40),
        ]
    }

    /// Пресет, совпадающий с черновиком; `nil` — «Свои».
    static func match(_ draft: StudioDraft) -> StudioPreset? {
        list(for: draft.model).first { $0.steps == draft.steps }
    }
}

extension StudioDraft {
    mutating func reuse(_ job: StudioJob, keepSeed: Bool) {
        prompt = job.prompt
        guard !job.isCloud else { return }
        if !job.model.isEmpty { model = job.model }
        size = "custom"
        width = String(job.sourceWidth ?? job.width)
        height = String(job.sourceHeight ?? job.height)
        steps = job.steps ?? steps
        cfg = job.cfg ?? cfg
        if let value = job.sampler, !value.isEmpty { sampler = value }
        negative = job.negative ?? negative
        if let value = job.scheduler, !value.isEmpty { scheduler = value }
        denoise = job.denoise ?? 1
        let anima = StudioModels.engine(model) == "anima" && model != "MiaoMiao_Harem_Anima_v1.6.safetensors"
        loras = job.loras ?? (anima ? [StudioLora(name: "silvana-style-AB10-01.safetensors")] : [])
        seed = keepSeed ? String(job.seed ?? -1) : "-1"
    }
}

/// Вся история (`StudioHistory.tsx`), отдельно от недавних артов в очереди.
struct StudioHistoryFilter: Equatable {
    static let limit = 40
    var query = ""
    var favorites = false
    var model = ""
    var kind = "all"
    var days = 0
    var oldest = false
    var page = 0

    func parameters(now: Date = Date(), calendar: Calendar = .current) -> [String: Any] {
        var result: [String: Any] = ["q": query.trimmingCharacters(in: .whitespacesAndNewlines), "favorite": favorites,
                                     "model": model, "kind": kind, "order": oldest ? "oldest" : "newest",
                                     "offset": page * Self.limit, "limit": Self.limit]
        if days > 0, let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) {
            result["after"] = start.timeIntervalSince1970
        }
        return result
    }
}

struct StudioHistoryPage {
    let jobs: [StudioJob]
    let total: Int
    let models: [String]
    var lastPage: Int { max(0, total - 1) / StudioHistoryFilter.limit }

    init(json: [String: Any]) {
        jobs = (json["jobs"] as? [[String: Any]] ?? []).compactMap(StudioJob.init(json:))
        total = StudioValue.int(json["total"]) ?? jobs.count
        models = (json["models"] as? [String]) ?? []
    }

    init(preview: [StudioJob], filter: StudioHistoryFilter) {
        let after = filter.parameters()["after"] as? Double ?? 0
        let matches = preview.filter { job in
            (!filter.favorites || job.favorite) && (filter.model.isEmpty || filter.model == job.model)
                && (filter.query.isEmpty || job.prompt.localizedCaseInsensitiveContains(filter.query))
                && (filter.kind == "all" || (filter.kind == "upscale") == (job.operation == "upscale"))
                && job.created >= after
        }
        jobs = filter.oldest ? Array(matches.reversed()) : matches
        total = jobs.count
        models = Array(Set(preview.map(\.model))).sorted()
    }
}
