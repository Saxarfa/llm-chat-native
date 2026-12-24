import XCTest
@testable import LLMChat

/// 0.10: память под контекст по заголовку GGUF, скорость загрузки, настройки за моделью,
/// очередь вопросов и оценка контекста.
final class ComposerTests: XCTestCase {
    // MARK: - Память

    func testKVBytesFromHeader() {
        let info = GGUFInfo(architecture: "llama", layers: 2, heads: 8, kvHeads: [2], keyLength: 64, valueLength: 64)
        // 2 слоя × 2 головы × (64 + 64) × 2 байта (f16) × 1024 токена.
        XCTAssertEqual(info.kvBytes(context: 1024, cache: .f16), 1_048_576)
        // llama.cpp округляет число ячеек до 256.
        XCTAssertEqual(info.kvBytes(context: 1000, cache: .f16), 1_048_576)
        // Сжатый кэш q8_0 (по умолчанию): 34 байта на 32 значения — чуть больше половины f16; q4_0 — 18 на 32.
        XCTAssertEqual(info.kvBytes(context: 1024), 557_056)
        XCTAssertEqual(info.kvBytes(context: 1024, cache: .q4), 294_912)
        XCTAssertEqual(info.kvBytes(context: 1024, cache: .q8q4), (557_056 + 294_912) / 2)
        var sliding = info
        sliding.slidingWindow = 100
        sliding.slidingPattern = [true, false]
        // Слой с окном хранит 100 + 512 токенов, округлённых до 768, а не 1024.
        let expected: Int64 = 393_216 + 524_288
        XCTAssertEqual(sliding.kvBytes(context: 1024, cache: .f16), expected)
        XCTAssertNil(GGUFInfo(architecture: "llama").kvBytes(context: 1000))
        let fromEmbedding = GGUFInfo(layers: 1, heads: 4, kvHeads: [], embedding: 256)
        XCTAssertEqual(fromEmbedding.kvBytes(context: 256, cache: .f16), 262_144)
    }

    /// Кэш Gemma 4 и Qwen 3.5 — числа из заголовков их GGUF (план «Модели на телефоне»): общие слои, короткие ключи окна,
    /// рекуррентные слои. Раньше оценка была в 2–4 раза больше настоящей.
    func testKVBytesOfPhoneModels() {
        var qwen = GGUFInfo(architecture: "qwen35", layers: 33, heads: 16, kvHeads: [4], keyLength: 256, valueLength: 256)
        qwen.fullAttentionInterval = 4
        qwen.stateInner = 4096
        qwen.mtpLayers = 1
        // 8 слоёв внимания из 32 (33-й — голова MTP) × 4 головы × 512 × 17/16 × 32768.
        XCTAssertEqual(qwen.kvBytes(context: 32_768), 570_425_344)
        qwen.recurrentLayers = (0..<33).map { $0 < 32 && ($0 + 1) % 4 != 0 }
        XCTAssertEqual(qwen.kvBytes(context: 32_768), 570_425_344)

        var gemma = GGUFInfo(architecture: "gemma4", layers: 42, heads: 8, kvHeads: [2], keyLength: 512, valueLength: 512)
        gemma.windowKeyLength = 256
        gemma.windowValueLength = 256
        gemma.slidingWindow = 512
        gemma.slidingPattern = (0..<42).map { ($0 + 1) % 6 != 0 }
        gemma.sharedLayers = 18
        // Своего кэша — у 24 слоёв: 4 полных × 2 × 1024 × 32768 и 20 с окном × 2 × 512 × 1024, всё × 17/16.
        let full: Int64 = 4 * 2 * 1024 * 32_768 * 17 / 16
        let window: Int64 = 20 * 2 * 512 * 1024 * 17 / 16
        XCTAssertEqual(gemma.kvBytes(context: 32_768), full + window)
    }

    func testHeaderReadsPerLayerHeads() {
        var data = Data("GGUF".utf8)
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) {
            u64(UInt64(text.utf8.count))
            data.append(contentsOf: Array(text.utf8))
        }
        func key(_ name: String, _ type: UInt32) {
            string(name)
            u32(type)
        }
        u32(3)
        u64(0)
        u64(6)
        key("general.architecture", 8)
        string("gemma4")
        key("gemma4.block_count", 4)
        u32(2)
        key("gemma4.attention.head_count_kv", 9)
        u32(4)
        u64(2)
        u32(1)
        u32(2)
        key("gemma4.attention.key_length", 4)
        u32(64)
        key("gemma4.attention.sliding_window", 4)
        u32(100)
        key("gemma4.attention.sliding_window_pattern", 9)
        u32(7)
        u64(2)
        data.append(contentsOf: [1, 0] as [UInt8])
        let info = GGUFInfo.parse(data)
        XCTAssertEqual(info?.layers, 2)
        XCTAssertEqual(info?.kvHeads, [1, 2])
        XCTAssertEqual(info?.slidingPattern, [true, false])
        // Слой 0: 1 голова, окно 768 токенов; слой 1: 2 головы, весь контекст.
        let expected: Int64 = 196_608 + 524_288
        XCTAssertEqual(info?.kvBytes(context: 1024, cache: .f16), expected)
        XCTAssertNil(info?.lazyTable, "таблицы с чтением по строкам в этом файле нет")
    }

    /// Таблица Gemma 4, которую движок читает с диска по строкам, в память не идёт.
    func testLazyTableIsFound() {
        var data = Data("GGUF".utf8)
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) {
            u64(UInt64(text.utf8.count))
            data.append(contentsOf: Array(text.utf8))
        }
        func tensor(_ name: String, _ offset: UInt64) {
            string(name)
            u32(2)
            u64(16)
            u64(2)
            u32(0)
            u64(offset)
        }
        u32(3)
        u64(3)
        u64(1)
        string("general.architecture")
        u32(8)
        string("gemma4")
        tensor("token_embd.weight", 0)
        tensor("per_layer_token_embd.weight", 128)
        tensor("output_norm.weight", 640)
        let start = (data.count + 31) / 32 * 32
        data.append(Data(count: start + 768 - data.count))
        let info = GGUFInfo.parse(data)
        XCTAssertEqual(info?.lazyTable, (start + 128)..<(start + 640))
        XCTAssertEqual(info?.lazyBytes, 512)
    }

    // MARK: - Скорость загрузки

    func testTransferMeter() {
        var meter = TransferMeter()
        meter.add(bytes: 0, at: 100)
        meter.add(bytes: 1_000_000, at: 101)
        XCTAssertEqual(meter.bytesPerSecond, 1_000_000, accuracy: 1)
        meter.add(bytes: 3_000_000, at: 102)
        XCTAssertEqual(meter.bytesPerSecond, 1_300_000, accuracy: 1, "сглаживание: 0,7 старого + 0,3 нового")
        XCTAssertFalse(meter.stalled(at: 104))
        XCTAssertTrue(meter.stalled(at: 108), "больше 5 с без данных")
        XCTAssertEqual(meter.line(received: 3_000_000, total: 3_000_000, at: 108), "3 МБ из 3 МБ · нет данных…")
        XCTAssertEqual(TransferMeter.speed(12_500_000), "12,5 МБ/с")
        XCTAssertEqual(TransferMeter.speed(850_000), "850 КБ/с")
        XCTAssertEqual(TransferMeter.speed(120_000_000), "120 МБ/с")
        XCTAssertEqual(TransferMeter.remaining(30), "~30 с")
        XCTAssertEqual(TransferMeter.remaining(240), "~4 мин")
        XCTAssertEqual(TransferMeter.remaining(3_900), "~1 ч 5 мин")
        XCTAssertEqual(TransferMeter(bytesPerSecond: 12_500_000).line(received: 1_100_000_000, total: 4_800_000_000, at: 0),
                       "1,1 ГБ из 4,8 ГБ · 12,5 МБ/с · осталось ~5 мин")
    }

    // MARK: - Настройки за моделью

    @MainActor
    func testModelValueReplacesChatValue() async {
        let app = AppModel(preview: .chat)
        app.activeChatID = "7"
        let model = app.activeModelID
        app.chatMeta["7"] = ChatMeta(overrides: [model: ["temperature": 0.9, "top_k": 12] as [String: Any], "searchMode": "forced"],
                                     branch: "main")
        XCTAssertNotEqual(ChatParameters.number(app.activeConfig["top_k"]), 12, "правки отдельного чата не действуют")

        await app.setModelValue("temperature", 1.2)
        XCTAssertEqual(ChatParameters.number(app.savedModelValues(model)["temperature"]), 1.2)
        XCTAssertEqual(ChatParameters.number(app.activeConfig["temperature"]), 1.2)
        let chat = ChatConfig.dict(app.activeOverrides[model])
        XCTAssertNil(chat["temperature"], "старая правка чата убрана")
        XCTAssertEqual(chat["top_k"] as? Int, 12, "остальное в чате не трогаем")
        XCTAssertEqual(app.activeSearchMode, "forced", "поиск остаётся настройкой чата")

        await app.resetModelValues(["temperature", "top_p"], model: model)
        XCTAssertNil(app.savedModelValues(model)["temperature"])
        XCTAssertEqual(ChatParameters.number(app.activeConfig["temperature"]),
                       ChatParameters.number(ChatConfig.config(model: model, settings: ServerSettings(), overrides: [:])["temperature"]))

        XCTAssertTrue(app.memoryEnabled(model))
        await app.setModelValue("memoryEnabled", false)
        XCTAssertFalse(app.memoryEnabled(model))
    }

    func testPayloadUsesModelSettings() {
        var settings = ServerSettings()
        settings.modelConfigs["m"] = ["temperature": 0.3]
        let body = ChatConfig.payload(chatID: "c", model: "m", settings: settings,
                                      overrides: ["m": ["temperature": 1.5], "searchMode": "forced"],
                                      branch: "main", serverURL: nil, message: "Привет", messageID: "u1")
        XCTAssertEqual(ChatParameters.number(ChatConfig.dict(body["settings"])["temperature"]), 0.3)
        XCTAssertEqual(body["search_mode"] as? String, "forced")
        XCTAssertNotNil(body["overrides"], "параметры чата по-прежнему сохраняются на сервере")
    }

    // MARK: - Капсула

    @MainActor
    func testQueue() async {
        let app = AppModel(preview: .streaming)
        await app.bootstrap()
        XCTAssertNotNil(app.activeLive)
        app.enqueue("Второй вопрос", attachments: [])
        app.enqueue("Третий", attachments: [])
        XCTAssertEqual(app.activeQueue.map(\.text), ["Второй вопрос", "Третий"])
        app.runQueue()
        XCTAssertEqual(app.activeQueue.count, 2, "пока модель отвечает, очередь ждёт")
        guard let first = app.activeQueue.first else { return }
        app.cancelQueued(first)
        XCTAssertEqual(app.activeQueue.map(\.text), ["Третий"])
    }

    func testContextUsage() {
        XCTAssertEqual(ContextUsage.estimate(["abcdef", "a"]), 3)
        XCTAssertEqual(ContextUsage(used: 8_192, capacity: 32_768, estimated: false).fraction, 0.25)
        XCTAssertNil(ContextUsage(used: 10, capacity: nil, estimated: true).fraction)
        XCTAssertEqual(ContextUsage(used: 40_000, capacity: 32_768, estimated: false).fraction, 1)
        XCTAssertEqual(Plural.knowledge(2, .library), "2 базы")
        XCTAssertEqual(Plural.knowledge(5, .library), "5 баз")
    }
}
