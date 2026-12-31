import Observation
import UIKit

/// Браузер харнесса на экране телефона: тот же, в котором работает модель (`AgentBrowser.tsx`). Опрос идёт, только пока
/// экран открыт. Размер страницы телефон не меняет: она одна на все окна, и ПК спорил бы с телефоном.
@MainActor
@Observable
final class AgentBrowserModel {
    private(set) var page: AgentBrowserPage?
    private(set) var picture: UIImage?
    private(set) var pages: [String]?
    private(set) var available = true
    private(set) var opening = false
    var problem: String?
    @ObservationIgnored private var queue: [AgentBrowserInput] = []
    @ObservationIgnored private var sending = false
    /// Больше вкладок харнесс не держит.
    static let mostTabs = 8

    var busy: Bool { opening || page?.loading == true }
    var blank: Bool { page?.blank ?? true }

    /// Страница, пока за ней смотрят: каждый ответ ждёт на сервере, пока что-то изменится.
    func watch(_ api: APIClient?) async {
        guard let api else { return }
        var after: Int?
        while !Task.isCancelled {
            do {
                let json = try await api.json("/api/agent/browser" + (after.map { "?after=\($0)" } ?? ""), timeout: 30)
                let next = AgentBrowserPage(json: json)
                let frame = next.blank ? nil : json["frame"] as? String
                let image = await Task.detached(priority: .userInitiated) { Self.decode(frame) }.value
                guard !Task.isCancelled else { return }
                after = next.number
                show(next, image)
            } catch {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func show(_ next: AgentBrowserPage, _ image: UIImage?) {
        if next != page { page = next }
        picture = image
    }

    private nonisolated static func decode(_ frame: String?) -> UIImage? {
        guard let frame, let data = Data(base64Encoded: frame), let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    func loadPages(_ api: APIClient?) async {
        guard let api else { return }
        do {
            let json = try await api.json("/api/agent/browser_pages", timeout: 30)
            pages = json["pages"] as? [String] ?? []
            available = json["available"] as? Bool ?? true
        } catch { tell(error) }
    }

    func act(_ api: APIClient?, _ action: String, _ more: [String: Any] = [:]) async {
        guard let api else { return }
        problem = nil
        do {
            _ = try await api.json("/api/agent/browser", method: "POST", body: more.merging(["action": action]) { _, new in new }, timeout: 60)
        } catch { tell(error) }
    }

    func open(_ api: APIClient?, _ address: String) async {
        opening = true
        await act(api, "open", ["address": address])
        opening = false
    }

    func element(_ api: APIClient?, at point: CGPoint) async -> AgentBrowserElement? {
        guard let api else { return nil }
        do {
            let json = try await api.json("/api/agent/browser_element", method: "POST", body: ["x": Double(point.x), "y": Double(point.y)], timeout: 20)
            return AgentBrowserElement(json["element"])
        } catch {
            tell(error)
            return nil
        }
    }

    /// Пока один запрос в пути, остальное копится.
    func send(_ api: APIClient?, _ input: AgentBrowserInput) {
        AgentBrowserInput.add(input, to: &queue)
        guard !sending, let api else { return }
        sending = true
        Task {
            while !queue.isEmpty {
                let batch = queue.prefix(60)
                queue.removeFirst(batch.count)
                do {
                    _ = try await api.json("/api/agent/browser", method: "POST", body: ["action": "input", "events": batch.flatMap(\.events)] as [String: Any], timeout: 60)
                } catch { tell(error) }
            }
            sending = false
        }
    }

    private func tell(_ error: Error) {
        guard !(error is CancellationError) else { return }
        problem = (error as? APIError)?.message ?? "Нет связи с компьютером."
    }

    /// Снимок для симулятора.
    func loadPreview() {
        pages = ["index.html", "docs/about.html"]
        let size = CGSize(width: 900, height: 1300)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(hex: 0xF4F1EA).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(hex: 0x2F6FDB).setFill()
            UIBezierPath(roundedRect: CGRect(x: 60, y: 260, width: 300, height: 90), cornerRadius: 20).fill()
            ("Погода" as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 90), .foregroundColor: UIColor.black])
            ("Обновить" as NSString).draw(at: CGPoint(x: 105, y: 278), withAttributes: [.font: UIFont.systemFont(ofSize: 44), .foregroundColor: UIColor.white])
        }
        show(AgentBrowserPage(json: ["running": true, "seq": 1, "url": "file:///index.html", "shown": "index.html", "back": true, "width": 900, "height": 1300,
                                     "tabs": [["id": "1", "title": "Погода", "active": true], ["id": "2", "shown": "localhost:5173/"]] as [[String: Any]]] as [String: Any]), image)
    }
}
