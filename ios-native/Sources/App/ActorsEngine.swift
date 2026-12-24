import Foundation

/// Актёры и пресеты: список, запуск в новой сессии, правка — как `Workspace.tsx` и `startPreset` сайта.
extension AppModel {
    /// Актёр открытой (или новой) сессии: его имя и приветствие. Со сменой модели он уходит.
    var activeActor: (name: String, greeting: String)? {
        let preset = ChatConfig.dict(activeOverrides["workspacePreset"])
        guard ChatConfig.text(preset["model_id"]) == activeModelID, let name = ChatConfig.text(preset["name"]) else { return nil }
        return (name, ChatConfig.text(preset["greeting"]) ?? "")
    }

    func loadActors() async throws -> [ActorPreset] {
        guard preview == nil else {
            return [["id": "a1", "name": "Редактор", "description": "Правит тексты и объясняет правки", "model_id": "qwen4-35b-a3b"],
                    ["id": "a2", "name": "Капитан Немо", "description": "Рассказывает о море", "model_id": "qwen4-35b-a3b"]].compactMap(ActorPreset.init(json:))
        }
        guard !offline, let api else { throw APIError.unreachable }
        let json = try await api.json("/api/workspace/presets")
        return ((json["presets"] as? [[String: Any]]) ?? []).compactMap(ActorPreset.init(json:))
    }

    /// Новая сессия с актёром.
    func start(_ actor: ActorPreset) {
        if incognito { incognito = false }
        activeChatID = nil
        draftModel = actor.modelID
        draftOverrides = actor.overrides
        panelChoices[""] = nil
        screen = .chat
        Haptics.tap()
    }

    /// Сохраняет пресет: без номера — новый. Чужую правку сервер не даёт затереть (409).
    func saveActor(_ actor: ActorPreset) async throws -> ActorPreset {
        guard !offline, let api else { throw APIError.unreachable }
        var body = actor.payload(tab: "ios")
        let fresh = actor.id.isEmpty
        if !fresh { body["version"] = actor.version }
        do {
            let json = try await api.json(fresh ? "/api/workspace/presets" : "/api/workspace/presets/\(APIClient.pathSafe(actor.id))",
                                          method: fresh ? "POST" : "PUT", body: body, timeout: 60)
            guard let saved = ActorPreset(json: ChatConfig.dict(json["preset"])) else {
                throw APIError(status: 0, message: "Сервер не вернул сохранённый пресет.")
            }
            return saved
        } catch let error as APIError where error.status == 409 {
            throw APIError(status: 409, message: "Пресет уже изменён на другом устройстве. Сохраните правки отдельной копией.")
        }
    }

    func deleteActor(_ actor: ActorPreset) async throws {
        guard !offline, let api else { throw APIError.unreachable }
        _ = try await api.json("/api/workspace/presets/\(APIClient.pathSafe(actor.id))?version=\(actor.version)&source_tab=ios", method: "DELETE")
    }
}
