import Foundation

/// Пресеты настроек студии — перенос `StudioRecipes.tsx`. Менять вместе с сайтом.
extension StudioModel {
    var recipe: StudioRecipe? { recipes.first { $0.id == recipeID } }

    /// Применённый пресет с тех пор изменён.
    var recipeChanged: Bool { recipe?.differs(from: draft) == true }

    /// Пока студия на экране: пресеты меняют и на сайте.
    func pollRecipes() async {
        guard app?.preview == nil else { return }
        while !Task.isCancelled {
            await loadRecipes()
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    func loadRecipes() async {
        guard app?.preview == nil, !recipeBusy, let api = app?.api else { return }
        recipesRevision += 1
        let revision = recipesRevision
        do {
            let result = try await api.json("/api/images/recipes", timeout: 20)
            guard revision == recipesRevision else { return }
            let list = ((result["recipes"] as? [Any]) ?? []).compactMap(StudioRecipe.init(json:))
            if list != recipes { recipes = list }
            recipesReady = true
            recipesError = nil
        } catch is CancellationError {
        } catch {
            guard revision == recipesRevision else { return }
            recipesError = "Не удалось загрузить пресеты."
        }
    }

    /// Все значения пресета, а не только отличия: у другого движка сервер подставил бы вместо них его прежний профиль.
    func applyRecipe(_ recipe: StudioRecipe) async {
        guard !recipeBusy else { return }
        let owner = session
        recipeBusy = true
        error = nil
        Haptics.tap()
        do {
            try await applySaved(recipe.draft.values, title: "Применён пресет «\(recipe.name)»")
            guard owner == session else { return }
            recipeID = recipe.id
        } catch {
            guard owner == session else { return }
            self.error = (error as? APIError)?.message ?? "Не удалось применить пресет. Повторите попытку."
            Haptics.error()
        }
        recipeBusy = false
    }

    func saveRecipe(_ editor: StudioRecipeEditor) async throws {
        guard !recipeBusy else { throw APIError(status: 0, message: "Дождитесь завершения сохранения.") }
        guard !editor.trimmedName.isEmpty else { throw APIError(status: 0, message: "Введите название пресета.") }
        if let problem = editor.problem { throw APIError(status: 0, message: problem) }
        let path = "/api/images/recipes" + (editor.mode == .create ? "" : "/" + APIClient.pathSafe(editor.id))
        try await changeRecipes { api in
            var saved: Any?
            if let api {
                saved = try await api.json(path, method: editor.mode == .create ? "POST" : "PATCH", body: editor.body)["recipe"]
            } else {
                saved = ["id": editor.id, "name": editor.trimmedName, "version": 1,
                         "values": (editor.savesValues ? editor.values : editor.recipe?.draft ?? editor.draft).values] as [String: Any]
            }
            return {
                if let recipe = StudioRecipe(json: saved) {
                    self.recipes = [recipe] + self.recipes.filter { $0.id != recipe.id }
                    self.recipeID = recipe.id
                }
                self.show(editor.done)
            }
        }
    }

    func deleteRecipe(_ recipe: StudioRecipe) async {
        guard !recipeBusy else { return }
        error = nil
        do {
            try await changeRecipes { api in
                _ = try await api?.json("/api/images/recipes/\(APIClient.pathSafe(recipe.id))?version=\(recipe.version)", method: "DELETE")
                return {
                    self.recipes.removeAll { $0.id == recipe.id }
                    if self.recipeID == recipe.id { self.recipeID = nil }
                    self.show("Пресет удалён")
                }
            }
        } catch {
            self.error = (error as? APIError)?.message ?? "Не удалось удалить пресет. Повторите попытку."
            Haptics.error()
        }
    }

    /// Одна правка списка: опрос, начатый до неё, отбрасывается, а после — и удачи, и отказа — список читается заново:
    /// при отказе «уже изменён» пресет на телефоне устарел.
    private func changeRecipes(_ work: (APIClient?) async throws -> () -> Void) async throws {
        let preview = app?.preview != nil
        let api = app?.api
        guard preview || api != nil else { throw APIError.unreachable }
        let owner = session
        recipeBusy = true
        recipesRevision += 1
        defer {
            if owner == session {
                recipeBusy = false
                Task { await loadRecipes() }
            }
        }
        let apply = try await work(preview ? nil : api)
        if owner == session { apply() }
    }
}
