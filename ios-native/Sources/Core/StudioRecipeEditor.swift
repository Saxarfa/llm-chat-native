import Foundation

extension StudioDraft {
    /// Настройки в том виде, в каком их хранит пресет (`recipeValues` сайта): стороны — из формата, сила CLIP — числом,
    /// поля FLUX 3 Klein — только у него.
    func recipe(seed: String) -> StudioDraft {
        var result = self
        let (w, h) = dimensions
        result.width = String(w)
        result.height = String(h)
        result.seed = seed
        result.loras = loras.map { StudioLora(name: $0.name, strength: $0.strength, strengthClip: $0.clip) }
        if !StudioModels.isKlein(model) {
            result.upsample = false
            result.references = []
            result.boxes = []
        }
        if !StudioModels.hasFastMode(model) { result.fast = false }
        return result
    }
}

extension StudioRecipe {
    /// Настройки студии уже не те, что в пресете.
    func differs(from current: StudioDraft) -> Bool {
        current.recipe(seed: draft.seed == "-1" ? "-1" : current.seed) != draft.recipe(seed: draft.seed)
    }
}

/// Окно пресета: сохранить текущие настройки, обновить ими пресет или переименовать его. Настройки — снимок
/// на момент открытия: пока вводится название, другое устройство может поменять черновик.
struct StudioRecipeEditor {
    enum Mode: String { case create, update, rename }

    static let nameLimit = 100

    let mode: Mode
    /// Номер нового пресета выбирает телефон: повтор после потерянного ответа не создаст второй такой же.
    let id: String
    let recipe: StudioRecipe?
    let draft: StudioDraft
    var name: String
    var fixed: Bool
    var seed: String

    init(mode: Mode, draft: StudioDraft, recipe: StudioRecipe? = nil) {
        self.mode = mode
        self.draft = draft
        self.recipe = recipe
        let stored = recipe?.draft.seed ?? "-1"
        id = mode == .create ? UUID().uuidString.lowercased() : recipe?.id ?? ""
        name = mode == .create ? "" : recipe?.name ?? ""
        fixed = mode == .update && stored != "-1"
        seed = (Int(draft.seed) ?? -1) >= 0 ? draft.seed : stored == "-1" ? "" : stored
    }

    var title: String {
        switch mode {
        case .create: return "Сохранить пресет"
        case .update: return "Обновить пресет"
        case .rename: return "Переименовать пресет"
        }
    }

    var action: String { mode == .update ? "Обновить" : "Сохранить" }
    var done: String {
        switch mode {
        case .create: return "Пресет сохранён"
        case .update: return "Пресет обновлён"
        case .rename: return "Пресет переименован"
        }
    }
    var savesValues: Bool { mode != .rename }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Что сохранится.
    var values: StudioDraft { draft.recipe(seed: fixed ? seed : "-1") }

    var problem: String? {
        guard savesValues else { return nil }
        if draft.model.isEmpty || draft.sampler.isEmpty { return "Выберите модель и семплер." }
        if let problem = draft.recipe(seed: "-1").problem(models: nil) { return problem }
        if fixed {
            let digits = !seed.isEmpty && seed.count <= 16 && seed.allSatisfy { $0.isASCII && $0.isNumber }
            guard digits, let number = Int(seed), number <= 9_007_199_254_740_991 else {
                return "Введите целый seed от 0 до 9007199254740991."
            }
        }
        return nil
    }

    var canSave: Bool { !trimmedName.isEmpty && problem == nil }

    /// Тело `POST /api/images/recipes` или `PATCH /api/images/recipes/{id}`.
    var body: [String: Any] {
        var result: [String: Any] = ["name": trimmedName]
        if mode == .create { result["id"] = id } else { result["version"] = recipe?.version ?? 1 }
        if savesValues { result["values"] = values.values }
        return result
    }
}
