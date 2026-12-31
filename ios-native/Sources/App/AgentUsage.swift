import Foundation
import Observation

/// Лимиты подписок для всех, кто их показывает: сервер спрашивают не чаще раза в минуту. Перенос `agentUsage.ts`.
@MainActor
@Observable
final class AgentUsage {
    private(set) var rows: [String: [AgentLimitRow]] = [:]
    @ObservationIgnored private var told: [String: Date] = [:]
    @ObservationIgnored private var asking: [String: Task<Void, Never>] = [:]

    private static let fresh: TimeInterval = 60

    /// Ответ модели ChatGPT сам говорит о лимитах: новее не спросить.
    func keep(_ next: [AgentLimitRow], of source: String) {
        told[source] = Date()
        if rows[source] != next { rows[source] = next }
    }

    func ask(_ source: String, from app: AppModel) async {
        if let at = told[source], Date().timeIntervalSince(at) < Self.fresh { return }
        if let running = asking[source] { return await running.value }
        guard app.preview == nil, !app.offline, let api = app.api else { return }
        // Свежий ответ идёт секунды: ради него запускается программа. Прежний сервер отдаёт сразу и помечает `stale`.
        let task = Task { [weak self] in
            for now in ["&now=1", ""] {
                guard let json = try? await api.json("/api/agent/limits?of=" + source + now, timeout: 90),
                      let self, !Task.isCancelled else { return }
                if let raw = json["limits"], !(raw is NSNull) { self.keep(AgentLimits.rows(raw, of: source), of: source) }
                guard json["stale"] as? Bool == true else { return }
            }
        }
        asking[source] = task
        await task.value
        if asking[source] == task { asking[source] = nil }
    }

    func reset() {
        asking.values.forEach { $0.cancel() }
        asking = [:]
        told = [:]
        rows = [:]
    }
}
