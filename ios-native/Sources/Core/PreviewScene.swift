import UIKit

/// Экран для снимка в симуляторе: `--preview=<имя>`. Данные вымышленные, сети нет.
enum PreviewScene: String, CaseIterable {
    case connect, login, offline, chat, sidebar
    /// Лента: `thread` — у последнего сообщения, `threadTop` — с начала.
    case thread, threadTop
    /// Идущий ответ и шторка выбора модели.
    case streaming, models
    /// Картинки в ленте и вложения в поле ввода.
    case media
    /// «Настройки модели» текстовой модели и Nano Banana; настройки приложения.
    case parameters, nano, settings
    /// Этап 6: ветки и варианты ответа, память, базы знаний, видео Omni.
    case branches, memory, knowledge, omni
    /// Этап 7: студия картинок — главный экран, настройки, история, арт на весь экран.
    case studio, studioSettings, studioHistory, studioArt
    /// Этап 8: окно «Модели на телефоне» и чат с моделью телефона.
    case phoneModels, phoneChat
    /// Этап 8.2: настройки модели телефона (из «Моделей на телефоне» и из чата), работа без ПК.
    case phoneSettings, phoneParameters, phoneOffline
    /// 0.17.8: замеры памяти, загрузка модели в чипе капсулы, окно «Контекст».
    case phoneMemory, phoneLoading, context
    /// 0.10: меню «+» у поля ввода (вложения, поиск, рассуждения, память, базы знаний);
    /// вопрос в очереди, пока модель отвечает, и линия контекста.
    case tools, queue
    /// 0.11, вид как у Claude: экран «Недавние», лента и настройки в светлой теме,
    /// разделы настроек «Компьютер» и «Профиль модели».
    case recents, light, settingsLight, computer, modelProfile
    /// 0.16: новая сессия в режиме «Инкогнито»; ответ с источниками и вариантами продолжения.
    case incognito, sources
    /// 0.17: «Стоимость» сессии (меню «⋯»).
    case cost
    /// 0.17.6: две длинные сессии (`longFeed`) — замер входа в сессию, прокрутка к началу и подгрузка ранних сообщений.
    case longThread
    /// 0.17.8: формулы в ответе — в строке, отдельной строкой, в списке и таблице.
    case math
    /// «Агент» ПК: сессия с шагами, правками и вопросом; список сессий.
    case agent, agentSessions
    /// Идущий ход (команда, очередь, фон), начало, выбор модели, раскрытые шаги, вопрос о папке.
    case agentLive, agentStart, agentModel, agentSteps, agentTrust
    /// Окна этапа 3: корзина, актёры, порядок моделей, копия, инструменты модели.
    case trash, actors, modelOrder, dataPage, modelTools
    /// Окна студии: пресет, референсы и рамки Klein, сравнение, LoRA, переводчик.
    case studioRecipe, studioReferences, studioBoxes, studioComparison, studioLoras, studioTranslator

    /// Тема снимка: светлая — у сцен `light…`, у остальных тёмная.
    var appearance: Appearance {
        [.light, .settingsLight, .agentSteps].contains(self) ? .light : .dark
    }

    /// Чаты телефона без связи с ПК: один уже был на ПК, второй ещё не дошёл.
    static let localChats: [LocalChat] = {
        let model = PhoneModelID.make(file: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf")
        let messages: [[String: Any]] = [
            ["id": "user_1", "role": "user", "content": "Составь список вещей в поход на два дня", "timestamp": 1_700_000_100_000],
            ["id": "asst_1", "role": "assistant", "model": model, "timestamp": 1_700_000_160_000,
             "content": "**Основное:**\n- рюкзак 40–50 л\n- палатка и спальник\n- коврик\n\n**Еда и вода:**\n- 2 л воды и фильтр\n- горелка, газ, котелок\n\n**Одежда:** термобельё, флис, дождевик."],
        ]
        return [
            LocalChat(id: "local_1", title: "Список вещей в поход", model: model, messages: messages, overrides: [:],
                      created: 1_700_000_100_000, serverUpdatedAt: 0, changed: 1_700_000_160_000, dirty: true),
            LocalChat(id: "local_2", title: "Перевод письма на английский", model: model,
                      messages: [["id": "user_2", "role": "user", "content": "Переведи: «Спасибо за встречу»", "timestamp": 1_700_000_000_000],
                                 ["id": "asst_2", "role": "assistant", "model": model, "content": "Thank you for the meeting.", "timestamp": 1_700_000_010_000]],
                      overrides: [:], created: 1_700_000_000_000, serverUpdatedAt: 1_700_000_010_000,
                      changed: 1_700_000_010_000, dirty: false),
        ]
    }()

    /// Заголовок файла для снимков: Qwen3 умеет выключать рассуждения, Llama — нет.
    static func phoneInfo(_ file: String) -> GGUFInfo {
        file.hasPrefix("Qwen3")
            ? GGUFInfo(architecture: "qwen3", chatTemplate: "{%- if enable_thinking %}<think>{% endif %}", trainContext: 262_144,
                       layers: 36, kvHeads: [8], keyLength: 128, valueLength: 128)
            : GGUFInfo(architecture: "llama", chatTemplate: "<|start_header_id|>", trainContext: 8192)
    }

    /// Сжатие переписки для окна «Контекст».
    static let compactSample = CompactInfo(auto: true, covered: 14, total: 22,
                                           text: "Пользователь выбирает рюкзак для похода на три дня: до 45 литров, бюджет 12 000 ₽. Решили взять модель с отдельным карманом под воду, красный цвет отклонён.")

    static let phoneBench = PhoneBench(date: 1_700_000_300, loadSeconds: 1.8, readPerSecond: 512, answerPerSecond: 21.4,
                                       peak: 1_310_000_000, left: 5_240_000_000, metal: 3_420_000_000, context: 16_384, cache: "q8_0")

    static let phoneMeasure = PhoneMeasure(
        date: 1_700_000_300, context: 16_384, cache: "q8_0",
        before: PhoneMemorySample(footprint: 160_000_000, available: 6_280_000_000, metal: 40_000_000, metalLimit: 8_590_000_000),
        loaded: PhoneMemorySample(footprint: 1_190_000_000, available: 5_250_000_000, metal: 3_400_000_000, metalLimit: 8_590_000_000),
        answered: PhoneMemorySample(footprint: 1_310_000_000, available: 5_130_000_000, metal: 3_420_000_000, metalLimit: 8_590_000_000))

    static let phoneInstalled: [PhoneModel] = [
        PhoneModel(file: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF",
                   size: 2_500_000_000, added: 1_700_000_200),
        PhoneModel(file: "Llama-3.2-3B-Instruct-Q4_K_M.gguf", repo: "bartowski/Llama-3.2-3B-Instruct-GGUF",
                   size: 2_020_000_000, added: 1_700_000_100),
        PhoneModel(file: "gemma-3-27b-it-Q3_K_M.gguf", repo: nil, size: 13_400_000_000, added: 1_700_000_000),
    ]

    static let phoneRepos: [HFRepo] = [
        HFRepo(id: "unsloth/Qwen3-4B-Instruct-2507-GGUF", downloads: 812_400, likes: 214),
        HFRepo(id: "unsloth/gemma-3-4b-it-GGUF", downloads: 640_100, likes: 133),
        HFRepo(id: "bartowski/Llama-3.2-3B-Instruct-GGUF", downloads: 402_700, likes: 177),
        HFRepo(id: "unsloth/Qwen3-1.7B-GGUF", downloads: 351_000, likes: 96),
    ]

    static let phoneFiles: [HFFile] = [
        HFFile(path: "Qwen3-4B-Instruct-2507-Q2_K.gguf", size: 1_670_000_000),
        HFFile(path: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", size: 2_500_000_000),
        HFFile(path: "Qwen3-4B-Instruct-2507-Q6_K.gguf", size: 3_310_000_000),
        HFFile(path: "Qwen3-4B-Instruct-2507-Q8_0.gguf", size: 4_280_000_000),
        HFFile(path: "Qwen3-4B-Instruct-2507-F16.gguf", size: 8_050_000_000),
    ]

    static let omniCatalog: [String: Any] = [
        "id": "aistudio/gemini-omni-1.2-flash",
        "kind": "video",
        "aspect_ratios": ["auto", "16:9", "9:16", "1:1"],
        "features": ["video_tasks": true, "thinking_level": false, "system_instruction": true],
    ]

    static let memorySample: MemorySnapshot = {
        var snapshot = MemorySnapshot()
        snapshot.version = 3
        snapshot.facts = [
            MemoryFact(id: "f1", text: "Живёт в Казани, часовой пояс UTC+3"),
            MemoryFact(id: "f2", text: "Предпочитает короткие ответы без вступлений", origin: "model"),
            MemoryFact(id: "f3", text: "Пишет на Python и Swift"),
            MemoryFact(id: "f4", scope: "preset1", text: "В историях — мрачное фэнтези, повествование от третьего лица"),
        ]
        return snapshot
    }()

    static let libraries: [KnowledgeLibrary] = [
        KnowledgeLibrary(id: "l1", name: "Документы по работе", documents: 3),
        KnowledgeLibrary(id: "l2", name: "Лор мира", documents: 12),
    ]

    static let documents: [KnowledgeDocument] = [
        KnowledgeDocument(id: "d1", title: "Регламент резервного копирования.pdf", chunks: 48),
        KnowledgeDocument(id: "d2", title: "Схема базы данных.md", status: "indexing", progress: 40),
        KnowledgeDocument(id: "d3", title: "Старый отчёт.docx", status: "error", error: "Не удалось прочитать DOCX"),
    ]

    static let branchSample: [ChatBranch] = [
        ChatBranch(id: "main", name: "Основная", messageCount: 4),
        ChatBranch(id: "b1", name: "Ветка 1", parentID: "main", messageCount: 3),
        ChatBranch(id: "b2", name: "Короче и с примером", parentID: "b1", messageCount: 6),
    ]

    /// Лента с несколькими вариантами последнего ответа.
    static var variantFeed: [FeedMessage] {
        var items = feed
        if let last = items.indices.last {
            items[last].variantCount = 3
            items[last].variantIndex = 1
        }
        return items
    }

    static func omniFeed() -> [FeedMessage] {
        ImageStore.put(sample(cold.0, cold.1, size: CGSize(width: 960, height: 540)), key: "video:pv2:poster")
        return FeedMessage.build(from: [
            ChatMessage(id: "o1", role: "user", content: "Оживи закат: медленный наезд камеры, лёгкие волны, звук прибоя."),
            ChatMessage(id: "o2", role: "assistant", content: "Готово — 6 секунд, 720p.", model: "aistudio/gemini-omni-1.2-flash",
                        arts: [FeedArt(id: "pv2", width: 1280, height: 720, isVideo: true)]),
            ChatMessage(id: "o3", role: "user", content: "Продли ещё на пару секунд — пусть пролетит чайка."),
            ChatMessage(id: "o4", role: "assistant", content: "", model: "aistudio/gemini-omni-1.2-flash",
                        arts: [FeedArt(id: "pv3", status: "generating", width: 1280, height: 720, ready: false, isVideo: true)]),
        ])
    }

    /// Описание модели картинок, как его отдаёт `/api/providers/aistudio`.
    static let nanoCatalog: [String: Any] = [
        "id": "aistudio/gemini-nano-banana-3",
        "aspect_ratios": ["auto", "1:1", "3:2", "2:3", "16:9", "9:16"],
        "image_sizes": ["1K", "2K", "4K", "8K"],
        "features": ["thinking_level": true, "google_search": true, "image_search": true],
    ]

    /// Нарисованная заглушка вместо настоящей картинки.
    private static func sample(_ top: UIColor, _ bottom: UIColor, size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            let colors = [top.cgColor, bottom.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height),
                                                     options: [])
            }
            UIColor.white.withAlphaComponent(0.85).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: size.width * 0.58, y: size.height * 0.16,
                                                     width: size.width * 0.2, height: size.width * 0.2))
        }
    }

    /// «Настройки → Компьютер»: сервисы, нагрузка и две задачи.
    static let overview: SystemOverview = {
        var value = SystemOverview()
        value.services = [.init(name: "Модели чата", online: true), .init(name: "ComfyUI", online: true),
                          .init(name: "Переводчик", online: false), .init(name: "Веб-поиск", online: true)]
        value.cpuPercent = 18
        value.ramUsedMB = 21_400
        value.ramTotalMB = 65_400
        value.gpus = [.init(name: "NVIDIA GeForce RTX 4090", usedMB: 17_800, totalMB: 24_564, utilization: 62)]
        value.loadedModels = ["qwen4-35b-a3b"]
        value.tasks = [SystemTask(kind: "chat", id: "7", title: "Как устроен WAL в SQLite", phase: "Генерация ответа", progress: nil),
                       SystemTask(kind: "image", id: "j1", title: "Маяк на скале в шторм, масло", phase: "Генерация изображения…", progress: 40)]
        value.gpuBusy = true
        return value
    }()

    /// Лента последних фото в меню «+» (снимки).
    static let stripThumbs: [String: UIImage] = [
        "a": sample(warm.0, warm.1, size: CGSize(width: 300, height: 300)),
        "b": sample(cold.0, cold.1, size: CGSize(width: 300, height: 300)),
        "c": sample(warm.1, cold.0, size: CGSize(width: 300, height: 300)),
    ]

    private static let warm = (UIColor(red: 0.86, green: 0.48, blue: 0.3, alpha: 1), UIColor(red: 0.2, green: 0.13, blue: 0.3, alpha: 1))
    private static let cold = (UIColor(red: 0.2, green: 0.5, blue: 0.62, alpha: 1), UIColor(red: 0.07, green: 0.1, blue: 0.2, alpha: 1))

    static func mediaFeed() -> [FeedMessage] {
        let photo = sample(cold.0, cold.1, size: CGSize(width: 600, height: 600))
        if let data = photo.jpegData(compressionQuality: 0.8) { ImageStore.put(data, key: "att:m1:0") }
        ImageStore.put(sample(warm.0, warm.1, size: CGSize(width: 960, height: 640)), key: "art:pv1:p")
        return FeedMessage.build(from: [
            ChatMessage(id: "m1", role: "user", content: "Сделай обложку в таком настроении, но теплее — закат над морем.",
                        attachments: [FeedAttachment(id: "att:m1:0", name: "референс.jpg", kind: .image),
                                      FeedAttachment(id: "att:m1:1", name: "бриф.md", kind: .markdown)]),
            ChatMessage(id: "m2", role: "assistant", content: "Готово: тёплый закат, солнце справа, спокойная вода.",
                        model: "Nano Banana 3", arts: [FeedArt(id: "pv1", width: 1536, height: 1024)]),
            ChatMessage(id: "m3", role: "user", content: "А теперь то же самое ночью, через ComfyUI."),
            // Идущая генерация ComfyUI — плитка с процентом.
            ChatMessage(id: "m4", role: "assistant", content: "", model: "flux-dev",
                        arts: [FeedArt(id: "pv4", status: "generating", width: 1536, height: 1024, ready: false,
                                       progress: 0.42)]),
        ])
    }

    static func mediaDraft() -> [DraftAttachment] {
        var items: [DraftAttachment] = []
        if let first = try? AttachmentPrep.image(sample(warm.0, warm.1, size: CGSize(width: 300, height: 300)), name: "закат") {
            items.append(first)
        }
        items.append(DraftAttachment(name: "заметки.md", dataURL: "data:text/markdown;base64,", kind: .markdown))
        return items
    }

    static var current: PreviewScene? {
        for argument in ProcessInfo.processInfo.arguments where argument.hasPrefix("--preview=") {
            return PreviewScene(rawValue: String(argument.dropFirst("--preview=".count)))
        }
        return nil
    }

    static let user = User(id: 1, username: "demo", avatar: nil, displayName: "Демо")

    static let chats: [ChatSummary] = {
        let now = Date().timeIntervalSince1970 * 1000
        let minute = 60_000.0, hour = 60 * minute, day = 24 * hour
        return [
            ChatSummary(id: "1", title: "План поездки на выходные", pinned: true, updatedAt: now - 3 * day),
            ChatSummary(id: "7", title: "Как устроен WAL в SQLite", updatedAt: now - 2 * minute),
            ChatSummary(id: "2", title: "Разбор ошибки в скрипте резервного копирования", updatedAt: now - 5 * hour),
            ChatSummary(id: "3", title: "Идеи для обложки альбома", updatedAt: now - 1 * day - hour),
            ChatSummary(id: "4", title: "Сравнение локальных моделей", updatedAt: now - 4 * day),
            ChatSummary(id: "5", title: "Перевод письма на английский", updatedAt: now - 9 * day),
            ChatSummary(id: "6", title: "Рецепт плова", updatedAt: now - 20 * day),
            ChatSummary(id: "8", title: "Подбор видеокарты для локальных моделей", updatedAt: now - 33 * day),
            ChatSummary(id: "9", title: "Конспект статьи про RAG", updatedAt: now - 40 * day),
            ChatSummary(id: "10", title: "Тренировки на неделю", updatedAt: now - 70 * day),
        ]
    }()

    static let modelOptions: [ModelOption] = [
        ModelOption(id: "qwen4-35b-a3b", name: "Qwen4 35B-A3B", group: .local, loaded: true),
        ModelOption(id: "aistudio/gemini-helium", name: "Gemini Helium", group: .studio, loaded: false),
        ModelOption(id: "aistudio/gemini-4-carbon", name: "Gemini 4 Carbon", group: .studio, loaded: false),
        // Облачные сервисы — во «Других моделях», по разделу на сервис.
        ModelOption(id: "nvidia/qwen/qwen3.5-122b-a10b", name: HostedService.name("nvidia/qwen/qwen3.5-122b-a10b"),
                    group: .hosted, loaded: false),
        ModelOption(id: "openrouter/nvidia/nemotron-3-ultra-550b-a55b:free",
                    name: HostedService.name("openrouter/nvidia/nemotron-3-ultra-550b-a55b:free"), group: .hosted, loaded: false),
        ModelOption(id: "groq/openai/gpt-oss-120b", name: HostedService.name("groq/openai/gpt-oss-120b"),
                    group: .hosted, loaded: false),
        // Claude по API (0.17) — сервер отдаёт их последними (облачные сервисы); окно выбора само ставит их первыми.
        ModelOption(id: "claude/claude-sonnet-5-5", name: HostedService.name("claude/claude-sonnet-5-5"),
                    group: .claude, loaded: false),
        ModelOption(id: "claude/claude-opus-5-5", name: HostedService.name("claude/claude-opus-5-5"),
                    group: .claude, loaded: false),
        ModelOption(id: "claude/claude-haiku-5-5", name: HostedService.name("claude/claude-haiku-5-5"),
                    group: .claude, loaded: false),
    ]

    /// Ответ с веб-поиском: источники (обычные сайты, переадресация Google Search, база знаний)
    /// и варианты продолжения под последним ответом.
    static var sourcesFeed: [FeedMessage] {
        FeedMessage.build(from: [
            ChatMessage(json: ["id": "su1", "role": "user", "content": "Что нового в SQLite 3.50?"]),
            ChatMessage(json: [
                "id": "sa1", "role": "assistant", "model": "aistudio/gemini-helium",
                "content": "Главное в **SQLite 3.50**:\n\n- функции `json_pretty` и `jsonb_*` работают быстрее;\n- `VACUUM INTO` сжимает базу без блокировки читателей;\n- исправлены редкие ошибки планировщика запросов.\n\nДля режима WAL обновление не требует миграции.",
                "sources": [
                    ["title": "SQLite Release 3.50.0", "url": "https://www.sqlite.org/releaselog/3_50_0.html"],
                    ["title": "news.ycombinator.com", "url": "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AbC"],
                    ["title": "What's new in SQLite", "url": "https://github.com/sqlite/sqlite/blob/master/README.md"],
                    ["kind": "knowledge", "title": "Регламент резервного копирования.pdf", "site_name": "Документы по работе",
                     "heading": "Копии базы", "page": 3, "url": "knowledge://d1"],
                ] as [[String: Any]],
                "suggestions": ["Как включить WAL в Python?", "Чем VACUUM INTO лучше обычной копии?", "Нужно ли обновлять старые базы?"],
            ]),
        ])
    }

    static var live: AppModel.LiveState {
        let text = "Включается одной командой — режим сохраняется в файле базы:\n\n```python\nimport sqlite3\n\nconn = sqlite3.connect(\"app.db\")\nconn.execute(\"PRAGMA journal_mode=WAL\")\n```\n\nПосле этого рядом с базой появятся"
        var state = AppModel.LiveState()
        state.phase = "Генерация ответа…"
        state.text = text
        state.blocks = MarkdownParser.parse(text)
        return state
    }

    /// Длинные размышления первого ответа — больше двух экранов: по ним UI-тест сворачивает блок нажатием
    /// по тексту из середины (`ReasoningUITests`). В снимках блок свёрнут.
    private static let reasoning = #"""
    **Что спрашивают**
    Нужно коротко объяснить, как устроен WAL в SQLite и когда его включать. Важны суть и практический вывод, а не внутренние структуры файла.

    **С чего начать**
    Сказать, что WAL — это режим журнала. Изменения не пишутся сразу в базу, а дописываются в отдельный файл рядом с ней.

    **Как идёт запись**
    Писатель добавляет в файл -wal кадры со страницами. Основной файл базы в это время не трогается, поэтому запись последовательная и быстрая.

    **Как идёт чтение**
    Читатель запоминает, до какого кадра журнал был записан, когда чтение началось. Он видит базу на тот момент и не мешает писателю.

    **Контрольная точка**
    Время от времени кадры из журнала переносятся в основной файл. По умолчанию — когда журнал дорастает примерно до тысячи страниц.

    **Что это даёт**
    Читатели не блокируют писателя, писатель не блокирует читателей. Для приложения с фоновыми задачами это главное преимущество.

    **Чем платим**
    Рядом с базой появляются ещё два файла, -wal и -shm. Если скопировать только основной файл, свежие изменения потеряются.

    **Сетевые диски**
    На сетевых файловых системах WAL не работает: общая память для -shm там не гарантирована. Это стоит упомянуть одной строкой.

    **Когда включать**
    Почти всегда, если база локальная и к ней обращаются несколько потоков или процессов. Режим хранится в самом файле, включить достаточно один раз.

    **Когда не включать**
    Если база лежит на сетевом диске или открывается только для чтения с носителя, где нельзя создать соседние файлы.

    **Режим synchronous**
    С WAL можно поставить synchronous=NORMAL: после сбоя питания потеряются лишь последние транзакции, а целостность сохранится.

    **Копирование**
    Обязательно предупредить: открытую базу нельзя копировать как файл. Нужен backup API или VACUUM INTO.

    **Формат ответа**
    Заголовок, абзац о сути, список преимуществ, порядок работы по шагам и предупреждение о копировании в конце.

    **Проверка**
    Перечитать: нет ли лишних подробностей про формат кадров и контрольные суммы. Для короткого объяснения они не нужны.
    """#

    /// Длинная переписка сцены `longThread`: 24 вопроса «Вопрос N: …» и ответы на два-три экрана — заголовок,
    /// абзацы, списки, код, таблицы, цитата. `topic` — «wal» или «cover»: у двух сессий разный текст.
    static func longFeed(_ topic: String) -> [FeedMessage] {
        let sentences = topic == "wal" ? [
            "Журнал упреждающей записи держит изменения отдельно от основной базы до контрольной точки.",
            "Читатели берут снимок на момент начала чтения и не мешают писателю дописывать новые кадры.",
            "Контрольная точка переносит накопленные кадры в основной файл и освобождает место в журнале.",
            "Если журнал растёт без остановки, какой-то читатель слишком долго держит старый снимок.",
            "Копию открытой базы делают встроенным механизмом резервного копирования, а не копированием файла.",
            "Синхронизация NORMAL в режиме WAL безопасна: после сбоя теряются только незавершённые транзакции.",
            "На сетевых дисках WAL не работает: общей памяти индекса нужен один компьютер.",
            "Размер страницы влияет на скорость больших чтений, но менять его стоит только на новой базе.",
        ] : [
            "Обложка должна читаться в маленьком квадрате ленты, поэтому крупная форма важнее мелких деталей.",
            "Тёплый закатный свет хорошо держит настроение альбома и не спорит с названием.",
            "Название лучше ставить в верхнюю треть: внизу его закрывают кнопки плеера.",
            "Зернистость плёнки добавляет живости, но на тёмных участках её стоит приглушить.",
            "Два-три цвета палитры проще повторить на афишах, футболках и в оформлении концертов.",
            "Фотография с рук часто выглядит честнее постановочной, если в кадре есть движение.",
            "Шрифт с засечками делает обложку спокойнее, гротеск — резче и современнее.",
            "Перед печатью обложку проверяют в оттенках серого: так видно, держится ли композиция.",
        ]
        func paragraph(_ seed: Int, _ count: Int) -> String {
            (0..<count).map { sentences[(seed + $0 * 3) % sentences.count] }.joined(separator: " ")
        }
        var raw: [ChatMessage] = []
        for number in 1...24 {
            raw.append(ChatMessage(id: "\(topic)-q\(number)", role: "user",
                                   content: "Вопрос \(number): " + paragraph(number, 1 + number % 3)))
            var parts = ["## Часть \(number)", paragraph(number, 5), paragraph(number + 1, 4)]
            if number % 2 == 0 {
                parts.append((1...5).map { "- " + sentences[($0 + number) % sentences.count] }.joined(separator: "\n"))
            }
            if number % 3 == 0 {
                parts.append("```python\nimport sqlite3\n\nconn = sqlite3.connect(\"app.db\")\n"
                    + "conn.execute(\"PRAGMA journal_mode=WAL\")\nfor row in conn.execute(\"SELECT name FROM sqlite_master\"):\n"
                    + "    print(row)\n```")
            }
            if number % 4 == 0 {
                parts.append("| Вариант | Плюс | Минус |\n|---|---|---|\n| Первый | проще | медленнее |\n| Второй | быстрее | сложнее |")
            }
            parts.append(paragraph(number + 2, 6))
            parts.append("> " + sentences[number % sentences.count])
            raw.append(ChatMessage(id: "\(topic)-a\(number)", role: "assistant", content: parts.joined(separator: "\n\n"),
                                   model: "gemma-3-27b"))
        }
        return FeedMessage.build(from: raw)
    }

    /// Сцена `math`: формулы модели (LaTeX) в тексте, отдельной строкой, в списке и таблице; цена — не формула.
    static let mathFeed: [FeedMessage] = FeedMessage.build(from: [
        ChatMessage(id: "m1", role: "user", content: "Что такое тёмная энергия?"),
        ChatMessage(id: "m2", role: "assistant", content: #"""
        В модели ($\Lambda$CDM) это **космологическая постоянная** ($\Lambda$). Энергия покоя — $E = mc^2$, плотность — $\rho_{\text{вак}} = \frac{\Lambda c^2}{8\pi G}$. Телескоп стоит $10 млрд, а не $5.

        Уравнение Фридмана:

        $$
        \left(\frac{\dot a}{a}\right)^2 = \frac{8\pi G}{3}\rho - \frac{kc^2}{a^2} + \frac{\Lambda c^2}{3}
        $$

        - сумма: $$\sum_{i=1}^{n} x_i^2 \geq 0$$
        - предел температуры: $T \to 2{,}7\,\text{K}$

        \[ x_{1,2} = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}, \qquad \int_0^\infty e^{-x}\,dx = 1 \]

        $$f(x) = \begin{cases} x^2, & x \ge 0 \\ -x, & x < 0 \end{cases} \qquad A = \begin{pmatrix} 1 & 0 \\ 0 & 1 \end{pmatrix}$$

        | Величина | Формула |
        |---|---|
        | Модуль | $|x| \le 1$ |
        | Сила | $F = G\frac{m_1 m_2}{r^2}$ |
        """#, model: "gemma-3-27b"),
    ])

    static let feed: [FeedMessage] = FeedMessage.build(from: [
        ChatMessage(id: "a", role: "user", content: "Объясни коротко, как устроен WAL в SQLite и когда его включать."),
        ChatMessage(id: "b", role: "assistant", content: #"""
        ## Журнал упреждающей записи

        В режиме **WAL** изменения сначала дописываются в отдельный файл `app.db-wal`, а основная база меняется позже — при *контрольной точке*. Подробнее — в [документации SQLite](https://sqlite.org/wal.html).

        Что это даёт:

        - читатели не блокируют писателя, а писатель — читателей;
        - запись быстрее: это последовательное дописывание в конец файла;
          без случайных обращений к диску;
        - после сбоя база восстанавливается по журналу.

        Порядок работы:

        1. Писатель добавляет кадры в WAL.
        2. Читатели видят снимок на момент начала чтения.
        3. Контрольная точка переносит кадры в основной файл.

        > Файл базы нельзя копировать «как есть», пока она открыта: часть данных лежит в журнале.
        """#, model: "gemma-3-27b", reasoning: reasoning),
        ChatMessage(id: "c", role: "user", content: "Покажи, как включить, и сравни с обычным журналом.", attachments: [FeedAttachment(id: "att:c:0", name: "schema.sql", kind: .file)]),
        ChatMessage(id: "d", role: "assistant", content: #"""
        Включается одной командой — режим сохраняется в файле базы:

        ```python
        import sqlite3

        conn = sqlite3.connect("app.db")
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")  # быстрее, для WAL это безопасно
        ```

        ### Сравнение

        | Свойство | DELETE (обычный) | WAL |
        |---|---|---|
        | Чтение во время записи | нет | да |
        | Скорость записи | ниже | выше |
        | Файлов на диске | 1–2 | 3 (`-wal`, `-shm`) |
        | Сетевые диски | работает | не поддерживается |

        ---

        Для локального приложения с одним писателем WAL — почти всегда верный выбор.
        """#, model: "gemma-3-27b"),
    ])
}
