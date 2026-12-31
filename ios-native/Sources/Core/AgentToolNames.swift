import Foundation

/// Как назван шаг, чей инструмент — не из харнеса: Claude Code и его серверы MCP. Перенос `agentToolNames.ts`, менять вместе с сайтом.
enum AgentToolNames {
    /// Пока шаг идёт — и когда он кончился.
    typealias Words = (now: String, done: String)

    private static let tools: [String: Words] = [
        "ToolSearch": ("Подбирает инструменты", "Подбор инструментов"), "WebFetch": ("Читает страницу", "Страница"),
        "WebSearch": ("Ищет в интернете", "Поиск в сети"), "PowerShell": ("Выполняет команду", "Команда"),
        "Skill": ("Открывает навык", "Навык"), "Task": ("Работает подагент", "Подагент"), "Agent": ("Работает подагент", "Подагент"),
        "task": ("Работает подагент", "Подагент"), "todo_write": ("Обновляет план", "План"),
        "TaskStop": ("Останавливает задачу", "Остановка задачи"), "TaskOutput": ("Читает вывод задачи", "Вывод задачи"),
        "Monitor": ("Следит за задачей", "Наблюдение"), "SendMessage": ("Пишет другому агенту", "Сообщение агенту"),
        "NotebookEdit": ("Правит блокнот", "Правка блокнота"), "AskUserQuestion": ("Задаёт вопрос", "Вопрос"),
        "mcp_resource": ("Читает руководство сервера", "Руководство сервера"), "ExitPlanMode": ("Показывает план", "План"),
        "SendUserFile": ("Отправляет файл", "Файл"), "take_files": ("Забирает файлы", "Файлы"),
    ]

    private static let browser: Words = ("Работает в браузере", "Браузер")
    private static let screen: Words = ("Работает с экраном", "Экран")
    /// Серверы, известные по имени.
    private static let servers: [String: Words] = [
        "browse": browser, "claude-in-chrome": browser, "Claude_Browser": browser, "playwright": browser,
        "computer-use": screen, "screen": screen, "terminal": ("Работает в терминале", "Терминал"),
        "visualize": ("Рисует пример", "Пример"), "SearXNG": ("Ищет в интернете", "Поиск в сети"),
    ]

    /// Что делает инструмент браузера или экрана, если это видно по его имени.
    private static let actions: [String: Words] = [
        "navigate": ("Открывает страницу", "Переход"), "preview_start": ("Открывает страницу", "Переход"),
        "get_page_text": ("Читает страницу", "Чтение страницы"), "read_page": ("Читает страницу", "Чтение страницы"),
        "find": ("Ищет на странице", "Поиск на странице"), "form_input": ("Заполняет форму", "Ввод в форму"),
        "screenshot": ("Делает снимок", "Снимок экрана"), "zoom": ("Делает снимок", "Снимок экрана"),
        "read_console_messages": ("Читает консоль", "Консоль страницы"), "read_network_requests": ("Смотрит запросы", "Запросы страницы"),
        "javascript_tool": ("Выполняет код на странице", "Код на странице"), "open_application": ("Открывает программу", "Запуск программы"),
    ]

    /// `mcp__сервер__инструмент`.
    private static func parts(_ name: String) -> (server: String, tool: String)? {
        guard name.hasPrefix("mcp__") else { return nil }
        let rest = name.dropFirst(5)
        // У имени сервера есть хотя бы один знак, у инструмента тоже.
        guard rest.count > 3, let mark = rest.dropFirst().range(of: "__"), mark.upperBound < rest.endIndex else { return nil }
        return (String(rest[..<mark.lowerBound]), String(rest[mark.upperBound...]))
    }

    private static func known(_ name: String) -> Words? {
        if let own = tools[name] { return own }
        guard let (server, tool) = parts(name), let words = servers[server] else { return nil }
        return actions[tool] ?? words
    }

    /// Незнакомый сервер говорит своими словами без знаков протокола: «notion · create page».
    static func name(_ name: String, running: Bool = false) -> String {
        if let words = known(name) { return running ? words.now : words.done }
        guard let (server, tool) = parts(name) else { return name }
        func plain(_ text: String) -> String {
            text.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        // У некоторых серверов вместо имени номер.
        return UUID(uuidString: server) != nil ? plain(tool) : plain(server) + " · " + plain(tool)
    }

    /// Чем занят идущий шаг; `nil` — инструмент незнаком.
    static func phase(_ name: String) -> String? { known(name)?.now }

    static func symbol(_ name: String) -> String? {
        guard let words = parts(name).flatMap({ servers[$0.server] }) else { return nil }
        switch words.done {
        case browser.done: return "macwindow"
        case screen.done: return "display"
        case "Терминал": return "terminal"
        case "Поиск в сети": return "globe"
        default: return nil
        }
    }
}
