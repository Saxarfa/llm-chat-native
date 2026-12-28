import Foundation

/// Что значит взмах в просмотре картинки. Путь считается от признания жеста, скорость — на отрыве пальца.
enum ViewerSwipe {
    /// Смахнули вверх или вниз — закрыть. Взмах обратно отменяет, как бы далеко картинку ни увели.
    static func closes(velocity: Double, distance: Double) -> Bool {
        abs(velocity) > 900 ? velocity * distance >= 0 : abs(distance) > 100
    }

    /// Куда листать: +1 — следующий арт (палец влево), −1 — предыдущий, 0 — остаться.
    static func page(velocity: Double, distance: Double) -> Int {
        let way = abs(velocity) > 500 ? velocity : abs(distance) > 50 ? distance : 0
        return way == 0 ? 0 : way < 0 ? 1 : -1
    }

    /// Доводка до места: кривая начинается со скорости пальца и кончается точно в срок. Возвращает высоту первой опорной
    /// точки кривой (её ширина — `handle`).
    static let time = 0.26, handle = 0.3
    static func lift(way: Double, speed: Double) -> Double {
        guard abs(way) > 1 else { return 0 }
        return min(max(speed / way * time, 0) * handle, 0.9)
    }

    /// Возврат на прежнее место: пружина подхватывает скорость, даже если палец вёл дальше.
    static func pull(way: Double, speed: Double) -> Double {
        abs(way) > 1 ? min(max(speed / way, -12), 12) : 0
    }
}
