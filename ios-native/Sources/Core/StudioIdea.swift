import Foundation

/// Рисунки и подписи берутся из тех же ресурсов, что в мобильной Студии сайта.
struct StudioIdea: Decodable, Identifiable {
    let id: String
    let title: String
    let caption: String
    let prompt: String

    static let all: [StudioIdea] = {
        guard let url = Bundle.main.url(forResource: "StudioIdeas", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([StudioIdea].self, from: data) else { return [] }
        return items
    }()

    static var initial: StudioIdea? { all.dropFirst(all.count / 2).first }

    /// Длинная протяжка и короткий взмах перелистывают ровно одну карточку.
    static func page(after index: Int, translation: CGFloat, projected: CGFloat, step: CGFloat) -> Int {
        guard step > 0, all.indices.contains(index) else { return index }
        let distance = abs(translation) >= step * 0.34 ? translation : projected
        if distance <= -step * 0.34 { return min(index + 1, all.count - 1) }
        if distance >= step * 0.34 { return max(index - 1, 0) }
        return index
    }

    /// Если места мало или идея уже вставлена, открываем редактор с исходным текстом.
    func adding(to draft: String) -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(prompt) else { return nil }
        let separator = draft.last?.isNewline == true ? "" : "\n"
        let result = text.isEmpty ? prompt : draft + separator + prompt
        return result.utf16.count <= 16000 ? result : nil
    }
}
