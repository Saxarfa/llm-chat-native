import Foundation

struct SlashCommand: Equatable, Identifiable {
    let name: String
    let label: String
    let argument: String
    let skill: Bool

    init(_ name: String, _ label: String, argument: String = "", skill: Bool = false) {
        self.name = name
        self.label = label
        self.argument = argument
        self.skill = skill
    }

    var id: String { "/" + name + (argument.isEmpty ? "" : " " + argument) }

    static let chat = [
        SlashCommand("new", "Новый чат"), SlashCommand("model", "Выбрать модель"),
        SlashCommand("context", "Контекст"), SlashCommand("compact", "Сжать контекст"),
        SlashCommand("tools", "Инструменты"), SlashCommand("studio", "Студия"),
        SlashCommand("agent", "Агент")
    ]

    static func agent(_ status: AgentStatus?, skills: [SlashCommand]) -> [SlashCommand] {
        var list = [
            SlashCommand("new", "Новая сессия"), SlashCommand("clear", "Очистить контекст"),
            SlashCommand("name", "Переименовать сессию"), SlashCommand("fork", "Новая ветка"),
            SlashCommand("tree", "Дерево сессии"), SlashCommand("context", "Контекст"),
            SlashCommand("compact", "Сжать контекст"), SlashCommand("copy", "Скопировать ответ"),
            SlashCommand("export", "Сохранить разговор"), SlashCommand("model", "Выбрать модель"),
            SlashCommand("thinking", "Уровень рассуждений")
        ]
        for skill in skills where !list.contains(where: { $0.name == skill.name }) { list.append(skill) }
        for model in status?.models ?? [] {
            list.append(SlashCommand("model", "Модель", argument: model))
        }
        for level in status?.efforts ?? [] {
            list.append(SlashCommand("thinking", AgentText.efforts[level] ?? level, argument: level))
        }
        return list
    }

    static func suggestions(_ text: String, from list: [SlashCommand]) -> [SlashCommand] {
        guard text.first == "/", !text.contains("\n") else { return [] }
        return list.filter { $0.id.lowercased().hasPrefix(text.lowercased()) }
    }

    /// Только известная команда в начале строки. Пути и фрагменты кода остаются текстом.
    static func parse(_ text: String, from list: [SlashCommand]) -> SlashCommand? {
        guard text.first == "/" else { return nil }
        let words = text.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let word = words.first, let action = list.first(where: { $0.name == word.lowercased() }) else { return nil }
        let argument = words.dropFirst().first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        if argument.isEmpty { return action }
        if action.skill || ["compact", "name", "model", "thinking"].contains(action.name) {
            return SlashCommand(action.name, action.label, argument: argument, skill: action.skill)
        }
        return nil
    }
}
