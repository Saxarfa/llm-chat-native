import Foundation

/// Сравнение двух артов (`ArtComparison.tsx`): какие арты рядом, общий масштаб и различия параметров.
struct StudioComparison: Equatable {
    private(set) var a: StudioJob
    private(set) var b: StudioJob
    /// Какой из двух заменит выбор в ленте.
    var replacesB = true

    /// К апскейлу — его оригинал, иначе — сосед показанного арта.
    init?(jobs: [StudioJob], initial: String?) {
        guard jobs.count > 1 else { return nil }
        let index = jobs.firstIndex { $0.id == initial } ?? 0
        a = jobs[index]
        let source = jobs[index].sourceID
        b = jobs.first { $0.id == source && $0.id != jobs[index].id } ?? (index + 1 < jobs.count ? jobs[index + 1] : jobs[0])
    }

    /// Из чего выбирать пару: выдача на сцене, а если в ней один арт, — он и недавние.
    static func choice(scene: [StudioJob], recent: [StudioJob]) -> [StudioJob] {
        guard scene.count < 2 else { return scene }
        return scene + recent.filter { job in !scene.contains { $0.id == job.id } }
    }

    var active: StudioJob { replacesB ? b : a }

    /// `false` — выбран тот же арт. Выбор второго из пары меняет арты местами.
    mutating func select(_ job: StudioJob) -> Bool {
        guard job.id != active.id else { return false }
        if job.id == (replacesB ? a : b).id { swapArts() } else if replacesB { b = job } else { a = job }
        return true
    }

    mutating func swapArts() { (a, b) = (b, a) }

    /// Как поставить два арта «рядом»: друг под другом, если так они крупнее (альбомные на узком экране).
    static func stacked(ratio: Double, in size: CGSize, gap: Double) -> Bool {
        guard ratio > 0 else { return false }
        let columns = min(Double(size.width - gap) / 2, Double(size.height) * ratio)
        let rows = min(Double(size.width), Double(size.height - gap) / 2 * ratio)
        return rows > columns
    }

    struct Row: Identifiable, Equatable {
        let label: String
        let a: String
        let b: String
        var id: String { label }
        var different: Bool { a != b }
    }

    var rows: [Row] {
        func text(_ value: String?) -> String { value?.isEmpty == false ? value! : "—" }
        func number(_ value: Double?) -> String { text(StudioValue.text(value)) }
        func whole(_ value: Int?) -> String { value.map(String.init) ?? "—" }
        func loras(_ job: StudioJob) -> String {
            guard let list = job.loras else { return "—" }
            if list.isEmpty { return "Нет" }
            return list.map { lora in
                StudioModels.loraName(lora.name) + " · " + number(lora.strength)
                    + (lora.strengthClip.map { " / CLIP " + number($0) } ?? "")
            }.sorted().joined(separator: "\n")
        }
        var specs: [(String, (StudioJob) -> String)] = [
            ("Модель", { $0.model.isEmpty ? "—" : StudioModels.name($0.model) }),
            ("Размер", { "\($0.width) × \($0.height)" }),
            ("Seed", { whole($0.seed) }),
            ("Шаги", { $0.operation == "upscale" ? "—" : whole($0.steps) }),
            ("CFG", { number($0.cfg) }),
            ("Семплер", { text($0.sampler) }),
            ("Scheduler", { text($0.scheduler) }),
            ("Denoise", { number($0.denoise) }),
            ("LoRA", loras),
            ("Промпт", { text($0.prompt) }),
            ("Негативный промпт", { text($0.negative) }),
        ]
        if a.fast || b.fast { specs.append(("Режим", { $0.fast ? "Быстрый" : "Обычный" })) }
        if a.operation == "upscale" || b.operation == "upscale" {
            specs.append(("Апскейл", { job in
                job.operation == "upscale" ? "\(whole(job.upscaleScale))× · \(text(job.upscaleModel))" : "Нет"
            }))
        }
        return specs.map { Row(label: $0.0, a: $0.1(a), b: $0.1(b)) }
    }
}

/// Общий масштаб и сдвиг обоих артов. Сдвиг — в долях поля, от его центра.
struct StudioCompareView: Equatable {
    static let maxZoom = 8.0

    private(set) var zoom = 1.0
    private(set) var x = 0.0
    private(set) var y = 0.0

    /// Точка под пальцами остаётся на месте; `point` — от центра поля в его долях.
    func zoomed(to value: Double, at point: CGPoint = .zero) -> StudioCompareView {
        var next = self
        next.zoom = min(Self.maxZoom, max(1, value))
        let ratio = next.zoom / zoom
        next.x = point.x - (point.x - x) * ratio
        next.y = point.y - (point.y - y) * ratio
        return next.bounded
    }

    func panned(dx: Double, dy: Double) -> StudioCompareView {
        var next = self
        next.x += dx
        next.y += dy
        return next.bounded
    }

    /// Край арта не отходит от края поля.
    private var bounded: StudioCompareView {
        let edge = (zoom - 1) / 2
        var next = self
        next.x = min(edge, max(-edge, x))
        next.y = min(edge, max(-edge, y))
        return next
    }
}
