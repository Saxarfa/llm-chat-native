import Foundation

/// Удалённая база или документ: сервер хранит их и возвращает по этому адресу.
struct KnowledgeUndo: Equatable {
    let path: String
    let title: String
}

/// Модели ПК, меню моделей, базы знаний и резервная копия — то, что раньше настраивал только сайт.
extension AppModel {
    // MARK: - Модели ПК

    func loadRuntime() async -> ModelRuntime? {
        guard preview == nil, !offline, let api, let json = try? await api.json("/api/models/runtime", timeout: 15) else { return nil }
        return ModelRuntime(json: json)
    }

    /// `load`, `unload` или новый размер контекста. Возвращает начатое действие.
    func runRuntime(_ model: String, action: String, context: Int? = nil, expected: Int? = nil) async throws -> ModelRuntime.Operation? {
        guard !offline, let api else { throw APIError.unreachable }
        var body: [String: Any] = ["action": action]
        if let context { body["context"] = context }
        if let expected { body["expected_context"] = expected }
        let json = try await api.json("/api/models/runtime/\(APIClient.pathSafe(model))", method: "POST", body: body, timeout: 60)
        return ModelRuntime.operation(json["operation"])
    }

    /// Чекпоинты ComfyUI — для «Генератора изображений». Первый — выбранный на ПК: он и встаёт на пустое место.
    func imageCheckpoints() async -> [String] {
        guard preview == nil, !offline, let api, let json = try? await api.json("/api/images/config?source=local", timeout: 15) else { return [] }
        let list = json["models"] as? [String] ?? []
        guard let chosen = json["model"] as? String, list.contains(chosen) else { return list }
        return [chosen] + list.filter { $0 != chosen }
    }

    // MARK: - Меню моделей

    var pickerPreferences: ModelPickerPreferences { ModelPickerPreferences(settings.shared["modelPicker"]) }

    /// Модели аккаунта в порядке меню, вместе со скрытыми.
    var arrangedModels: [ModelOption] { pickerPreferences.arranged(models) }

    func setModelShown(_ id: String, _ shown: Bool) async {
        _ = await saveShared(["modelPicker": pickerPreferences.showing(id, shown, among: models)])
    }

    func saveModelOrder(_ ids: [String]) async {
        _ = await saveShared(["modelPicker": pickerPreferences.ordering(ids)])
    }

    // MARK: - Базы знаний

    func restoreKnowledge() async throws {
        guard let undo = knowledgeUndo, let api else { return }
        _ = try await api.json(undo.path, method: "POST", body: [:])
        knowledgeUndo = nil
        await loadLibraries()
        knowledgeRevision += 1
    }

    // MARK: - Резервная копия

    /// Файл копии: вся переписка аккаунта и общие настройки без ключей доступа.
    func exportArchive() async throws -> URL {
        guard !offline, let api else { throw APIError.unreachable }
        let json = try await api.json("/api/chats/export", timeout: 180)
        let chats = json["chats"] ?? [Any](), settings = settings
        // Вся переписка — десятки мегабайт: копия собирается и пишется вне главного потока.
        return try await Task.detached(priority: .userInitiated) {
            let data = try ChatArchive.make(chats: chats, settings: settings)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("llm-chat-backup.json")
            try data.write(to: url, options: .atomic)
            return url
        }.value
    }

    /// Восстанавливает копию. Возвращает, сколько сессий добавлено.
    func importArchive(_ archive: ChatArchive.Parsed) async throws -> Int {
        guard !offline, let api else { throw APIError.unreachable }
        let json = try await api.json("/api/archive/import", method: "POST", body: ChatArchive.body(archive, current: settings), timeout: 180)
        guard json["ok"] as? Bool == true, let count = (json["imported"] as? NSNumber)?.intValue else {
            throw APIError(status: 0, message: "Не удалось восстановить копию. Попробуйте ещё раз.")
        }
        await loadSettings()
        await refreshChats()
        return count
    }
}
