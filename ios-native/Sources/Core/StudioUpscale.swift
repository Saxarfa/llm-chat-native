import Foundation

/// Апскейл арта (`ArtUpscaler.tsx`): модели ComfyUI и пределы размера — `/api/images/upscalers`.
struct StudioUpscale: Equatable {
    struct Model: Identifiable, Equatable {
        let id: String
        let name: String
        let about: String
    }

    var models: [Model]
    var maxSide: Int
    var maxPixels: Int
    var maxNativePixels: Int

    init(json: [String: Any]) {
        models = ((json["models"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            return Model(id: id, name: item["name"] as? String ?? id, about: item["description"] as? String ?? "")
        }
        maxSide = StudioValue.int(json["max_side"]) ?? 0
        maxPixels = StudioValue.int(json["max_pixels"]) ?? 0
        maxNativePixels = StudioValue.int(json["max_native_pixels"]) ?? 0
    }

    /// Модель всегда увеличивает вчетверо, поэтому третий предел от масштаба не зависит.
    func fits(_ art: StudioJob, _ scale: Int) -> Bool {
        let pixels = art.width * art.height
        return max(art.width, art.height) * scale <= maxSide && pixels * scale * scale <= maxPixels && pixels * 16 <= maxNativePixels
    }

    /// Уже начатое или готовое увеличение этого арта.
    static func existing(of art: String, in jobs: [StudioJob]) -> StudioJob? {
        let derived = jobs.filter { $0.operation == "upscale" && $0.sourceID == art }
        return derived.first(where: \.isActive) ?? derived.first { $0.status == "done" }
    }

    static func phase(_ job: StudioJob) -> String {
        job.status == "queued" ? "Ожидаю видеопамять" : job.status == "preparing" ? "Подготавливаю модель" : "Увеличиваю арт"
    }
}
