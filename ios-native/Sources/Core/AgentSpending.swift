import Foundation

/// Замер контекста из журнала: сколько частей ленты было, сколько токенов занято и сколько из них прочитано из кеша.
struct AgentSample: Equatable {
    let offset: Int
    let total: Int
    var cached: Int?
}

/// Расход контекста по шагам — перенос `bucketSamples` сайта, менять вместе с ним.
enum AgentSpending {
    enum Mode: String, CaseIterable {
        case added = "Добавлено", total = "Всего", cached = "Кеш"
    }

    /// Один столбец: шаги с `from` по `to`.
    struct Bar: Equatable, Identifiable {
        let from: Int
        let to: Int
        let value: Int
        var id: Int { from }
    }

    static func bars(_ samples: [AgentSample], _ mode: Mode, most: Int) -> [Bar] {
        let series: [(step: Int, value: Int)] = samples.enumerated().compactMap { index, sample -> (step: Int, value: Int)? in
            switch mode {
            case .added: return (index + 1, index > 0 ? max(0, sample.total - samples[index - 1].total) : 0)
            case .total: return (index + 1, sample.total)
            case .cached:
                guard let cached = sample.cached else { return nil }
                return (index + 1, cached)
            }
        }
        let size = min(series.count, max(1, most))
        return (0..<size).map { place in
            let slice = series[(place * series.count / size)..<((place + 1) * series.count / size)]
            let value = mode == .added ? slice.reduce(0) { $0 + $1.value } : slice.last?.value ?? 0
            return Bar(from: slice.first?.step ?? 0, to: slice.last?.step ?? 0, value: value)
        }
    }
}
