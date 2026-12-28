import Foundation

/// Память и базы знаний аккаунта — те же запросы, что у сайта
/// (`MemorySettings.tsx`, `KnowledgeSettings.tsx`). Ошибки бросаются: их показывает окно.
extension AppModel {
    // MARK: - Память

    func memory() async throws -> MemorySnapshot {
        if preview != nil { return PreviewScene.memorySample }
        guard let api else { throw APIError.unreachable }
        return MemorySnapshot(json: try await api.json("/api/memory"))
    }

    func saveMemorySettings(enabled: Bool, autoSave: Bool, version: Int) async throws -> MemorySnapshot {
        guard let api else { throw APIError.unreachable }
        let json = try await api.json("/api/memory/settings", method: "PUT",
                                      body: ["enabled": enabled, "auto_save": autoSave, "version": version])
        return MemorySnapshot(json: json)
    }

    func memoryPresets() async throws -> [Choice] {
        if preview != nil { return [] }
        guard let api else { throw APIError.unreachable }
        let result = try await api.json("/api/workspace/presets")
        return (result["presets"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let id = raw["id"] as? String, let name = raw["name"] as? String else { return nil }
            return Choice(id, name)
        }
    }

    func addMemory(_ text: String, scope: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/memory", method: "POST", body: ["text": text, "scope": scope])
    }

    func updateMemory(_ fact: MemoryFact, text: String, scope: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/memory/\(APIClient.pathSafe(fact.id))", method: "PUT",
                               body: ["text": text, "scope": scope, "version": fact.version])
    }

    func deleteMemory(_ fact: MemoryFact) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/memory/\(APIClient.pathSafe(fact.id))?version=\(fact.version)", method: "DELETE")
    }

    // MARK: - Базы знаний

    /// Обновляет `knowledgeLibraries`; `false` — не удалось (список остаётся прежним).
    @discardableResult
    func loadLibraries() async -> Bool {
        if preview != nil {
            knowledgeLibraries = PreviewScene.libraries
            return true
        }
        guard let api, let json = try? await api.json("/api/knowledge/libraries") else { return false }
        let fresh = ((json["libraries"] as? [[String: Any]]) ?? []).compactMap(KnowledgeLibrary.init(json:))
        if fresh != knowledgeLibraries { knowledgeLibraries = fresh }
        return true
    }

    func createLibrary(_ name: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/knowledge/libraries", method: "POST", body: ["name": name, "description": ""])
        await loadLibraries()
    }

    func renameLibrary(_ library: KnowledgeLibrary, to name: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/knowledge/libraries/\(APIClient.pathSafe(library.id))", method: "PUT",
                               body: ["name": name, "description": library.description, "version": library.version])
        await loadLibraries()
    }

    func deleteLibrary(_ library: KnowledgeLibrary) async throws {
        guard let api else { throw APIError.unreachable }
        let path = "/api/knowledge/libraries/\(APIClient.pathSafe(library.id))"
        _ = try await api.json(path + "?version=\(library.version)", method: "DELETE")
        knowledgeUndo = KnowledgeUndo(path: path + "/restore", title: "База удалена")
        await loadLibraries()
    }

    func documents(in library: KnowledgeLibrary) async throws -> [KnowledgeDocument] {
        if preview != nil { return PreviewScene.documents }
        guard let api else { throw APIError.unreachable }
        let json = try await api.json("/api/knowledge/libraries/\(APIClient.pathSafe(library.id))/documents")
        return ((json["documents"] as? [[String: Any]]) ?? []).compactMap(KnowledgeDocument.init(json:))
    }

    func findExcerpts(_ query: String, in library: KnowledgeLibrary) async throws -> [KnowledgeExcerpt] {
        guard let api else { throw APIError.unreachable }
        let body: [String: Any] = ["query": query, "collections": [library.id]]
        let json = try await api.json("/api/knowledge/search", method: "POST", body: body, timeout: 120)
        return KnowledgeExcerpt.list(json["results"])
    }

    func documentPage(_ document: KnowledgeDocument, offset: Int) async throws -> KnowledgePage {
        guard let api else { throw APIError.unreachable }
        let json = try await api.json("/api/knowledge/documents/\(APIClient.pathSafe(document.id))?offset=\(offset)")
        guard let page = KnowledgePage(json: json, for: document, offset: offset) else {
            throw APIError(status: 409, message: "Документ изменился. Откройте его заново.")
        }
        return page
    }

    func documentText(_ document: KnowledgeDocument) async throws -> String {
        guard let api else { throw APIError.unreachable }
        let json = try await api.json("/api/knowledge/documents/\(APIClient.pathSafe(document.id))/text")
        guard let text = json["text"] as? String else { throw APIError(status: 0, message: "Не удалось прочитать документ.") }
        return text
    }

    func updateDocument(_ document: KnowledgeDocument, title: String, text: String) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/knowledge/documents/\(APIClient.pathSafe(document.id))", method: "PUT",
                               body: ["title": title, "text": text, "version": document.version])
        await loadLibraries()
    }

    /// Загружает файл из «Файлов» (PDF, DOCX, TXT, Markdown, до 20 МБ). `true` — такой файл уже был в базе.
    func uploadDocument(_ url: URL, to library: KnowledgeLibrary) async throws -> Bool {
        guard let api else { throw APIError.unreachable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        guard ["pdf", "docx", "txt", "md", "markdown"].contains(url.pathExtension.lowercased()) else {
            throw APIError(status: 0, message: "Выберите PDF, DOCX, TXT или Markdown.")
        }
        let limit = 20 * 1024 * 1024
        let data = try await Task.detached(priority: .userInitiated) { () -> Data? in
            // Размер — до чтения: большой файл в память не берётся.
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { return nil }
            return try Data(contentsOf: url)
        }.value
        guard let data, data.count <= limit else { throw APIError(status: 0, message: "Максимум 20 МБ на файл.") }
        let path = "/api/knowledge/libraries/\(APIClient.pathSafe(library.id))/upload?filename=\(APIClient.pathSafe(name))"
        let answer = try await api.upload(path, data: data, contentType: "application/octet-stream")
        await loadLibraries()
        return (answer["duplicate"] as? Bool) == true
    }

    func addNote(title: String, text: String, to library: KnowledgeLibrary) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/knowledge/libraries/\(APIClient.pathSafe(library.id))/notes", method: "POST",
                               body: ["title": title, "text": text])
        await loadLibraries()
    }

    func deleteDocument(_ document: KnowledgeDocument) async throws {
        guard let api else { throw APIError.unreachable }
        let path = "/api/knowledge/documents/\(APIClient.pathSafe(document.id))"
        _ = try await api.json(path + "?version=\(document.version)", method: "DELETE")
        knowledgeUndo = KnowledgeUndo(path: path + "/restore", title: "Документ удалён")
        await loadLibraries()
    }

    func retryDocument(_ document: KnowledgeDocument) async throws {
        guard let api else { throw APIError.unreachable }
        _ = try await api.json("/api/knowledge/documents/\(APIClient.pathSafe(document.id))/retry", method: "POST")
    }

    // MARK: - Базы знаний в чате

    var activeKnowledge: KnowledgeSelection {
        KnowledgeSelection(activeOverrides["knowledge"])
    }

    func saveKnowledge(_ selection: KnowledgeSelection) async {
        var all = activeOverrides
        all["knowledge"] = selection.json
        await saveOverrides(all)
    }
}

struct KnowledgeText: Identifiable {
    let document: KnowledgeDocument
    let text: String
    var id: String { document.id }
}

extension AppModel {
    /// /text не отдаёт номер версии. Запрашиваем его по обе стороны чтения, как currentNoteVersion сайта.
    func currentKnowledgeText(_ document: KnowledgeDocument) async throws -> KnowledgeText {
        let current = try await documentPage(document, offset: 0).document
        guard !current.working else { throw APIError(status: 409, message: "Дождитесь обработки документа.") }
        let text = try await documentText(current)
        let latest = try await documentPage(current, offset: 0).document
        guard latest.version == current.version, !latest.working else {
            throw APIError(status: 409, message: "Документ снова изменился. Загрузите текущую версию ещё раз.")
        }
        return KnowledgeText(document: latest, text: text)
    }
}
