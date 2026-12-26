import XCTest
@testable import LLMChat

/// Модели на телефоне: имена, отбор файлов Hugging Face, память, размышления, параметры.
final class PhoneModelDataTests: XCTestCase {
    func testQuantAndTitle() {
        XCTAssertEqual(PhoneModelNames.quant("Qwen3-4B-Instruct-2507-Q4_K_M.gguf"), "Q4_K_M")
        XCTAssertEqual(PhoneModelNames.quant("gemma-3-4b-it-IQ3_XXS.gguf"), "IQ3_XXS")
        XCTAssertEqual(PhoneModelNames.quant("Llama-3.2-3B-Instruct.Q8_0.gguf"), "Q8_0")
        XCTAssertEqual(PhoneModelNames.quant("model-f16.gguf"), "F16")
        XCTAssertNil(PhoneModelNames.quant("tinyllama.gguf"))
        XCTAssertEqual(PhoneModelNames.title("Qwen3-4B-Instruct-2507-Q4_K_M.gguf"), "Qwen3 4B Instruct 2507")
        XCTAssertEqual(PhoneModelNames.display("phone/Qwen3-4B-Instruct-2507-Q4_K_M.gguf"), "Qwen3 4B Instruct 2507 · Q4_K_M")
        XCTAssertEqual(PhoneModelNames.title("tinyllama.gguf"), "tinyllama")
    }

    func testPhoneIDsAndGroup() {
        let id = PhoneModelID.make(file: "a-Q4_K_M.gguf")
        XCTAssertTrue(PhoneModelID.isPhone(id))
        XCTAssertEqual(PhoneModelID.file(of: id), "a-Q4_K_M.gguf")
        XCTAssertEqual(ChatConfig.group(of: id), .phone)
        XCTAssertEqual(ChatConfig.group(of: "qwen4-35b-a3b"), .local)
    }

    func testOnlyWholeGGUFFilesAreOffered() {
        let tree: [[String: Any]] = [
            ["type": "directory", "path": "Q4_K_M", "size": 0],
            ["type": "file", "path": "README.md", "size": 1200],
            ["type": "file", "path": "model-Q8_0.gguf", "size": 8, "lfs": ["size": 4_280_000_000]],
            ["type": "file", "path": "model-Q4_K_M.gguf", "size": 2_500_000_000],
            ["type": "file", "path": "mmproj-model-f16.gguf", "size": 800_000_000],
            ["type": "file", "path": "BF16/model-BF16-00001-of-00002.gguf", "size": 5_000_000_000],
            ["type": "file", "path": "Q2_K/model-Q2_K.gguf", "size": 1_600_000_000],
        ]
        let files = HFFile.list(tree)
        XCTAssertEqual(files.map(\.path), ["Q2_K/model-Q2_K.gguf", "model-Q4_K_M.gguf", "model-Q8_0.gguf"], "неполный набор частей не предлагается")
        XCTAssertEqual(files.last?.size, 4_280_000_000, "размер LFS важнее размера указателя")
        XCTAssertEqual(files.first?.file, "model-Q2_K.gguf")
    }

    /// Модель из нескольких частей — одна строка с общим размером; контрольная сумма берётся у Hugging Face.
    func testSplitModelIsOneFile() {
        let sha = String(repeating: "aB", count: 32)
        let tree: [[String: Any]] = [
            ["type": "file", "path": "BF16/model-BF16-00002-of-00002.gguf", "size": 3_000_000_000],
            ["type": "file", "path": "BF16/model-BF16-00001-of-00002.gguf", "size": 5_000_000_000, "lfs": ["oid": sha, "size": 5_000_000_000] as [String: Any]],
            ["type": "file", "path": "model-Q4_K_M.gguf", "size": 2_500_000_000, "lfs": ["oid": "коротко"]],
        ]
        let files = HFFile.list(tree)
        XCTAssertEqual(files.map(\.file), ["model-Q4_K_M.gguf", "model-BF16-00001-of-00002.gguf"])
        XCTAssertEqual(files.last?.size, 8_000_000_000)
        XCTAssertEqual(files.last?.parts.map(\.file), ["model-BF16-00001-of-00002.gguf", "model-BF16-00002-of-00002.gguf"])
        XCTAssertEqual(files.last?.parts.first?.sha, sha.lowercased())
        XCTAssertNil(files.first?.parts.first?.sha)
        XCTAssertEqual(files.last?.quant, "BF16")
        XCTAssertEqual(PhoneModelNames.title("model-BF16-00001-of-00002.gguf"), "model")
        XCTAssertEqual(PhoneSplit.names("model-BF16-00001-of-00002.gguf"),
                       ["model-BF16-00001-of-00002.gguf", "model-BF16-00002-of-00002.gguf"])
        XCTAssertEqual(PhoneSplit.names("model-Q4_K_M.gguf"), ["model-Q4_K_M.gguf"])
        XCTAssertEqual(PhoneSplit.paths("/a/b/m-00001-of-00002.gguf"), ["/a/b/m-00001-of-00002.gguf", "/a/b/m-00002-of-00002.gguf"])
        XCTAssertNil(PhoneSplit.parse("m-00003-of-00002.gguf"))
    }

    /// Контрольная сумма скачанного файла.
    func testFileChecksum() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        XCTAssertEqual(PhoneModels.sha256(url), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertNil(PhoneModels.sha256(url.appendingPathComponent("нет")))
    }

    /// Срок подписанной ссылки CDN: из неё самой, без него — час, но не меньше пяти минут.
    func testDownloadLinkDeadline() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func until(_ query: String) throws -> Double {
            DownloadCenter.deadline(try XCTUnwrap(URL(string: "https://cdn.test/m.gguf" + query)), now: now) - now.timeIntervalSince1970
        }
        XCTAssertEqual(try until("?Expires=1800007200&Signature=x"), 7200)
        // 15.01.2027 08:00:00 UTC — это `now`.
        XCTAssertEqual(try until("?X-Amz-Date=20270115T073000Z&X-Amz-Expires=3600"), 1800)
        XCTAssertEqual(try until("?X-Amz-Expires=900"), 900)
        XCTAssertEqual(try until(""), 3600)
        XCTAssertEqual(try until("?Expires=1700000000"), 300, "свежая ссылка просроченной не считается")
    }

    /// Данные докачки переходят на новую ссылку, скачанное остаётся.
    func testResumeDataMovesToTheNewLink() throws {
        let old = try XCTUnwrap(URL(string: "https://cdn.test/old")), new = try XCTUnwrap(URL(string: "https://cdn.test/new"))
        let request = try NSKeyedArchiver.archivedData(withRootObject: NSURLRequest(url: old), requiringSecureCoding: true)
        let info: [String: Any] = ["NSURLSessionDownloadURL": old.absoluteString, "NSURLSessionResumeBytesReceived": 1024,
                                   "NSURLSessionResumeCurrentRequest": request, "NSURLSessionResumeOriginalRequest": request,
                                   "NSURLSessionResumeInfoTempFileName": "CFNetworkDownload_1.tmp"]
        func check(_ info: [String: Any]?, _ kind: String) throws {
            let info = try XCTUnwrap(info, kind)
            XCTAssertEqual(info["NSURLSessionDownloadURL"] as? String, new.absoluteString, kind)
            XCTAssertEqual(info["NSURLSessionResumeBytesReceived"] as? Int, 1024, kind)
            XCTAssertEqual(info["NSURLSessionResumeInfoTempFileName"] as? String, "CFNetworkDownload_1.tmp", kind)
            for key in ["NSURLSessionResumeCurrentRequest", "NSURLSessionResumeOriginalRequest"] {
                let saved = try XCTUnwrap(info[key] as? Data, kind)
                XCTAssertNotNil(saved.range(of: Data(new.absoluteString.utf8)), kind)
                XCTAssertNil(saved.range(of: Data(old.absoluteString.utf8)), kind)
            }
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let first = try XCTUnwrap(DownloadCenter.moved(plist, to: new))
        try check(PropertyListSerialization.propertyList(from: first, format: nil) as? [String: Any], "словарь")
        let writer = NSKeyedArchiver(requiringSecureCoding: true)
        writer.encode(info as NSDictionary, forKey: "NSKeyedArchiveRootObjectKey")
        writer.finishEncoding()
        let second = try XCTUnwrap(DownloadCenter.moved(writer.encodedData, to: new))
        let reader = try NSKeyedUnarchiver(forReadingFrom: second)
        reader.requiresSecureCoding = false
        try check(reader.decodeObject(forKey: "NSKeyedArchiveRootObjectKey") as? [String: Any], "архив")
        XCTAssertNil(DownloadCenter.moved(Data("не данные докачки".utf8), to: new), "непонятное качается сначала")
        XCTAssertNil(DownloadCenter.moved(try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .xml, options: 0), to: new))
    }

    /// Проектор картинок (mmproj) качается вместе с моделью: предпочтение — F16, затем BF16, Q8_0.
    func testVisionProjectorIsPicked() {
        let tree: [[String: Any]] = [
            ["type": "file", "path": "model-Q4_K_M.gguf", "size": 2_500_000_000],
            ["type": "file", "path": "mmproj-BF16.gguf", "size": 900_000_000],
            ["type": "file", "path": "mmproj-F16.gguf", "size": 900_000_000],
            ["type": "file", "path": "mmproj-F32.gguf", "size": 1_800_000_000],
        ]
        let projectors = HFFile.projectors(tree)
        XCTAssertEqual(projectors.count, 3)
        XCTAssertEqual(HFFile.bestProjector(projectors)?.file, "mmproj-F16.gguf")
        XCTAssertEqual(HFFile.bestProjector(projectors.filter { !$0.file.contains("-F16") })?.file, "mmproj-BF16.gguf")
        XCTAssertNil(HFFile.bestProjector(HFFile.projectors([["type": "file", "path": "model-Q4_K_M.gguf", "size": 1]])))
        XCTAssertEqual(PhoneModels.visionKey(for: "m.gguf"), "Vision/m.gguf")
    }

    /// Процент готовности арта — только у ComfyUI; у прежних картинок AI Studio его нет.
    func testArtProgressOnlyForComfy() {
        let comfy = FeedArt(json: ["id": "a", "status": "generating", "progress": 42])
        XCTAssertEqual(comfy?.progress ?? -1, 0.42, accuracy: 0.0001)
        let studio = FeedArt(json: ["id": "b", "status": "generating", "progress": 50, "provider": "aistudio"])
        XCTAssertNil(studio?.progress)
        XCTAssertNil(FeedArt(json: ["id": "c", "status": "generating"])?.progress)
    }

    /// MTP: по умолчанию включено, выключается в параметрах модели.
    func testMTPSetting() {
        XCTAssertTrue(PhoneSampling(config: [:]).mtp)
        XCTAssertFalse(PhoneSampling(config: ["mtp": false]).mtp)
    }

    /// Пределов два: видеочип держит веса, кэш и буферы, приложение — кэш и буферы (веса — если так показал замер).
    func testMemoryFit() {
        let phone = PhoneMemory.Limits(app: 6_400_000_000, metal: 8_590_000_000)
        func fit(_ weights: Int64, _ cache: Int64 = 300_000_000, _ limits: PhoneMemory.Limits? = nil) -> PhoneMemory.Fit {
            PhoneMemory.fit(PhoneMemory.Need(weights: weights, cache: cache), limits ?? phone)
        }
        XCTAssertEqual(fit(2_740_000_000), .fits)
        XCTAssertEqual(fit(5_680_000_000), .fits, "Qwen 3.5 9B помещается")
        XCTAssertEqual(fit(6_980_000_000), .tight, "Gemma 4 12B — впритык")
        XCTAssertEqual(fit(8_400_000_000), .tooBig)
        XCTAssertEqual(fit(2_000_000_000, 5_700_000_000), .tight, "кэш съел предел приложения")
        XCTAssertEqual(fit(1_000_000_000, 6_000_000_000), .tooBig)
        let counted = PhoneMemory.Limits(app: 6_400_000_000, metal: 8_590_000_000, weightsCounted: true)
        XCTAssertEqual(fit(5_680_000_000, 300_000_000, counted), .tooBig, "веса идут в предел приложения")
        XCTAssertEqual(fit(1, 1, PhoneMemory.Limits(app: 0, metal: 0)), .tight, "пределы неизвестны")
        XCTAssertEqual(PhoneMemory.gigabytes(2_500_000_000), "2,5 ГБ")
        XCTAssertEqual(PhoneMemory.gigabytes(800_000_000), "800 МБ")
    }

    /// «Авто»: наибольший контекст, с которым модель помещается с запасом; сильнее кэш сжимается, только если
    /// выбранный контекст иначе не помещается.
    func testAutoContext() {
        let phone = PhoneMemory.Limits(app: 6_400_000_000, metal: 8_590_000_000)
        let contexts = [4096, 8192, 16384, 32768, 65536]
        func plan(_ contexts: [Int], weights: Int64, perToken: Int64, kv: PhoneKV = .auto) -> (context: Int, cache: PhoneCacheTypes) {
            PhoneMemory.plan(contexts: contexts, order: kv.order, limits: phone) { context, cache in
                let bytes = Int64(context) * perToken * (cache.keys.sixteenths + cache.values.sixteenths) / 34
                return PhoneMemory.Need(weights: weights, cache: bytes)
            }
        }
        XCTAssertEqual(plan(contexts, weights: 2_700_000_000, perToken: 17_400).context, 65536, "Qwen 3.5 4B")
        let dense = plan(contexts, weights: 4_800_000_000, perToken: 87_000)
        XCTAssertEqual(dense.context, 16384, "Llama 8B: 32K не помещается с запасом")
        XCTAssertEqual(dense.cache, .q8)
        let big = plan(contexts, weights: 7_200_000_000, perToken: 12_800)
        XCTAssertEqual(big.context, 4096, "не помещается с запасом — наименьший контекст")
        let fixed = plan([32768], weights: 4_800_000_000, perToken: 87_000)
        XCTAssertEqual(fixed.context, 32768, "выбранный контекст не меняется")
        XCTAssertEqual(fixed.cache, .q8q4, "помещается, если сжать значения до q4_0")
        XCTAssertEqual(plan([32768], weights: 4_800_000_000, perToken: 87_000, kv: .q8).cache, .q8, "сжатие выбрано руками")
        XCTAssertEqual(PhoneKV(rawValue: "q4_0"), .q4)
        XCTAssertEqual(PhoneCacheTypes.q8q4.title, "q8_0 / q4_0")
    }

    func testKeepInMemory() {
        XCTAssertEqual(PhoneKeep.auto.seconds(phoneModel: true), 600)
        XCTAssertEqual(PhoneKeep.auto.seconds(phoneModel: false), 120, "ушли на модель ПК — выгрузка раньше")
        XCTAssertEqual(PhoneKeep.five.seconds(phoneModel: false), 300)
        XCTAssertNil(PhoneKeep.open.seconds(phoneModel: true))
    }

    /// По замеру видно, идут ли веса в предел приложения.
    func testMeasureTellsWhereWeightsGo() {
        let need = PhoneMemory.Need(weights: 5_000_000_000, cache: 300_000_000)
        func measure(_ left: Int64) -> PhoneMeasure {
            PhoneMeasure(date: 0, context: 4096, cache: "q8_0", before: PhoneMemorySample(available: 6_400_000_000),
                         loaded: PhoneMemorySample(available: 6_000_000_000), answered: PhoneMemorySample(available: left))
        }
        XCTAssertEqual(measure(5_800_000_000).weightsCounted(need: need), false)
        XCTAssertEqual(measure(900_000_000).weightsCounted(need: need), true)
        XCTAssertNil(measure(4_000_000_000).weightsCounted(need: need), "не понять")
        var early = measure(900_000_000)
        early.answered = nil
        XCTAssertNil(early.weightsCounted(need: need), "ответа ещё не было")
    }

    /// Право на увеличенный предел памяти читается из профиля внутри приложения.
    func testProfileEntitlement() {
        func profile(_ body: String) -> Data {
            Data("подпись<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>\(body)</dict></plist>хвост".utf8)
        }
        let key = "com.apple.developer.kernel.increased-memory-limit"
        XCTAssertEqual(PhoneMemoryProbe.hasIncreasedLimit(profile: profile("<key>Entitlements</key><dict><key>\(key)</key><true/></dict>")), true)
        XCTAssertEqual(PhoneMemoryProbe.hasIncreasedLimit(profile: profile("<key>Entitlements</key><dict></dict>")), false)
        XCTAssertNil(PhoneMemoryProbe.hasIncreasedLimit(profile: profile("")))
        XCTAssertNil(PhoneMemoryProbe.hasIncreasedLimit(profile: Data("мусор".utf8)))
    }

    func testThinkSplitter() {
        XCTAssertEqual(ThinkSplitter.split("Привет").text, "Привет")
        let open = ThinkSplitter.split("<think>считаю")
        XCTAssertEqual(open.reasoning, "считаю")
        XCTAssertEqual(open.text, "")
        let done = ThinkSplitter.split("<think>\nдумаю\n</think>\n\nОтвет")
        XCTAssertEqual(done.reasoning, "думаю")
        XCTAssertEqual(done.text, "Ответ")
        // Шаблон сам открыл размышление: в выводе только закрывающий тег.
        let implicit = ThinkSplitter.split("план\n</think>Готово")
        XCTAssertEqual(implicit.reasoning, "план")
        XCTAssertEqual(implicit.text, "Готово")
    }

    func testSamplingFromChatParameters() {
        let config: [String: Any] = ["temperature": 0.6, "top_p": 0.95, "top_k": 20, "min_p": 0, "repeat_penalty": 1,
                                     "presence_penalty": 1.5, "max_tokens": 1024, "stop": ["</s>", ""]]
        let sampling = PhoneSampling(config: config)
        XCTAssertEqual(sampling.temperature, 0.6, accuracy: 0.0001)
        XCTAssertEqual(sampling.topK, 20)
        XCTAssertEqual(sampling.minP, 0)
        XCTAssertEqual(sampling.presencePenalty, 1.5, accuracy: 0.0001)
        XCTAssertEqual(sampling.maxTokens, 1024)
        XCTAssertEqual(sampling.stop, ["</s>"])
    }

    /// Полный набор параметров выборки llama.cpp у моделей телефона (замечание 16.11.2026).
    func testFullSamplingSettings() {
        let defaults = PhoneSampling(config: [:])
        XCTAssertEqual(defaults.repeatLastN, 64)
        XCTAssertEqual(defaults.typicalP, 1)
        XCTAssertEqual(defaults.dryBase, 1.75, accuracy: 0.0001)
        XCTAssertEqual(defaults.seed, -1)

        let tuned = PhoneSampling(config: [
            "repeat_last_n": 128, "typical_p": 0.9, "top_n_sigma": 1.5, "xtc_probability": 0.5,
            "xtc_threshold": 0.15, "dry_multiplier": 0.8, "dry_base": 2, "dry_allowed_length": 3,
            "dry_penalty_last_n": 256, "seed": 42, "frequency_penalty": 0.3,
        ])
        XCTAssertEqual(tuned.repeatLastN, 128)
        XCTAssertEqual(tuned.topNSigma, 1.5, accuracy: 0.0001)
        XCTAssertEqual(tuned.xtcProbability, 0.5, accuracy: 0.0001)
        XCTAssertEqual(tuned.dryAllowedLength, 3)
        XCTAssertEqual(tuned.dryPenaltyLastN, 256)
        XCTAssertEqual(tuned.seed, 42)
        XCTAssertEqual(tuned.frequencyPenalty, 0.3, accuracy: 0.0001)
    }

    /// Названия параметров не переводятся; Presence и Frequency penalty видны у модели телефона.
    func testPhoneSettingNamesStayEnglish() {
        let keys = ChatParameters.allSpecs(for: "phone/model.gguf", onPhone: true).map(\.key)
        for key in ["presence_penalty", "frequency_penalty", "repeat_last_n", "typical_p", "xtc_probability",
                    "dry_multiplier", "seed"] {
            XCTAssertTrue(keys.contains(key), key)
        }
        let latin = ChatParameters.allSpecs(for: "phone/model.gguf", onPhone: true).allSatisfy { spec in
            spec.label.unicodeScalars.allSatisfy { $0.value < 0x0400 || $0.value > 0x04FF }
        }
        XCTAssertTrue(latin)
        // У моделей на ПК остаются только параметры, которые знает сервер.
        let pc = ChatParameters.allSpecs(for: "qwen4-35b-a3b", onPhone: false).map(\.key)
        XCTAssertFalse(pc.contains("typical_p"))
    }

    func testSearchResultParsing() {
        let repo = HFRepo(json: ["id": "unsloth/Qwen3-4B-GGUF", "downloads": 812_400, "likes": 214])
        XCTAssertEqual(repo?.author, "unsloth")
        XCTAssertEqual(repo?.name, "Qwen3-4B-GGUF")
        XCTAssertEqual(repo?.downloads, 812_400)
        XCTAssertNil(HFRepo(json: ["downloads": 1]))
    }

    func testPhoneChatTitle() {
        XCTAssertEqual(AppModel.phoneTitle("Короткий вопрос\nвторая строка"), "Короткий вопрос")
        XCTAssertEqual(AppModel.phoneTitle(String(repeating: "а", count: 40)), String(repeating: "а", count: 35) + "...")
        XCTAssertEqual(AppModel.phoneTitle("   "), "Новая сессия")
    }
}
