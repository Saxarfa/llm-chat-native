import Foundation

/// Расчёт нижней панели разделов: какая вкладка и какая строка меню под пальцем. Координаты экрана.
/// Размеры — с записи приложения Claude 27.12.2026.
struct SectionLayout: Equatable {
    static let rowHeight: CGFloat = 48
    static let menuPadding: CGFloat = 8
    /// От середины панели до низа меню.
    static let menuGap: CGFloat = 34
    static let menuWidth: CGFloat = 302
    static let margin: CGFloat = 20
    /// Выше панели на столько палец ещё ведёт по вкладкам, дальше выбор отменяется.
    static let reach: CGFloat = 70

    let bar: CGRect
    let count: Int
    let screen: CGFloat

    var stride: CGFloat { bar.width / CGFloat(max(1, count)) }

    func center(_ index: Int) -> CGFloat { bar.minX + stride * (CGFloat(index) + 0.5) }

    func index(_ x: CGFloat) -> Int { min(max(Int(((x - bar.minX) / max(stride, 1)).rounded(.down)), 0), max(0, count - 1)) }

    /// Середина плашки: она идёт за пальцем, но с панели не съезжает.
    func plate(_ x: CGFloat) -> CGFloat { min(max(x, center(0) - 6), center(max(0, count - 1)) + 6) }

    func reaches(_ point: CGPoint) -> Bool {
        point.y > bar.minY - Self.reach && point.y < bar.maxY + 60 && point.x > bar.minX - 30 && point.x < bar.maxX + 30
    }

    /// Меню стоит над своей вкладкой, но не ближе `margin` к краю экрана.
    func menu(_ index: Int, rows: Int) -> CGRect {
        let width = min(Self.menuWidth, screen - 2 * Self.margin)
        let height = CGFloat(rows) * Self.rowHeight + 2 * Self.menuPadding
        let x = min(max(center(index) - width / 2, Self.margin), screen - Self.margin - width)
        return CGRect(x: x, y: bar.midY - Self.menuGap - height, width: width, height: height)
    }

    func row(_ point: CGPoint, in menu: CGRect, rows: Int) -> Int? {
        guard point.x > menu.minX - 12, point.x < menu.maxX + 12 else { return nil }
        let index = Int(((point.y - menu.minY - Self.menuPadding) / Self.rowHeight).rounded(.down))
        return (0..<rows).contains(index) ? index : nil
    }
}
