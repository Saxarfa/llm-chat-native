import Foundation
import UIKit

/// Файл, выбранный в «Файлах» или «Фото». Байты читаются по требованию и идут на сервер как есть:
/// настройки генерации лежат в метаданных, а перекодированная картинка их теряет.
struct StudioFile {
    static let limit = 40 * 1024 * 1024

    var name = ""
    let load: () async throws -> Data

    init(name: String = "", load: @escaping () async throws -> Data) {
        self.name = name
        self.load = load
    }

    init(url: URL) {
        self.init(name: url.lastPathComponent) {
            try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Размер — до чтения: большой файл не занимает память.
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.limit { throw Self.tooLarge }
                return try Data(contentsOf: url)
            }.value
        }
    }

    static let tooLarge = APIError(status: 0, message: "Файл должен быть не больше 40 МБ.")

    func bytes() async throws -> Data {
        let data = try await load()
        guard data.count <= Self.limit else { throw Self.tooLarge }
        return data
    }

    static func contentType(_ data: Data) -> String? {
        switch ImageStore.fileExtension(data) {
        case "png": return "image/png"
        case "jpg": return "image/jpeg"
        case "webp": return "image/webp"
        default: return nil
        }
    }

    /// Референс: PNG, JPEG и WebP — как есть, снимок iPhone (HEIC) — в JPEG: другого сервер не принимает.
    static func picture(_ data: Data) throws -> (data: Data, type: String) {
        if let type = contentType(data) { return (data, type) }
        guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.95) else {
            throw APIError(status: 0, message: "Поддерживаются только изображения PNG, JPEG и WebP.")
        }
        return (jpeg, "image/jpeg")
    }
}

/// Настройки из файла арта — перенос `ImageSettingsImport.tsx`.
extension StudioModel {
    var canImport: Bool { ready && !busy && !switching && !importing }

    func importSettings(_ file: StudioFile) async {
        guard canImport else { return }
        let owner = session
        importing = true
        importNotice = nil
        let notice: StudioImportNotice
        do {
            guard app?.preview == nil, let api = app?.api else { throw APIError.unreachable }
            let data = try await file.bytes()
            let result = try await api.upload("/api/images/import-settings", data: data,
                                              contentType: StudioFile.contentType(data) ?? "application/octet-stream")
            guard owner == session else { return }
            guard let values = result["values"] as? [String: Any], !values.isEmpty else {
                throw APIError(status: 0, message: "Не удалось прочитать настройки арта. Выберите оригинальный PNG, WebP или JPG из ComfyUI.")
            }
            // Чего в файле нет, сервер берёт из профиля движка этого арта — как на сайте.
            try await applySaved(values, title: "Настройки импортированы")
            notice = StudioImportNotice(text: "Настройки импортированы", name: file.name,
                                        warnings: result["warnings"] as? [String] ?? [])
            Haptics.success()
        } catch {
            guard owner == session else { return }
            notice = StudioImportNotice(text: (error as? APIError)?.message ?? "Не удалось импортировать настройки. Попробуйте другой файл.",
                                        name: file.name, failed: true)
            Haptics.error()
        }
        guard owner == session else { return }
        importing = false
        if settingsOpen {
            importNotice = notice
        } else if notice.failed {
            // Окно уже закрыли: отказ — под «Создать». Об удаче там говорит полоса «Настройки импортированы».
            error = notice.text
        }
    }
}
