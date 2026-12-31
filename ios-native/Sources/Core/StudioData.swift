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

/// Референс FLUX 3 Klein: загруженный файл или арт студии (`StudioReference` сайта).
struct StudioReference: Equatable {
    let id: String
    let source: String
    let jobID: String?
    let width: Int
    let height: Int

    init?(json: Any) {
        guard let item = json as? [String: Any], let id = item["id"] as? String, let source = item["source"] as? String else { return nil }
        self.id = id
        self.source = source
        jobID = item["job_id"] as? String
        width = StudioValue.int(item["width"]) ?? 0
        height = StudioValue.int(item["height"]) ?? 0
    }

    /// Арт студии: файл уже на сервере, загружать нечего.
    init(art job: StudioJob) {
        id = "job:" + job.id
        source = "job"
        jobID = job.id
        width = job.width
        height = job.height
    }

    var json: [String: Any] {
        var item: [String: Any] = ["id": id, "source": source, "width": width, "height": height]
        if let jobID { item["job_id"] = jobID }
        return item
    }

    static func list(_ raw: Any?) -> [StudioReference] { ((raw as? [Any]) ?? []).compactMap(StudioReference.init(json:)) }
}

/// Рамка FLUX 3 Klein в долях кадра (`StudioBBox` сайта).
struct StudioBox: Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var type = "obj"
    var text = ""
    var desc = ""

    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    init?(json: Any) {
        guard let item = json as? [String: Any], let x = StudioValue.double(item["x"]), let y = StudioValue.double(item["y"]),
              let w = StudioValue.double(item["w"]), let h = StudioValue.double(item["h"]) else { return nil }
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        type = item["type"] as? String ?? "obj"
        text = item["text"] as? String ?? ""
        desc = item["desc"] as? String ?? ""
    }

    var json: [String: Any] { ["x": x, "y": y, "w": w, "h": h, "type": type, "text": text, "desc": desc] }

    static func list(_ raw: Any?) -> [StudioBox] { ((raw as? [Any]) ?? []).compactMap(StudioBox.init(json:)) }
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
    // Только у FLUX 3 Klein.
    var upsample = false
    var references: [StudioReference] = []
    var boxes: [StudioBox] = []
    /// «Быстрый режим» — только у Anima (`StudioModels.hasFastMode`).
    var fast = false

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
        if let on = values["upsample_prompt"] as? Bool { upsample = on }
        if values.keys.contains("references") { references = StudioReference.list(values["references"]) }
        if values.keys.contains("bboxes") { boxes = StudioBox.list(values["bboxes"]) }
        if let on = values["fast_mode"] as? Bool { fast = on }
    }

    /// Ширина и высота, которые уйдут на сервер.
    var dimensions: (Int, Int) {
        if size == "ref" { return references.first.map { StudioModels.referenceSize($0.width, $0.height) } ?? (0, 0) }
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
        var result: [String: Any] = [
            "prompt": prompt, "negative": negative, "model": model, "sampler": sampler,
            "scheduler": scheduler, "denoise": denoise, "loras": loras.map(\.json),
            "width": w, "height": h, "steps": steps, "cfg": cfg, "seed": Int(seed) ?? -1,
        ]
        if StudioModels.isKlein(model) {
            result["size"] = size
            result["upsample_prompt"] = upsample
            result["references"] = references.map(\.json)
            result["bboxes"] = boxes.map(\.json)
        }
        if StudioModels.hasFastMode(model) { result["fast_mode"] = fast }
        return result
    }

    /// Ошибка параметров словами сайта (`ImageStudio.tsx`, `localParameterError`).
    func problem(models: [String]?) -> String? {
        let (w, h) = dimensions
        let align = StudioModels.alignment(model)
        if size == "ref", StudioModels.isKlein(model), references.isEmpty {
            return "Для формата «По референсу» добавьте хотя бы один референс."
        }
        // Другим движкам сервер размер «По референсу» не принимает.
        if (size == "ref" && !StudioModels.isKlein(model)) || ![w, h].allSatisfy({ $0 >= 256 && $0 <= 4096 && $0 % align == 0 }) {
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
    var upscaleModel: String?
    /// Арт, из которого сделан апскейл.
    var sourceID: String?
    var sourceWidth: Int?
    var sourceHeight: Int?
    var size: String?
    var upsample: Bool?
    var references: [StudioReference] = []
    var boxes: [StudioBox] = []
    var fast = false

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
        upscaleModel = json["upscale_model"] as? String
        sourceID = json["source_id"] as? String
        imageSize = json["image_size"] as? String
        sourceWidth = StudioValue.int(json["source_width"])
        sourceHeight = StudioValue.int(json["source_height"])
        size = json["size"] as? String
        upsample = json["upsample_prompt"] as? Bool
        references = StudioReference.list(json["references"])
        boxes = StudioBox.list(json["bboxes"])
        fast = json["fast_mode"] as? Bool ?? false
    }

    var isActive: Bool { ["queued", "preparing", "generating"].contains(status) }
    var isDone: Bool { status == "done" && images > 0 }
    var isCloud: Bool { provider == "aistudio" || provider == "openai" || model.hasPrefix("aistudio/") }
}

/// Состояние ComfyUI и списки для выбора (`/api/images/config`).
struct StudioConfig: Equatable {
    var online = false
    var model = ""
    var models: [String] = []
    var samplers: [String] = []
    var schedulers: [String] = []
    /// Prompt Upsampler FLUX 3 Klein установлен в ComfyUI.
    var upsampler = false

    init() {}

    init(json: [String: Any]) {
        online = (json["online"] as? Bool) == true
        model = json["model"] as? String ?? ""
        models = json["models"] as? [String] ?? []
        samplers = json["samplers"] as? [String] ?? []
        schedulers = json["schedulers"] as? [String] ?? []
        upsampler = (json["flux3_upsampler"] as? Bool) == true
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

    init(id: String, name: String, architecture: String, loras: [StudioLora]) {
        self.id = id
        self.name = name
        self.architecture = architecture
        self.loras = loras
    }

    init?(json: Any?) {
        guard let item = json as? [String: Any], let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
        self.init(id: id, name: name, architecture: item["architecture"] as? String ?? "", loras: StudioLora.list(item["loras"]))
    }
}

extension LoraEntry {
    init(note: LoraNote) {
        self.init(name: note.name, description: note.description, triggers: note.triggers, favorite: note.favorite)
    }
}

/// Карточка LoRA в библиотеке. Сервер заменяет её целиком, поэтому превью (`data:`-строка) отправляется вместе
/// с любой правкой: иначе звезда с телефона стирала бы картинку.
struct LoraNote: Equatable {
    let name: String
    var description = ""
    var triggers = ""
    var favorite = false
    var preview = ""

    init(name: String, description: String = "", triggers: String = "") {
        self.name = name
        self.description = description
        self.triggers = triggers
    }

    init?(json: Any?) {
        guard let item = json as? [String: Any], let name = item["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        description = item["description"] as? String ?? ""
        triggers = item["triggers"] as? String ?? ""
        favorite = (item["favorite"] as? Bool) == true
        preview = item["preview"] as? String ?? ""
    }

    var json: [String: Any] {
        ["name": name, "description": description, "triggers": triggers, "favorite": favorite, "preview": preview]
    }
}

/// Сохранённый пресет настроек (`/api/images/recipes`).
struct StudioRecipe: Identifiable, Equatable {
    let id: String
    let name: String
    let version: Int
    let draft: StudioDraft

    init?(json: Any?) {
        guard let item = json as? [String: Any], let id = item["id"] as? String, let name = item["name"] as? String,
              let values = item["values"] as? [String: Any] else { return nil }
        self.id = id
        self.name = name
        version = StudioValue.int(item["version"]) ?? 1
        draft = StudioDraft(json: values)
    }
}

/// Итог импорта настроек из файла арта.
struct StudioImportNotice: Equatable {
    let text: String
    var name = ""
    var warnings: [String] = []
    var failed = false
}

/// Сохранение или отправка нескольких артов: сколько уже готово.
struct StudioExport: Equatable {
    let title: String
    let total: Int
    var done = 0

    var text: String { "\(title) \(min(done + 1, total)) из \(total)" }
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

    static let animaTurboNames: [String: String] = [
        "anima-turbo-v1.2b.safetensors": "Anima Turbo · v1.2b",
        "anima-turbo-v1.2.safetensors": "Anima Turbo · v1.2",
        "anima-turbo-v1.1.safetensors": "Anima Turbo · v1.1",
        "anima-turbo-v1.0.safetensors": "Anima Turbo · v1.0",
    ]

    static let kleinNames: [String: String] = [
        "flux3-image-klein-bf16.safetensors": "FLUX 3 Klein · BF16",
        "flux3-image-klein-int8-convrot.safetensors": "FLUX 3 Klein · INT8",
        "flux3-image-klein-nvfp4.safetensors": "FLUX 3 Klein · NVFP4",
        "flux3-image-klein-base-bf16.safetensors": "FLUX 3 Klein Base · BF16",
        "flux3-image-klein-base-int8-convrot.safetensors": "FLUX 3 Klein Base · INT8",
        "flux3-image-klein-base-nvfp4.safetensors": "FLUX 3 Klein Base · NVFP4",
    ]

    static func isKlein(_ model: String) -> Bool {
        let name = file(model)
        return name.contains("flux3-image-klein") || name.contains("flux3_image_klein")
    }
    static func isKleinBase(_ model: String) -> Bool {
        let name = file(model)
        return isKlein(model) && (name.contains("-base") || name.contains("_base"))
    }

    /// Размер арта «По референсу»: пропорции референса, около мегапикселя, кратно 16 (`flux3RefDimensions`).
    static func referenceSize(_ width: Int, _ height: Int) -> (Int, Int) {
        guard width > 0, height > 0 else { return (1024, 1024) }
        let scale = (1024.0 * 1024.0 / (Double(width) * Double(height))).squareRoot()
        func align(_ value: Double) -> Int { max(256, min(4096, Int((value / 16).rounded()) * 16)) }
        return (align(Double(width) * scale), align(Double(height) * scale))
    }

    static func isNoctQ(_ model: String) -> Bool { file(model) == "noctqa_v1_int8_convrot.safetensors" }
    static func isAnima29B(_ model: String) -> Bool { file(model) == "anima-2.9b-preview-v1.safetensors" }
    static func isAnima38B(_ model: String) -> Bool { file(model) == "anima-3.8b-v1.1.safetensors" }
    static func isAnimaTurbo(_ model: String) -> Bool {
        let name = file(model)
        return name.contains("anima-turbo") || name.contains("anima_turbo")
    }
    static func isMiaoMiao(_ model: String) -> Bool { file(model) == "miaomiaorealskin_cknepsve10.safetensors" }
    static func isSDXL(_ model: String) -> Bool { isMiaoMiao(model) || sdxlNames[file(model)] != nil }

    static func engine(_ model: String) -> String {
        isNoctQ(model) ? "noct-q" : isSDXL(model) ? "sdxl" : isKleinBase(model) ? "flux3-klein-base" : isKlein(model) ? "flux3-klein" : isAnima38B(model) ? "anima-38b" : isAnima29B(model) ? "anima-29b" : isAnimaTurbo(model) ? "anima-turbo" : "anima"
    }

    /// «Быстрый режим» пропускает шаги, которые мало меняют арт (`supportsFastMode`): у Turbo шагов и так мало.
    static func hasFastMode(_ model: String) -> Bool { engine(model) == "anima" }

    static func alignment(_ model: String) -> Int { isNoctQ(model) ? 32 : isKlein(model) ? 16 : 8 }

    static func name(_ model: String) -> String {
        if let klein = kleinNames[file(model)] { return klein }
        if let turbo = animaTurboNames[file(model)] { return turbo }
        if let sdxl = sdxlNames[file(model)] { return sdxl }
        if model == "MiaoMiao_Harem_Anima_v1.6.safetensors" { return "MiaoMiao Harem · Anima 1.6" }
        if model == "LVWesternMixWC_Anima_v1.0.safetensors" { return "LVWesternMix WC · Anima 1.0" }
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
            ModelGroup(title: "FLUX 3 · Image Klein", models: models.filter(isKlein)),
            ModelGroup(title: "Anima", models: models.filter { !isNoctQ($0) && !isSDXL($0) && !isKlein($0) }),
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

enum StudioText {
    /// Предел длины как у полей сайта (`maxLength`) — в UTF-16; буква или эмодзи не режется пополам.
    static func clip(_ text: String, _ limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var result = ""
        var used = 0
        for character in text {
            used += character.utf16.count
            if used > limit { break }
            result.append(character)
        }
        return result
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
        // «Баланс» — норма движка; ускоренным моделям обычные 20–40 шагов только вредят.
        let steps: (Int, Int, Int)
        switch StudioModels.engine(model) {
        case "anima-turbo": steps = (6, 8, 12)
        case "flux3-klein": steps = (8, 16, 24)
        case "flux3-klein-base": steps = (30, 50, 70)
        case "sdxl": steps = (20, 28, 40)
        default: steps = (20, 30, 40)
        }
        return [
            StudioPreset(id: "fast", title: "Быстро", steps: steps.0),
            StudioPreset(id: "balance", title: "Баланс", steps: steps.1),
            StudioPreset(id: "quality", title: "Качество", steps: steps.2),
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
        let klein = StudioModels.isKlein(model)
        size = klein && job.size == "ref" && !job.references.isEmpty ? "ref" : "custom"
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
        if klein {
            upsample = job.upsample ?? false
            references = job.references
            boxes = job.boxes
        }
        if StudioModels.hasFastMode(model) { fast = job.fast }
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
    var from: Date?
    var to: Date?
    var oldest = false
    var page = 0

    /// `days` у пункта «Выбрать даты».
    static let customDays = -1
    var isCustom: Bool { days == Self.customDays }

    /// Смена периода. Свои даты начинаются с прежнего периода (или последних 30 дней), а не с пустых полей:
    /// у системного выбора даты пустого значения нет.
    mutating func pick(days value: Int, now: Date = Date(), calendar: Calendar = .current) {
        if value == Self.customDays, !isCustom {
            let today = calendar.startOfDay(for: now)
            from = calendar.date(byAdding: .day, value: 1 - (days > 0 ? days : 30), to: today)
            to = today
        } else if value != Self.customDays {
            from = nil
            to = nil
        }
        days = value
        page = 0
    }

    func invalidDates(calendar: Calendar = .current) -> Bool {
        guard isCustom, let from, let to else { return false }
        return calendar.startOfDay(for: from) > calendar.startOfDay(for: to)
    }

    /// Начало и конец периода; конец не входит: день «По» показывается целиком.
    func bounds(now: Date = Date(), calendar: Calendar = .current) -> (after: Double?, before: Double?) {
        if isCustom {
            let end = to.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
            return (from.map { calendar.startOfDay(for: $0).timeIntervalSince1970 }, end?.timeIntervalSince1970)
        }
        guard days > 0 else { return (nil, nil) }
        return (calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now))?.timeIntervalSince1970, nil)
    }

    func parameters(now: Date = Date(), calendar: Calendar = .current) -> [String: Any] {
        var result: [String: Any] = ["q": query.trimmingCharacters(in: .whitespacesAndNewlines), "favorite": favorites,
                                     "model": model, "kind": kind, "order": oldest ? "oldest" : "newest",
                                     "offset": page * Self.limit, "limit": Self.limit]
        let (after, before) = bounds(now: now, calendar: calendar)
        if let after { result["after"] = after }
        if let before { result["before"] = before }
        return result
    }
}

struct StudioHistoryPage {
    private(set) var jobs: [StudioJob]
    let total: Int
    let models: [String]
    var lastPage: Int { max(0, total - 1) / StudioHistoryFilter.limit }

    /// Удалённые уходят сразу, не дожидаясь новой выдачи.
    mutating func drop(_ ids: Set<String>) { jobs.removeAll { ids.contains($0.id) } }

    init(json: [String: Any]) {
        jobs = (json["jobs"] as? [[String: Any]] ?? []).compactMap(StudioJob.init(json:))
        total = StudioValue.int(json["total"]) ?? jobs.count
        models = (json["models"] as? [String]) ?? []
    }

    init(preview: [StudioJob], filter: StudioHistoryFilter) {
        let (after, before) = filter.bounds()
        let matches = preview.filter { job in
            (!filter.favorites || job.favorite) && (filter.model.isEmpty || filter.model == job.model)
                && (filter.query.isEmpty || job.prompt.localizedCaseInsensitiveContains(filter.query))
                && (filter.kind == "all" || (filter.kind == "upscale") == (job.operation == "upscale"))
                && job.created >= (after ?? 0) && job.created < (before ?? .infinity)
        }
        jobs = filter.oldest ? Array(matches.reversed()) : matches
        total = jobs.count
        models = Array(Set(preview.map(\.model))).sorted()
    }
}
