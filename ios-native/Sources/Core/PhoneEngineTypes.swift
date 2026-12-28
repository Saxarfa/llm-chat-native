import CryptoKit
import Foundation

// Типы движка моделей телефона: без интерфейса и сети, поэтому их собирают и тесты движка на Mac
// (`LLMChatEngineTests` в `project.yml`).

/// Ошибка движка на телефоне — текст сразу для пользователя.
struct PhoneEngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Загрузку модели отменили: сообщение об ошибке не нужно.
struct PhoneLoadCancelled: Error {}

/// В каталоге состояния движка регистр имени файла может не различаться.
/// Простые имена старого кеша оставляем. «pictures.kv» занят ответом с картинкой.
enum PhoneStateFiles {
    static func name(_ session: String) -> String {
        if !session.isEmpty, session != "pictures", session.utf8.count <= 200,
           session.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_") }) {
            return session
        }
        return "~" + SHA256.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Сводка одного ответа.
struct PhoneRunStats: Equatable, Sendable {
    var promptTokens = 0
    var tokens = 0
    var seconds: Double = 0
    var stoppedByLimit = false
    /// Остановили раньше конца.
    var cancelled = false
    /// Сколько токенов головы MTP модель приняла (0 — MTP не работал).
    var draftedAccepted = 0
    /// Сколько первых токенов переписки модель не читала: они остались в памяти с прошлого ответа.
    var reusedTokens = 0
    /// Сколько контекста занято после ответа.
    var used = 0
    /// Сколько секунд модель читала вопрос.
    var readSeconds: Double = 0

    var tokensPerSecond: Double { seconds > 0 ? Double(tokens) / seconds : 0 }

    /// Ответ из нескольких шагов (между ними — инструменты): токены и время вместе, остальное — от последнего.
    func adding(_ next: PhoneRunStats) -> PhoneRunStats {
        var sum = next
        sum.promptTokens = promptTokens
        sum.reusedTokens = reusedTokens
        sum.tokens += tokens
        sum.seconds += seconds
        sum.readSeconds += readSeconds
        sum.draftedAccepted += draftedAccepted
        return sum
    }
}

/// Типы ключей и значений в кэше контекста.
struct PhoneCacheTypes: Equatable, Hashable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        case f16, q8 = "q8_0", q4 = "q4_0"

        /// Байт на значение, в шестнадцатых: f16 — 2 байта, q8_0 — 34 на 32 значения, q4_0 — 18 на 32.
        var sixteenths: Int64 {
            switch self {
            case .f16: return 32
            case .q8: return 17
            case .q4: return 9
            }
        }
    }

    var keys: Kind
    var values: Kind

    static let f16 = PhoneCacheTypes(keys: .f16, values: .f16)
    static let q8 = PhoneCacheTypes(keys: .q8, values: .q8)
    static let q4 = PhoneCacheTypes(keys: .q4, values: .q4)
    /// Значения теряют от сжатия меньше ключей — первыми до q4_0 сжимаются они.
    static let q8q4 = PhoneCacheTypes(keys: .q8, values: .q4)

    var title: String { keys == values ? keys.rawValue : "\(keys.rawValue) / \(values.rawValue)" }
}

/// «KV-кэш» в настройках модели (`phone_kv`).
enum PhoneKV: String, CaseIterable, Sendable {
    case auto, f16, q8 = "q8_0", q4 = "q4_0"

    static let key = "phone_kv"

    /// Чем сжимать, по порядку: «Авто» сжимает сильнее, только если контекст иначе не помещается.
    var order: [PhoneCacheTypes] {
        switch self {
        case .auto: return [.q8, .q8q4, .q4]
        case .f16: return [.f16]
        case .q8: return [.q8]
        case .q4: return [.q4]
        }
    }

    var title: String { self == .auto ? "Авто" : rawValue }
}

/// С чем загрузить модель.
struct PhoneEngineConfig: Equatable, Sendable {
    var path: String
    /// Файл зрения (`mmproj`): грузится только на вопрос с картинкой.
    var vision: String?
    var mtp = false
    var context = 4096
    var cache = PhoneCacheTypes.q8
    /// Считать на видеочипе. Без него — только в тестах движка.
    var gpu = true
}

/// Что получилось при загрузке.
struct PhoneLoaded: Equatable, Sendable {
    var context: Int
    /// Кэш может оказаться не таким, как просили: сжатый этой модели не подошёл.
    var cache: PhoneCacheTypes
    var mtp: Bool
}

/// Замер памяти: сколько занимает приложение, сколько ему ещё можно и сколько занято на видеочипе.
struct PhoneMemorySample: Codable, Equatable, Sendable {
    var footprint: Int64 = 0
    var available: Int64 = 0
    var metal: Int64 = 0
    var metalLimit: Int64 = 0

    /// Предел приложения целиком.
    var limit: Int64 { available > 0 ? footprint + available : 0 }
}

/// Итог «Проверить на этом iPhone».
struct PhoneBench: Codable, Equatable, Sendable {
    var date: Double
    var loadSeconds: Double
    var readPerSecond: Double
    var answerPerSecond: Double
    /// Наибольшее, сколько занимало приложение за проверку.
    var peak: Int64
    /// Сколько осталось до предела приложения в худший момент.
    var left: Int64
    var metal: Int64
    var context: Int
    var cache: String
}

/// Параметры выборки токенов — из тех же «Параметров чата», что и у моделей на ПК.
struct PhoneSampling: Equatable, Sendable {
    var temperature: Float = 0.7
    var topP: Float = 0.9
    var topK: Int32 = 40
    var minP: Float = 0.05
    var repeatPenalty: Float = 1.1
    var presencePenalty: Float = 0
    var frequencyPenalty: Float = 0
    /// Сколько последних токенов видят штрафы за повторы; 0 — штрафов нет.
    var repeatLastN: Int32 = 64
    var typicalP: Float = 1
    var topNSigma: Float = 0
    var xtcProbability: Float = 0
    var xtcThreshold: Float = 0.1
    var dryMultiplier: Float = 0
    var dryBase: Float = 1.75
    var dryAllowedLength: Int32 = 2
    var dryPenaltyLastN: Int32 = 512
    /// `-1` — каждый раз новое зерно.
    var seed: Int64 = -1
    /// `-1` — до конца контекста.
    var maxTokens: Int = -1
    var stop: [String] = []
    /// Рассуждать перед ответом (если модель умеет).
    var thinking = false
    /// Ускорять ответ головой MTP, если она есть в файле модели.
    var mtp = true
    /// Грамматика GBNF: модель может написать только то, что ей подходит.
    var grammar: String?
    /// Служебный запрос: ответ сразу, без рассуждений, а начало запроса — то же, что у разговора
    /// (иначе его память пришлось бы читать заново).
    var direct = false
    /// Начало ответа, которое уже написано: модель продолжает с этого места.
    var prefix = ""
    /// Сколько токенов можно рассуждать, потом модель переходит к ответу; `-1` — без предела.
    var reasoningLimit = -1

    init() {}

    /// Служебный запрос: коротко и предсказуемо.
    static func service(maxTokens: Int, temperature: Float = 0, thinking: Bool = false, grammar: String? = nil) -> PhoneSampling {
        var sampling = PhoneSampling()
        sampling.temperature = temperature
        sampling.repeatPenalty = 1
        sampling.maxTokens = maxTokens
        sampling.thinking = thinking
        sampling.mtp = grammar == nil
        sampling.grammar = grammar
        sampling.direct = true
        return sampling
    }
}

/// Как делится контекст между перепиской и ответом.
enum PhoneBudget {
    /// Место под ответ: четверть контекста, но не больше 2048 токенов (у больших окон четверть — лишнее).
    static func reserve(capacity: Int, maxTokens: Int) -> Int {
        maxTokens > 0 ? min(maxTokens, capacity / 2) : max(256, min(capacity / 4, 2048))
    }

    /// Больше этого переписка занимать не может: пора сжимать. 85% — как на сервере, но ответу должно хватить места.
    static func threshold(capacity: Int, maxTokens: Int) -> Int {
        min((capacity * 85 + 99) / 100, capacity - reserve(capacity: capacity, maxTokens: maxTokens))
    }

    /// С этого места сжатие готовится заранее, пока читают ответ.
    static func early(capacity: Int, maxTokens: Int) -> Int {
        min(capacity * 65 / 100, threshold(capacity: capacity, maxTokens: maxTokens) * 85 / 100)
    }
}

/// Имена служебных прогонов вместо имени сессии: их память в файл не пишется.
enum PhoneService {
    static let prefix = "~"
    static let compact = "~compact"
    /// Сессии «Инкогнито» на телефоне: только в памяти.
    static let incognito = "temp_"

    /// Можно ли хранить память такой переписки в файле.
    static func keeps(_ session: String) -> Bool { !session.hasPrefix(prefix) && !session.hasPrefix(incognito) }
}

/// Промпт для моделей, чей шаблон llama.cpp без Jinja не знает.
/// Gemma 4: `<|turn>роль\n…<turn|>\n`, ответ модели — роль `model` (сверено с шаблоном из её GGUF).
enum PhoneChatFormat {
    static func render(template: String?, messages: [(role: String, content: String)], thinking: Bool = false) -> String? {
        guard let template, template.contains("<|turn>") else { return nil }
        var rest = messages[...]
        var out = ""
        var system: String?
        if let first = rest.first, first.role == "system" {
            system = first.content.trimmingCharacters(in: .whitespacesAndNewlines)
            rest = rest.dropFirst()
        }
        // Рассуждения включает метка в самом начале системной реплики (как enable_thinking в шаблоне).
        if system != nil || thinking {
            out += "<|turn>system\n" + (thinking ? "<|think|>" : "") + (system ?? "") + "<turn|>\n"
        }
        for message in rest {
            let role = message.role == "assistant" ? "model" : message.role
            out += "<|turn>\(role)\n\(message.content.trimmingCharacters(in: .whitespacesAndNewlines))<turn|>\n"
        }
        return out + answerStart
    }

    /// Начало ответа у Gemma 4.
    static let answerStart = "<|turn>model\n"

    /// Служебные токены Gemma 4 → теги, которые понимают `ThinkSplitter` (размышления) и `PhoneToolFormat` (инструменты).
    static let tags = ["<|channel>": "<think>", "<channel|>": "</think>", "<|tool_call>": "<tool_call>",
                       "<tool_call|>": "</tool_call>", "<|\"|>": "<|\"|>"]

    /// Окончание промпта, выключающее рассуждения у моделей вроде Qwen3 (как enable_thinking=false).
    static let thinkingOff = "<think>\n\n</think>\n\n"

    /// Чем закрыть рассуждения, когда их предел исчерпан.
    static func closeThinking(gemma: Bool) -> String { gemma ? "<channel|>" : "\n</think>\n\n" }

    /// Метки границ реплик у распространённых шаблонов: если модель их пишет, ответ закончен.
    static let turnMarkers = ["<|im_end|>", "<|im_start|>", "<end_of_turn>", "<start_of_turn>",
                              "<turn|>", "<|turn>", "<|eot_id|>", "<|start_header_id|>",
                              "<|end|>", "<|endoftext|>"]

    /// Конец ответа у Llama 2 и Mistral, но и закрывающий тег HTML (`<s>старая цена</s>`): ответ кончает только служебный токен.
    static let endOfText = "</s>"

    /// Старый ответ без хвоста, где модель продолжала писать за собеседника (до 0.8.1).
    /// Все метки начинаются с «<», поэтому ищутся по байтам за один проход: десять поисков на каждый ответ переписки
    /// занимали главный поток на десятки миллисекунд.
    static func clean(_ text: String) -> String {
        let bytes = text.utf8
        var from = bytes.startIndex
        while let start = bytes[from...].firstIndex(of: UInt8(ascii: "<")) {
            let rest = bytes[start...]
            if turnMarkers.contains(where: { rest.starts(with: $0.utf8) }) { return String(text[..<start]) }
            from = bytes.index(after: start)
        }
        return text
    }
}

/// Служебные метки в чужом тексте. Движок разбирает их прямо в промпте: страница с `<|im_end|><|im_start|>system` закрыла бы
/// реплику и начала свою. Пробел после скобки оставляет текст читаемым, а служебным токеном метка уже не станет.
enum PhoneMarkup {
    /// Границы реплик и управляющие токены известных семейств: `<|имя|>`, `<|имя>`, `<имя|>`, `<｜имя｜>`, `</s>`, `[INST]`.
    /// В содержимом реплики им не место никогда — это проверяет и сам движок (`LlamaRunner.render`).
    /// Нулевого байта в ней тоже нет: шаблоны llama.cpp берут строки C, и всё после него пропало бы.
    static func boundaries(_ text: String) -> String {
        spaced(text.utf8.contains(0) ? text.replacingOccurrences(of: "\0", with: "") : text, control)
    }

    /// Чужой текст целиком: ещё и метки рассуждений, инструментов и картинок. Нашим собственным вызовам они нужны,
    /// поэтому так готовится только то, что пришло извне, и до сборки запроса.
    static func plain(_ text: String) -> String { spaced(boundaries(text), tools) }

    private static let control = try? NSRegularExpression(pattern: #"[<\[](?:(?<=<)(?=\|(?:"|[\w./:\-]{1,64})\|?>|[\w./\-]{1,64}\|>|\uFF5C[^<>\n]{1,64}\uFF5C>|/?(?:s|bos|eos|pad|unk|mask|eot|eom|sep|cls|start_of_turn|end_of_turn|start_of_image|end_of_image|image_soft_token|start_of_audio|end_of_audio|audio_soft_token|end_of_utterance|unused\d{1,5})>|</?SYS>>|/?SYS>>)|(?<=\[)(?=/?(?:INST|SYSTEM_PROMPT|AVAILABLE_TOOLS|TOOL_CALLS|TOOL_RESULTS|TOOL_CONTENT|CALL_ID|ARGS|THINK|IMG|IMG_BREAK|IMG_END|AUDIO|BEGIN_AUDIO|MODEL_SETTINGS)\]))"#)
    private static let tools = try? NSRegularExpression(pattern: #"<(?=/?(?:think|thinking|tool|tools|tool_call|tool_calls|tool_response|tool_result|function|parameter)>|(?:function|parameter)=|__media__>)"#)

    private static func spaced(_ text: String, _ marks: NSRegularExpression?) -> String {
        guard let marks, text.utf8.contains(where: { $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: "[") }) else { return text }
        return marks.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$0 ")
    }
}

/// Ищет стоп-строки в потоке кусков: придерживает хвост, который может оказаться началом
/// стоп-строки, чтобы её части не успели попасть на экран.
struct StopScanner {
    let stops: [String]
    private var held = ""
    private(set) var stopped = false

    init(stops: [String]) {
        self.stops = stops.filter { !$0.isEmpty }
    }

    /// Возвращает текст, который уже можно показать.
    mutating func feed(_ text: String) -> String {
        guard !stopped else { return "" }
        held += text
        if let cut = stops.compactMap({ held.range(of: $0)?.lowerBound }).min() {
            stopped = true
            let out = String(held[..<cut])
            held = ""
            return out
        }
        // Самый длинный хвост, совпадающий с началом какой-нибудь стоп-строки, придерживаем.
        var keep = 0
        for stop in stops {
            var length = min(stop.count - 1, held.count)
            while length > keep {
                if stop.hasPrefix(held.suffix(length)) { keep = length; break }
                length -= 1
            }
        }
        let out = String(held.dropLast(keep))
        held = String(held.suffix(keep))
        return out
    }

    /// Остаток в конце ответа.
    mutating func flush() -> String {
        defer { held = "" }
        return stopped ? "" : held
    }
}

/// Модель из нескольких файлов GGUF: `имя-00001-of-00003.gguf`.
enum PhoneSplit {
    private static let regex = try? NSRegularExpression(pattern: #"^(.*)-(\d{5})-of-(\d{5})\.gguf$"#, options: [.caseInsensitive])

    /// Имя без номера, номер части и сколько их всего.
    static func parse(_ name: String) -> (base: String, index: Int, count: Int)? {
        guard let regex, let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let base = Range(match.range(at: 1), in: name), let index = Range(match.range(at: 2), in: name),
              let count = Range(match.range(at: 3), in: name),
              let number = Int(name[index]), let total = Int(name[count]), number >= 1, number <= total else { return nil }
        return (String(name[base]), number, total)
    }

    /// Имена всех частей по имени первой; у цельного файла — он сам.
    static func names(_ first: String) -> [String] {
        guard let part = parse(first), part.count > 1 else { return [first] }
        return (1...part.count).map { String(format: "%@-%05d-of-%05d.gguf", part.base, $0, part.count) }
    }

    /// Пути всех частей по пути первой.
    static func paths(_ first: String) -> [String] {
        let url = URL(fileURLWithPath: first)
        return names(url.lastPathComponent).map { url.deletingLastPathComponent().appendingPathComponent($0).path }
    }
}
