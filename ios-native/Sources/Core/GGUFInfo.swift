import Foundation

/// Сведения из заголовка файла GGUF — без загрузки модели: шаблон чата, обучающий контекст,
/// архитектура, устройство памяти. Файл отображается в память, читаются только нужные ключи.
struct GGUFInfo: Equatable, Sendable {
    var architecture: String?
    var chatTemplate: String?
    /// Обучающий контекст (`<arch>.context_length`).
    var trainContext: Int?
    /// Устройство внимания — для оценки памяти под контекст (кэш ключей и значений).
    var layers: Int?
    var heads: Int?
    /// Головы ключей/значений: одно число на все слои или по слою.
    var kvHeads: [Int] = []
    var keyLength: Int?
    var valueLength: Int?
    /// Длины ключа и значения у слоёв со скользящим окном (Gemma 4), если они другие.
    var windowKeyLength: Int?
    var windowValueLength: Int?
    var embedding: Int?
    /// Скользящее окно внимания и какие слои им пользуются (`true` — окно).
    var slidingWindow: Int?
    var slidingPattern: [Bool] = []
    /// Последние слои без своего кэша: они читают кэш слоёв выше (Gemma 4).
    var sharedLayers: Int?
    /// Рекуррентные слои (`true`) — кэша внимания у них нет (Qwen 3.5 и похожие).
    var recurrentLayers: [Bool] = []
    /// Каждый какой слой — с обычным вниманием, остальные рекуррентные.
    var fullAttentionInterval: Int?
    /// Размер рекуррентной памяти: от контекста не зависит.
    var stateConv: Int?
    var stateInner: Int?
    var stateSize: Int?
    var stateGroups: Int?
    /// Слои MTP (multi-token prediction, `<arch>.nextn_predict_layers`): голова, которая
    /// угадывает следующие токены наперёд — llama.cpp проверяет их пачкой, ответ идёт быстрее.
    var mtpLayers: Int?
    /// Место в файле таблицы, которую движок читает с диска по строкам (`per_layer_token_embd` у Gemma 4):
    /// в памяти её держать не нужно.
    var lazyTable: Range<Int>?

    var hasMTP: Bool { (mtpLayers ?? 0) > 0 }

    var thinking: PhoneThinking { PhoneThinking.kind(template: chatTemplate) }

    /// Сколько байт файла не попадает в память.
    var lazyBytes: Int64 { Int64(lazyTable?.count ?? 0) }

    /// Сколько байт займёт кэш ключей и значений при таком контексте (`cache` — чем сжат). Считается так же,
    /// как его создаёт llama.cpp: слои со скользящим окном — только на ширину окна, рекуррентные слои и слои
    /// с чужим кэшем — ничего. `nil` — в заголовке не хватает сведений.
    func kvBytes(context: Int, cache: PhoneCacheTypes = .q8) -> Int64? {
        guard let layers, layers > 0, isPlausible else { return nil }
        var headDim = keyLength
        if headDim == nil, let embedding, let heads, heads > 0 { headDim = embedding / heads }
        guard let key = headDim, key > 0 else { return nil }
        let value = valueLength ?? key
        // Слои головы MTP в кэш модели не входят.
        let trunk = max(1, layers - (mtpLayers ?? 0))
        let own = max(1, trunk - (sharedLayers ?? 0))
        let full = Self.padded(context)
        var total: Int64 = 0
        for layer in 0..<min(trunk, own) where !isRecurrent(layer) {
            let count: Int
            if kvHeads.count >= trunk { count = kvHeads[layer] }
            else if let first = kvHeads.first { count = first }
            else if let heads { count = heads }
            else { return nil }
            var tokens = full
            var keyDim = key, valueDim = value
            if let window = slidingWindow, window > 0, isSliding(layer) {
                tokens = min(full, Self.padded(min(full, window + Self.batch)))
                keyDim = windowKeyLength ?? key
                valueDim = windowValueLength ?? value
            }
            // Больше 10 ТБ на слой — такого кэша не бывает, а дальше переполнилось бы само число.
            guard Double(count) * Double(tokens) * Double(keyDim + valueDim) < 1e13 else { return nil }
            let cells = Int64(count) * Int64(tokens)
            total += cells * Int64(keyDim) * cache.keys.sixteenths / 16
            total += cells * Int64(valueDim) * cache.values.sixteenths / 16
        }
        return total + stateBytes(trunk)
    }

    /// Числа заголовка похожи на настоящие. У испорченного файла в них что угодно, и расчёт уронил бы приложение.
    private var isPlausible: Bool {
        func fits(_ value: Int?, _ limit: Int) -> Bool { value.map { (0...limit).contains($0) } ?? true }
        let sizes = [heads, keyLength, valueLength, windowKeyLength, windowValueLength, embedding, slidingWindow, fullAttentionInterval,
                     stateInner, stateSize]
        return [layers, sharedLayers, mtpLayers].allSatisfy { fits($0, 4096) } && sizes.allSatisfy { fits($0, 1 << 24) }
            && fits(stateConv, 64) && fits(stateGroups, 1024) && kvHeads.allSatisfy { fits($0, 1 << 16) }
    }

    /// Рекуррентная память: числа по 4 байта, от контекста не зависит.
    private func stateBytes(_ trunk: Int) -> Int64 {
        guard let inner = stateInner, let size = stateSize else { return 0 }
        let recurrent = (0..<trunk).filter { isRecurrent($0) }.count
        let conv = max(0, (stateConv ?? 1) - 1) * (inner + 2 * (stateGroups ?? 0) * size)
        return Int64(recurrent) * Int64(conv + size * inner) * 4
    }

    /// Сколько токенов движок читает за раз (`n_ubatch` в `LlamaRunner`).
    static let batch = 512

    /// llama.cpp округляет число ячеек кэша до 256.
    private static func padded(_ tokens: Int) -> Int { (tokens + 255) / 256 * 256 }

    private func isSliding(_ layer: Int) -> Bool {
        if slidingPattern.count > layer { return slidingPattern[layer] }
        // Gemma 3: пять слоёв с окном, шестой — полный.
        if architecture == "gemma3" { return (layer + 1) % 6 != 0 }
        return false
    }

    private func isRecurrent(_ layer: Int) -> Bool {
        if recurrentLayers.count > layer { return recurrentLayers[layer] }
        if let interval = fullAttentionInterval, interval > 0, stateInner != nil { return (layer + 1) % interval != 0 }
        return false
    }

    static func read(url: URL) -> GGUFInfo? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return parse(data)
    }

    private static let wanted = [".block_count", ".attention.head_count", ".attention.head_count_kv", ".attention.key_length",
                                 ".attention.value_length", ".attention.key_length_swa", ".attention.value_length_swa",
                                 ".embedding_length", ".attention.sliding_window", ".attention.sliding_window_pattern",
                                 ".attention.shared_kv_layers", ".attention.recurrent_layers", ".full_attention_interval",
                                 ".ssm.conv_kernel", ".ssm.inner_size", ".ssm.state_size", ".ssm.group_count",
                                 ".nextn_predict_layers", "general.alignment"]

    static func parse(_ data: Data) -> GGUFInfo? {
        var reader = Reader(data: data)
        guard reader.bytes(4) == Data("GGUF".utf8),
              let version = reader.u32(), version >= 2,
              let tensors = reader.u64(), let count = reader.u64() else { return nil }
        var info = GGUFInfo()
        var contexts: [String: Int] = [:]
        var numbers: [String: Int] = [:]
        var lists: [String: [Int]] = [:]
        var flags: [String: [Bool]] = [:]
        for _ in 0..<min(count, 100_000) {
            guard let key = reader.string(), let type = reader.u32() else { return nil }
            let known = wanted.contains { key.hasSuffix($0) }
            switch key {
            case "general.architecture":
                guard type == 8, let value = reader.string() else { return nil }
                info.architecture = value
            case "tokenizer.chat_template":
                guard type == 8, let value = reader.string() else { return nil }
                info.chatTemplate = value
            case _ where key.hasSuffix(".context_length") && [4, 5, 10, 11].contains(type):
                guard let value = reader.integer(type: type) else { return nil }
                contexts[key] = value
            case _ where known && [4, 5, 10, 11].contains(type):
                guard let value = reader.integer(type: type) else { return nil }
                numbers[key] = value
            case _ where known && type == 9:
                guard let element = reader.u32(), let count = reader.u64(), count < 10_000 else { return nil }
                if element == 7 {
                    var values: [Bool] = []
                    for _ in 0..<count {
                        guard let byte = reader.bytes(1) else { return nil }
                        values.append(byte.first != 0)
                    }
                    flags[key] = values
                } else if [4, 5, 10, 11].contains(element) {
                    var values: [Int] = []
                    for _ in 0..<count {
                        guard let value = reader.integer(type: element) else { return nil }
                        values.append(value)
                    }
                    lists[key] = values
                } else {
                    guard let size = Reader.size(element), reader.bytes(Int(count) * size) != nil else { return nil }
                }
            default:
                guard reader.skip(type: type) else { return nil }
            }
        }
        if let arch = info.architecture { info.trainContext = contexts[arch + ".context_length"] }
        if info.trainContext == nil { info.trainContext = contexts.values.first }
        let prefix = (info.architecture ?? "") + "."
        func number(_ suffix: String) -> Int? {
            numbers[prefix + suffix] ?? numbers.first { $0.key.hasSuffix("." + suffix) }?.value
        }
        info.layers = number("block_count")
        info.heads = number("attention.head_count")
        info.keyLength = number("attention.key_length")
        info.valueLength = number("attention.value_length")
        info.windowKeyLength = number("attention.key_length_swa")
        info.windowValueLength = number("attention.value_length_swa")
        info.embedding = number("embedding_length")
        info.slidingWindow = number("attention.sliding_window")
        info.sharedLayers = number("attention.shared_kv_layers")
        info.fullAttentionInterval = number("full_attention_interval")
        info.stateConv = number("ssm.conv_kernel")
        info.stateInner = number("ssm.inner_size")
        info.stateSize = number("ssm.state_size")
        info.stateGroups = number("ssm.group_count")
        info.mtpLayers = number("nextn_predict_layers")
        if let list = lists[prefix + "attention.head_count_kv"] {
            info.kvHeads = list
        } else if let single = number("attention.head_count_kv") {
            info.kvHeads = [single]
        }
        info.slidingPattern = flags[prefix + "attention.sliding_window_pattern"] ?? []
        info.recurrentLayers = flags[prefix + "attention.recurrent_layers"] ?? []
        // Только у Gemma 4 движок умеет читать таблицу по строкам (`TENSOR_READ_LAZY`).
        if info.architecture == "gemma4" {
            info.lazyTable = reader.tensorRange("per_layer_token_embd.weight", count: tensors,
                                                alignment: min(1 << 20, max(1, numbers["general.alignment"] ?? 32)), end: data.count)
        }
        return info
    }

    private struct Reader {
        let data: Data
        var offset: Int

        init(data: Data) {
            self.data = data
            offset = data.startIndex
        }

        mutating func bytes(_ count: Int) -> Data? {
            guard count >= 0, count <= data.endIndex - offset else { return nil }
            defer { offset += count }
            return data[offset..<offset + count]
        }

        mutating func u32() -> UInt32? {
            guard let raw = bytes(4) else { return nil }
            return raw.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func u64() -> UInt64? {
            guard let raw = bytes(8) else { return nil }
            return raw.reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }

        mutating func string() -> String? {
            guard let length = u64(), length < 64_000_000, let raw = bytes(Int(length)) else { return nil }
            return String(decoding: raw, as: UTF8.self)
        }

        /// Где в файле лежит тензор `name`: список тензоров идёт сразу за ключами, размер — до начала следующего.
        mutating func tensorRange(_ name: String, count: UInt64, alignment: Int, end: Int) -> Range<Int>? {
            guard count > 0, count < 100_000 else { return nil }
            var offsets: [Int] = []
            var found: Int?
            for _ in 0..<count {
                guard let title = string(), let dims = u32(), dims <= 8, bytes(Int(dims) * 8) != nil,
                      u32() != nil, let place = u64(), place < UInt64(Int.max / 2) else { return nil }
                offsets.append(Int(place))
                if title == name { found = Int(place) }
            }
            guard let found else { return nil }
            let head = offset - data.startIndex
            let start = (head + alignment - 1) / alignment * alignment
            let next = offsets.filter { $0 > found }.min().map { start + $0 } ?? end
            let from = start + found
            return from < next ? from..<next : nil
        }

        /// Размер значения скалярного типа GGUF.
        static func size(_ type: UInt32) -> Int? {
            switch type {
            case 0, 1, 7: return 1      // u8, i8, bool
            case 2, 3: return 2         // u16, i16
            case 4, 5, 6: return 4      // u32, i32, f32
            case 10, 11, 12: return 8   // u64, i64, f64
            default: return nil
            }
        }

        mutating func integer(type: UInt32) -> Int? {
            switch type {
            case 4: return u32().map { Int($0) }
            case 5: return u32().map { Int(Int32(bitPattern: $0)) }
            case 10: return u64().map { Int(clamping: $0) }
            case 11: return u64().map { Int(Int64(bitPattern: $0)) }
            default: return nil
            }
        }

        mutating func skip(type: UInt32) -> Bool {
            if type == 8 {
                guard let length = u64(), length < 64_000_000 else { return false }
                return bytes(Int(length)) != nil
            }
            if type == 9 {
                guard let element = u32(), let count = u64(), count < 50_000_000 else { return false }
                if element == 8 {
                    for _ in 0..<count {
                        guard let length = u64(), length < 64_000_000, bytes(Int(length)) != nil else { return false }
                    }
                    return true
                }
                guard let size = Self.size(element) else { return false }
                return bytes(Int(count) * size) != nil
            }
            guard let size = Self.size(type) else { return false }
            return bytes(size) != nil
        }
    }
}

/// Как модель рассуждает — по её шаблону чата.
enum PhoneThinking: Equatable, Sendable {
    /// Не рассуждает.
    case none
    /// Gemma 4: рассуждения включает метка `<|think|>` в начале системной реплики.
    case gemma4
    /// Qwen3 и похожие: шаблон знает `enable_thinking`; выключение — пустой блок `<think></think>`.
    case switchable
    /// Рассуждает всегда (DeepSeek-R1, Qwen3 Thinking): выключить нельзя.
    case always

    var canToggle: Bool { self == .gemma4 || self == .switchable }

    static func kind(template: String?) -> PhoneThinking {
        guard let template else { return .none }
        if template.contains("<|think|>") { return .gemma4 }
        if template.contains("enable_thinking") { return .switchable }
        if template.contains("<think>") { return .always }
        return .none
    }
}
