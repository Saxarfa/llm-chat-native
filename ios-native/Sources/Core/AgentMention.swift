import Foundation

/// Файл проекта через «@» в поле «Агента». Перенос `mentionAt`, `mentionName` и `putMention` сайта, менять вместе с ним.
/// Места считаются в UTF-16, как их отдаёт поле ввода.
enum AgentMention {
    struct Spot: Equatable {
        let start: Int
        let query: String
    }

    /// Слово с «@», которое набирают у курсора.
    static func at(_ text: String, _ caret: Int) -> Spot? {
        let all = text as NSString
        guard caret > 0, caret <= all.length else { return nil }
        let head = all.substring(to: caret)
        guard let mark = head.lastIndex(of: "@") else { return nil }
        let query = head[head.index(after: mark)...]
        guard !query.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return nil }
        // Знак внутри слова — почта, а не файл.
        guard mark == head.startIndex || head[head.index(before: mark)].isWhitespace else { return nil }
        return Spot(start: head[..<mark].utf16.count, query: String(query))
    }

    /// Имя и папка найденного; папка кончается на «/».
    static func name(_ path: String) -> (name: String, place: String) {
        let folder = path.hasSuffix("/")
        let bare = folder ? String(path.dropLast()) : path
        guard let cut = bare.lastIndex(of: "/") else { return (path, "") }
        return (String(bare[bare.index(after: cut)...]) + (folder ? "/" : ""), String(bare[..<cut]))
    }

    /// Текст, в котором слово у курсора заменено путём, и новое место курсора.
    static func put(_ text: String, _ caret: Int, _ path: String) -> (text: String, caret: Int) {
        guard let spot = at(text, caret) else { return (text, caret) }
        let all = text as NSString
        let name = path.contains(where: \.isWhitespace) ? "@\"\(path)\"" : "@" + path
        let rest = all.substring(from: caret)
        return (all.substring(to: spot.start) + name + (rest.hasPrefix(" ") ? "" : " ") + rest, spot.start + name.utf16.count + 1)
    }
}
