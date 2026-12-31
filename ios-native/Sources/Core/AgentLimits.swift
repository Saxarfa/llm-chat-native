import Foundation

/// Лимит подписки: сколько потрачено и когда он начнётся заново.
struct AgentLimitRow: Equatable {
    let name: String
    let percent: Int
    var resets: String?

    /// «Недельный лимит Opus: 86%, сброс 30 дек., 01:26».
    var words: String {
        let parts = name.components(separatedBy: " · ")
        let what = parts[0] == "Неделя" ? "Недельный лимит" : parts[0] == "Лимит" ? "Лимит" : "Лимит " + parts[0]
        return (parts.count > 1 ? what + " " + parts[1] : what) + ": \(percent)%" + (resets.map { ", " + $0 } ?? "")
    }

    /// Текст у заголовка моделей: «5 ч 11% · Неделя 16%».
    static func short(_ rows: [AgentLimitRow]) -> String { rows.map { "\($0.name) \($0.percent)%" }.joined(separator: " · ") }
}

/// Лимиты так, как их называют сами программы: ChatGPT — Codex, Claude — Claude Code. Перенос `agentLimits.ts`, менять вместе с сайтом.
enum AgentLimits {
    /// Лимиты есть только у подписок: ключ оплачивается по запросу, локальная модель бесплатна.
    static func subscription(_ provider: String?) -> String? {
        guard let provider, ["chatgpt", "claude_code"].contains(provider) else { return nil }
        return provider
    }

    static func rows(_ raw: Any?, of source: String, now: Date = Date()) -> [AgentLimitRow] {
        source == "chatgpt" ? plan(raw, now: now) : claude(raw, now: now)
    }

    /// Окна ChatGPT названы по длине, короткое первым.
    static func plan(_ raw: Any?, now: Date = Date()) -> [AgentLimitRow] {
        let limits = ChatConfig.dict(raw)
        let windows = ["primary", "secondary"].compactMap { limits[$0] as? [String: Any] }
        func minutes(_ window: [String: Any]) -> Int { AgentText.int(window["minutes"]) ?? 0 }
        return windows.sorted { minutes($0) < minutes($1) }.map { window in
            let length = minutes(window)
            let name: String
            if length == 10_080 { name = "Неделя" }
            else if length >= 1440, length % 1440 == 0 { name = "\(length / 1440) дн." }
            else if length >= 60, length % 60 == 0 { name = "\(length / 60) ч" }
            else { name = length > 0 ? "\(length) мин" : "Лимит" }
            let at = (window["resets_at"] as? NSNumber)?.doubleValue ?? 0
            return AgentLimitRow(name: name, percent: whole(window["used_percent"]),
                                 resets: at > 0 ? resets(Date(timeIntervalSince1970: at), now) : nil)
        }
    }

    private static let kinds = ["session": "5 ч", "weekly_all": "Неделя", "weekly_scoped": "Неделя"]

    /// Лимиты Claude Code: сессия, неделя и неделя отдельной модели. Начавшийся заново лимит уже не тот, о котором сообщили.
    static func claude(_ raw: Any?, now: Date = Date()) -> [AgentLimitRow] {
        (raw as? [[String: Any]] ?? []).compactMap { limit in
            let model = ChatConfig.text(limit["model"]), at = date(limit["resets_at"] as? String)
            let percent = whole(limit["percent"])
            if let at, at < now { return nil }
            // Неделя модели, которую не спрашивали, повторяет общую.
            if model != nil, (limit["percent"] as? NSNumber)?.doubleValue ?? 0 <= 0 { return nil }
            let name = [kinds[limit["kind"] as? String ?? ""] ?? "Лимит", model].compactMap { $0 }.joined(separator: " · ")
            return AgentLimitRow(name: name, percent: percent, resets: at.map { resets($0, now) })
        }
    }

    /// Тот, что остановит работу первым, — от четырёх пятых.
    static func tight(_ rows: [AgentLimitRow]) -> AgentLimitRow? {
        rows.filter { $0.percent >= 80 }.max { $0.percent < $1.percent }
    }

    private static func whole(_ raw: Any?) -> Int {
        max(0, min(100, Int(((raw as? NSNumber)?.doubleValue ?? 0).rounded())))
    }

    /// Доли секунды бывают любой длины, а разбор ждёт ровно три знака.
    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return ISO8601DateFormatter().date(from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let result = DateFormatter()
        result.locale = Locale(identifier: "ru_RU")
        result.dateFormat = format
        return result
    }

    private static let time = formatter("HH:mm")
    private static let day = formatter("d MMM")

    private static func resets(_ at: Date, _ now: Date) -> String {
        Calendar.current.isDate(at, inSameDayAs: now) ? "сброс в " + time.string(from: at) : "сброс \(day.string(from: at)), " + time.string(from: at)
    }
}
