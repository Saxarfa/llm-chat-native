import Foundation

/// История сессии с моделью телефона: варианты ответа, ветки, удаление — в том же виде, что хранит сервер
/// (`chatgen.rs`, `chatbranches.rs`), чтобы снимок на ПК ничего не потерял.
enum PhoneHistory {
    /// Что у варианта видно в самом сообщении.
    private static let fields = ["content", "reasoning", "thinkingDuration", "model", "sources", "tool_events",
                                 "generated_images", "web_images", "metrics"]

    /// Чего у варианта нет.
    private static let empty: [String: Any] = ["content": "", "reasoning": "", "thinkingDuration": NSNull(), "metrics": NSNull(),
                                               "sources": [Any](), "tool_events": [Any](), "generated_images": [Any](),
                                               "web_images": [Any](), "suggestions": [Any]()]

    static func index(of id: String, in messages: [[String: Any]]) -> Int? {
        messages.indices.first { PhoneContext.id(messages[$0], $0) == id }
    }

    /// Отпечаток переписки: по нему видно, менял ли её кто-то, кроме этого телефона.
    static func stamp(_ messages: [[String: Any]]) -> String {
        let parts = messages.enumerated().map { index, message -> String in
            let files = ((message["attachments"] as? [[String: Any]]) ?? []).map { file -> String in
                let size = ((file["dataUrl"] as? String) ?? "").utf8.count
                return "\((file["name"] as? String) ?? "")/\(size)"
            }
            let variants = (message["variants"] as? [[String: Any]])?.count ?? 0
            let shown = (message["current_variant_index"] as? NSNumber)?.intValue ?? 0
            let fields = [PhoneContext.id(message, index), (message["role"] as? String) ?? "", (message["content"] as? String) ?? "",
                          (message["reasoning"] as? String) ?? "", files.joined(separator: ","), "\(variants)", "\(shown)"]
            return fields.joined(separator: "\u{1}")
        }
        return PhoneContext.sha(parts.joined(separator: "\u{2}"))
    }

    /// Новый вариант ответа: прежний остаётся в списке вариантов.
    static func add(variant: [String: Any], to message: [String: Any], now: Int) -> [String: Any] {
        var message = message
        var variants = (message["variants"] as? [[String: Any]]) ?? []
        if variants.isEmpty {
            var first: [String: Any] = ["model": message["model"] ?? "local-model", "created_at": message["timestamp"] ?? now]
            for (key, value) in empty { first[key] = message[key] ?? value }
            // Закрытая часть ответа Nano Banana остаётся у своего варианта.
            first["nano_turn"] = turn(message)
            variants = [first]
        }
        variants.append(variant)
        message["variants"] = variants
        message["current_variant_index"] = variants.count - 1
        message["nano_turn"] = nil
        for key in fields { if let value = variant[key] { message[key] = value } }
        message["suggestions"] = [Any]()
        return message
    }

    private static func turn(_ json: [String: Any]) -> String? {
        (json["nano_turn"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Показать другой вариант. `nil` — такого нет.
    static func select(_ index: Int, in message: [String: Any]) -> [String: Any]? {
        guard let variants = message["variants"] as? [[String: Any]], variants.indices.contains(index) else { return nil }
        let chosen = variants[index]
        var message = message
        for (key, value) in empty { message[key] = chosen[key] ?? value }
        message["nano_turn"] = turn(chosen)
        if let model = chosen["model"] { message["model"] = model }
        if let stamp = chosen["timestamp"] ?? chosen["created_at"] { message["timestamp"] = stamp }
        message["current_variant_index"] = index
        return message
    }

    /// Дописанный ответ: текст меняется и в сообщении, и в показанном варианте.
    static func update(_ message: [String: Any], content: String, metrics: [String: Any]) -> [String: Any] {
        var message = message
        message["content"] = content
        message["metrics"] = metrics
        guard var variants = message["variants"] as? [[String: Any]], !variants.isEmpty else { return message }
        let index = (message["current_variant_index"] as? NSNumber)?.intValue ?? variants.count - 1
        guard variants.indices.contains(index) else { return message }
        variants[index]["content"] = content
        variants[index]["metrics"] = metrics
        message["variants"] = variants
        return message
    }

    /// Без одного сообщения: предложенные продолжения после него устарели. `nil` — сообщения нет.
    static func delete(_ id: String, from messages: [[String: Any]]) -> [[String: Any]]? {
        guard let index = index(of: id, in: messages) else { return nil }
        var messages = messages
        // Номера вместо id не должны съехать.
        for place in messages.indices { messages[place]["id"] = PhoneContext.id(messages[place], place) }
        messages.remove(at: index)
        for place in messages.indices where place >= index {
            messages[place]["suggestions"] = nil
            if let variants = messages[place]["variants"] as? [[String: Any]] {
                messages[place]["variants"] = variants.map { variant -> [String: Any] in
                    var variant = variant
                    variant["suggestions"] = nil
                    return variant
                }
            }
        }
        return messages
    }

    /// Ветки сессии на телефоне: `branches` — полные снимки, `active` — какая открыта.
    struct Tree: Equatable {
        var branches: [[String: Any]] = []
        var active = "main"

        static func == (a: Tree, b: Tree) -> Bool {
            a.active == b.active && NSArray(array: a.branches).isEqual(to: b.branches)
        }
    }

    /// Текущие сообщения записаны в открытую ветку; у сессии без веток появляется «Основная».
    static func saved(_ tree: Tree, messages: [[String: Any]], now: Int) -> Tree {
        var tree = tree
        if tree.branches.isEmpty {
            tree.branches = [["id": "main", "name": "Основная", "parent_id": NSNull(), "fork_message_id": NSNull(),
                              "created_at": now, "messages": messages]]
            tree.active = "main"
        } else if let place = tree.branches.firstIndex(where: { ($0["id"] as? String) == tree.active }) {
            tree.branches[place]["messages"] = messages
        }
        return tree
    }

    /// Новая ветка до этого сообщения включительно: остальное остаётся в прежней.
    static func fork(_ tree: Tree, messages: [[String: Any]], at id: String, now: Int) -> (tree: Tree, messages: [[String: Any]])? {
        guard let place = index(of: id, in: messages) else { return nil }
        var tree = saved(tree, messages: messages, now: now)
        let kept = Array(messages.prefix(place + 1))
        let branch = "branch_" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
        tree.branches.append(["id": branch, "name": "Ветка \(tree.branches.count)", "parent_id": tree.active, "fork_message_id": id,
                              "created_at": now, "messages": kept])
        tree.active = branch
        return (tree, kept)
    }

    static func open(_ id: String, in tree: Tree, messages: [[String: Any]], now: Int) -> (tree: Tree, messages: [[String: Any]])? {
        var tree = saved(tree, messages: messages, now: now)
        guard let target = tree.branches.first(where: { ($0["id"] as? String) == id }),
              let list = target["messages"] as? [[String: Any]] else { return nil }
        tree.active = id
        return (tree, list)
    }

    /// Убирает ветку; открытую заменяет её родитель. Последнюю убрать нельзя.
    static func remove(_ id: String, from tree: Tree, messages: [[String: Any]], now: Int) -> (tree: Tree, messages: [[String: Any]])? {
        var tree = saved(tree, messages: messages, now: now)
        guard tree.branches.count > 1, let place = tree.branches.firstIndex(where: { ($0["id"] as? String) == id }) else { return nil }
        let parent = tree.branches[place]["parent_id"] as? String
        tree.branches.remove(at: place)
        for index in tree.branches.indices where (tree.branches[index]["parent_id"] as? String) == id {
            if let parent { tree.branches[index]["parent_id"] = parent } else { tree.branches[index]["parent_id"] = NSNull() }
            tree.branches[index]["fork_message_id"] = NSNull()
        }
        if tree.active == id {
            tree.active = parent.flatMap { name in tree.branches.contains { ($0["id"] as? String) == name } ? name : nil }
                ?? (tree.branches[0]["id"] as? String) ?? "main"
        }
        let list = tree.branches.first { ($0["id"] as? String) == tree.active }?["messages"] as? [[String: Any]]
        return (tree, list ?? [])
    }
}
