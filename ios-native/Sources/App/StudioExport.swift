import Foundation
import Photos

/// Отмеченные арты — в «Фото» или в «Поделиться». Сайт собирает ZIP, но на iPhone архив пришлось бы распаковывать
/// в «Файлах»; исходные файлы по одному сохраняют и настройки генерации внутри.
extension StudioModel {
    /// `true` — сохранены все. Отмена задачи останавливает после текущего арта.
    @discardableResult
    func saveToPhotos(_ picked: [StudioJob]) async -> Bool {
        guard export == nil, let app, !picked.isEmpty else { return false }
        error = nil
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            error = "Разрешите доступ к «Фото» в настройках iPhone."
            Haptics.error()
            return false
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
            return false
        }
        return finish(result.failed, failure: "Не удалось сохранить артов: ", success: "Сохранено в «Фото» · \(result.items.count)")
    }

    @discardableResult
    func share(_ picked: [StudioJob]) async -> Bool {
        guard export == nil, let app, !picked.isEmpty else { return false }
        error = nil
        let result = await each(picked, title: "Готовлю арты:") { await app.artFileURL($0.id) }
        guard !result.cancelled else { return false }
        if !result.items.isEmpty { ChatShare.present(items: result.items) }
        return finish(result.failed, failure: "Не удалось загрузить артов: ", success: nil)
    }

    private func finish(_ failed: Int, failure: String, success: String?) -> Bool {
        if failed > 0 {
            error = failure + "\(failed)."
            Haptics.error()
            return false
        }
        if let success {
            Haptics.success()
            show(success)
        }
        return true
    }

    /// По одному: оригиналы крупные, вместе они не поместились бы в память.
    private func each<Item>(_ picked: [StudioJob], title: String,
                            _ work: (StudioJob) async -> Item?) async -> (items: [Item], failed: Int, cancelled: Bool) {
        let owner = session
        export = StudioExport(title: title, total: picked.count)
        defer { if owner == session { export = nil } }
        var items: [Item] = []
        for (index, job) in picked.enumerated() {
            guard !Task.isCancelled, owner == session else { return (items, 0, true) }
            export?.done = index
            if let item = await work(job) { items.append(item) }
        }
        let cancelled = owner != session || (Task.isCancelled && items.count < picked.count)
        return (items, cancelled ? 0 : picked.count - items.count, cancelled)
    }
}
