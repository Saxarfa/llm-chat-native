import Foundation
import UIKit

/// Референсы, рамки и расширение промпта FLUX 3 Klein — перенос `ImageStudio.tsx` и `StudioKleinReferences.tsx`.
extension StudioModel {
    var klein: Bool { StudioModels.isKlein(draft.model) }

    /// Почему расширение промпта недоступно; `nil` — доступно.
    var upsamplerBlock: String? {
        if config?.upsampler != true { return "Апсэмплер Qwen3.5-9B не установлен в ComfyUI" }
        return StudioKlein.hasTags(draft.prompt) ? "Отключено при тегах <ref_image_N> / <obj_N>" : nil
    }

    var upsamplerOn: Bool { draft.upsample && upsamplerBlock == nil }

    func toggleUpsampler() {
        guard klein, ready, upsamplerBlock == nil else { return }
        edit { $0.upsample.toggle() }
    }

    /// Загрузка файлов по одному: удачные остаются, даже если следующий сервер не принял.
    func addReferences(_ files: [StudioFile]) async {
        guard klein, canReuse, !uploadingReference, !files.isEmpty, app?.preview == nil, let api = app?.api else { return }
        let room = StudioKlein.referenceLimit - draft.references.count
        let full = "Максимум референсов: \(StudioKlein.referenceLimit)."
        guard room > 0 else {
            error = full
            return
        }
        let owner = session
        uploadingReference = true
        error = nil
        defer { if owner == session { uploadingReference = false } }
        for file in files.prefix(room) {
            do {
                let picture = try StudioFile.picture(try await file.bytes())
                let answer = try await api.upload("/api/images/references", data: picture.data, contentType: picture.type)
                // За время загрузки могли выйти из аккаунта, сменить чекпоинт или добавить референс на сайте.
                guard owner == session, klein, draft.references.count < StudioKlein.referenceLimit else { return }
                guard let reference = StudioReference(json: answer) else {
                    throw APIError(status: 0, message: "Не удалось загрузить референс. Попробуйте ещё раз.")
                }
                edit { $0.references.append(reference) }
            } catch {
                guard owner == session else { return }
                self.error = (error as? APIError)?.message ?? "Не удалось загрузить референс. Попробуйте ещё раз."
                Haptics.error()
                return
            }
        }
        if files.count > room { error = full } else { Haptics.success() }
    }

    /// Готовый арт студии — без загрузки.
    func addReference(_ job: StudioJob) {
        guard klein, canReuse else { return }
        if draft.references.contains(where: { $0.source == "job" && $0.jobID == job.id }) {
            show("Уже в референсах")
        } else if draft.references.count >= StudioKlein.referenceLimit {
            show("Максимум референсов: \(StudioKlein.referenceLimit)")
        } else {
            Haptics.tap()
            edit { $0.references.append(StudioReference(art: job)) }
            show("Добавлено в референсы")
        }
    }

    func removeReference(at index: Int) {
        guard canReuse, draft.references.indices.contains(index) else { return }
        Haptics.tap()
        var next = draft.references
        next.remove(at: index)
        edit { $0.setReferences(next) }
    }

    /// Номер референса в теге — его место в списке.
    func moveReference(from index: Int, to target: Int) {
        guard canReuse, index != target, draft.references.indices.contains(index), draft.references.indices.contains(target) else { return }
        Haptics.tap()
        var next = draft.references
        next.insert(next.remove(at: index), at: target)
        edit { $0.setReferences(next) }
    }

    func setBoxes(_ boxes: [StudioBox]) {
        guard klein, canReuse, boxes != draft.boxes else { return }
        edit { $0.boxes = Array(boxes.prefix(StudioKlein.boxLimit)) }
    }

    func insertTag(_ tag: String) {
        guard canReuse else { return }
        Haptics.tap()
        edit { $0.insert(tag: tag) }
        show("В промпт добавлен тег \(tag)")
    }

    /// Картинка референса: миниатюра (320 px) или подложка поля рамок (960 px).
    func referenceImage(_ reference: StudioReference, large: Bool) async -> UIImage? {
        if reference.source == "job" {
            guard let id = reference.jobID else { return nil }
            guard large else { return await thumbnail(id) }
            guard let app else { return nil }
            return await Self.patient { try await app.loadArt(id, preview: true) }
        }
        let key = "ref:\(reference.id):" + (large ? "p" : "t")
        if let ready = ImageStore.image(key) { return ready }
        guard app?.preview == nil, let api = app?.api else { return nil }
        let path = "/api/images/references/\(APIClient.pathSafe(reference.id))?preview=true&preview_size=\(large ? 960 : 320)"
        guard let data = await Self.patient({ try await api.data(path) }) else { return nil }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let decoded = UIImage(data: data) else { return nil }
            return decoded.preparingForDisplay() ?? decoded
        }.value
        if let image { ImageStore.put(image, key: key) }
        return image
    }
}
