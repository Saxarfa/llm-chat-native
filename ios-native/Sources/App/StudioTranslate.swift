import Foundation

extension StudioModel {
    /// Перевод промпта и «Переводчик» студии: один запрос, разные вид и направление.
    func translate(_ request: StudioTranslation.Request) async throws -> String {
        guard let app, app.preview == nil, let api = app.api else { throw APIError.unreachable }
        let body = request.body(settings: app.settings, serverURL: app.serverURL)
        let json = try await api.json("/api/translate", method: "POST", body: body, timeout: 185)
        guard let text = json["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw APIError(status: 0, message: "Модель вернула пустой перевод.") }
        return text
    }
}
