import Foundation

/// Библиотека LoRA: карточки и свои наборы — перенос `LoraLibrary.tsx`. Менять вместе с сайтом.
extension StudioModel {
    static let loraTextLimit = 1500
    static let triggersLimit = 1000
    static let setNameLimit = 60

    /// Карточка LoRA; пока своей нет — из описания ComfyUI, как на сайте.
    func note(_ name: String) -> LoraNote {
        if let note = loraNotes[name] { return note }
        let entry = catalog.first { $0.name == name }
        return LoraNote(name: name, description: entry?.description ?? "", triggers: entry?.triggers ?? "")
    }

    func toggleLoraFavorite(_ name: String) async {
        Haptics.tap()
        var next = note(name)
        next.favorite.toggle()
        lorasError = nil
        do {
            try await saveLoraNote(next)
        } catch {
            lorasError = (error as? APIError)?.message ?? "Не удалось изменить избранное."
            Haptics.error()
        }
    }

    func saveLoraNote(_ note: LoraNote) async throws {
        try await changeLibrary { api in
            let answer = try await api?.json("/api/lora-library/notes", method: "PUT", body: note.json, timeout: 30)
            let saved = LoraNote(json: answer?["note"]) ?? note
            return {
                self.loraNotes[saved.name] = saved
                // Строка остаётся на месте: избранное поднимется при следующем обновлении списка.
                if let index = self.catalog.firstIndex(where: { $0.name == saved.name }) { self.catalog[index] = LoraEntry(note: saved) }
            }
        }
    }

    /// Выбранные LoRA с их силой — под одним названием, для движка текущего чекпоинта.
    func saveLoraSet(name: String) async throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw APIError(status: 0, message: "Укажите название набора.") }
        let loras = draft.loras
        guard !loras.isEmpty else { throw APIError(status: 0, message: "Выберите хотя бы одну LoRA.") }
        let engine = StudioModels.engine(draft.model)
        try await changeLibrary { api in
            let answer = try await api?.json("/api/lora-library/sets", method: "POST",
                                             body: ["name": title, "architecture": engine, "loras": loras.map(\.json)])
            let saved = LoraSet(json: answer?["set"]) ?? LoraSet(id: UUID().uuidString, name: title, architecture: engine, loras: loras)
            return { self.loraSets.insert(saved, at: 0) }
        }
    }

    func deleteLoraSet(_ set: LoraSet) async throws {
        try await changeLibrary { api in
            _ = try await api?.json("/api/lora-library/sets/\(APIClient.pathSafe(set.id))", method: "DELETE")
            return { self.loraSets.removeAll { $0.id == set.id } }
        }
    }

    private func changeLibrary(_ work: (APIClient?) async throws -> () -> Void) async throws {
        let preview = app?.preview != nil
        let api = app?.api
        guard preview || api != nil else { throw APIError.unreachable }
        guard libraryReady else { throw APIError(status: 0, message: "Библиотека LoRA не загружена. Обновите список и повторите.") }
        guard !libraryBusy else { throw APIError(status: 0, message: "Дождитесь завершения сохранения.") }
        let owner = session
        libraryBusy = true
        libraryRevision += 1
        defer { if owner == session { libraryBusy = false } }
        let apply = try await work(preview ? nil : api)
        guard owner == session else { return }
        // Список, запрошенный во время записи, мог прочитать прежние карточки.
        libraryRevision += 1
        apply()
    }
}
