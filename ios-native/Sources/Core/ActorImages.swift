import Foundation

/// «Картинки» актёра: чем и как рисует его сессия (`presetImageSettings` в `workspacePresets.ts`).
struct ActorImages: Equatable {
    static let sizes: [Choice] = StudioFormat.all.map { Choice($0.value, "\($0.name) · \($0.width) × \($0.height)") } + [Choice("custom", "Свой размер")]

    var model: String
    var sampler: String
    var negative: String
    var width: Int
    var height: Int
    var steps: Int
    var cfg: Double
    var seed: Int
    var loras: [StudioLora]

    init(_ values: [String: Any]) {
        let model = ChatConfig.text(values["model"]) ?? "anima_baseV10.safetensors"
        self.model = model
        sampler = ChatConfig.text(values["sampler"]) ?? "er_sde"
        negative = values["negative"] as? String ?? ""
        let size = (values["size"] as? String ?? "").split(separator: "x").compactMap { Int($0) }
        let wide = size.count == 2 ? size[0] : StudioValue.int(values["width"]) ?? 0
        let high = size.count == 2 ? size[1] : StudioValue.int(values["height"]) ?? 0
        width = wide > 0 ? wide : 1024
        height = high > 0 ? high : 1024
        steps = StudioValue.int(values["steps"]) ?? 30
        cfg = StudioValue.double(values["cfg"]) ?? 4
        seed = StudioValue.int(values["seed"]) ?? -1
        loras = values["loras"] is [Any] ? StudioLora.list(values["loras"]) : Self.usualLoras(model)
    }

    /// `defaultImageLoras`.
    static func usualLoras(_ model: String) -> [StudioLora] {
        guard model != "MiaoMiao_Harem_Anima_v1.6.safetensors", StudioModels.engine(model) == "anima" else { return [] }
        return [StudioLora(name: "silvana-style-AB10-01.safetensors", strengthClip: nil)]
    }

    var json: [String: Any] {
        ["source": "local", "model": model, "sampler": sampler, "negative": negative, "width": width, "height": height,
         "steps": steps, "cfg": cfg, "seed": seed, "loras": loras.map(\.json)] as [String: Any]
    }

    var size: String { "\(width)x\(height)" }

    /// Причина, по которой сохранить нельзя (`validatePreset`).
    var problem: String? {
        let step = StudioModels.alignment(model)
        if ![width, height].allSatisfy({ (256...4096).contains($0) && $0 % step == 0 }) {
            return "Ширина и высота — от 256 до 4 096 пикселей, кратные \(step)."
        }
        if !(1...80).contains(steps) { return "Количество шагов — целое число от 1 до 80." }
        if !(0...20).contains(cfg) { return "CFG должен быть от 0 до 20." }
        if seed < -1 || seed > 9_007_199_254_740_991 { return "Seed — целое число от −1 до 9 007 199 254 740 991." }
        if negative.utf16.count > 16_000 { return "Негативный промпт должен быть не длиннее 16 000 символов." }
        return nil
    }
}

extension ActorPreset {
    var images: ActorImages {
        get { ActorImages(imageSettings) }
        set { imageSettings = newValue.json }
    }
}
