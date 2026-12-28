import Foundation
import Photos

/// Отмеченные арты — в «Фото» или в «Поделиться». Сайт собирает ZIP, но на iPhone архив пришлось бы распаковывать
/// в «Файлах»; исходные файлы по одному сохраняют и настройки генерации внутри.
extension StudioModel {
    /// Возвращает арты, которые ещё не сохранены: повтор берёт только их, иначе снимки в «Фото» задвоятся.
    /// Отмена задачи останавливает после текущего арта.
    func saveToPhotos(_ picked: [StudioJob]) async -> Set<String> {
        let all = Set(picked.map(\.id))
        guard export == nil, let app, !picked.isEmpty else { return all }
        error = nil
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            error = "Разрешите доступ к «Фото» в настройках iPhone."
            Haptics.error()
            return all
        }
        let result = await each(picked, title: "Сохраняю арты:") { job -> Bool? in
            guard let file = await app.artFile(job.id), !Task.isCancelled else { return nil }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: file, options: nil)
                }
                return true
            } catch { return nil }
        }
        if result.cancelled {
            // Уже сохранённое в «Фото» остаётся, поэтому об этом сказано и после отмены.
            if !result.items.isEmpty { show("Сохранено в «Фото» · \(result.items.count) из \(picked.count)") }
            return result.left
        }
        finish(result.left.count, failure: "Не удалось сохранить артов: ", success: "Сохранено в «Фото» · \(result.items.count)")
        return result.left
    }

    /// «Поделиться» при отказе повторяется целиком: уходит один набор файлов.
    func share(_ picked: [StudioJob]) async -> Set<String> {
        let all = Set(picked.map(\.id))
        guard export == nil, let app, !picked.isEmpty else { return all }
        error = nil
        let result = await each(picked, title: "Готовлю арты:") { await app.artFileURL($0.id) }
        guard !result.cancelled else { return all }
        if !result.items.isEmpty { ChatShare.present(items: result.items) }
        finish(result.left.count, failure: "Не удалось загрузить артов: ", success: nil)
        return result.left.isEmpty ? [] : all
    }

    private func finish(_ failed: Int, failure: String, success: String?) {
        if failed > 0 {
            error = failure + "\(failed)."
            Haptics.error()
        } else if let success {
            Haptics.success()
            show(success)
        }
    }

    /// По одному: оригиналы крупные, вместе они не поместились бы в память.
    func each<Item>(_ picked: [StudioJob], title: String,
                    _ work: (StudioJob) async -> Item?) async -> (items: [Item], left: Set<String>, cancelled: Bool) {
        let owner = session
        export = StudioExport(title: title, total: picked.count)
        defer { if owner == session { export = nil } }
        var items: [Item] = []
        var left = Set(picked.map(\.id))
        for (index, job) in picked.enumerated() {
            guard !Task.isCancelled, owner == session else { return (items, left, true) }
            export?.done = index
            if let item = await work(job) {
                items.append(item)
                left.remove(job.id)
            }
        }
        return (items, left, owner != session || (Task.isCancelled && !left.isEmpty))
    }
}
