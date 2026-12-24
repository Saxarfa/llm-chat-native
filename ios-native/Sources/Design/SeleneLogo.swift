import SwiftUI

/// Логотип: знак и имя засечками.
struct Wordmark: View {
    var size: CGFloat = 24
    /// Появление «Восход» (приветствие нового чата): при смене false → true проводится волна,
    /// из-за неё встаёт луна, следом проступает имя. По умолчанию логотип стоит сразу.
    var shown = true

    var body: some View {
        HStack(spacing: size * 0.34) {
            SeleneMark(size: size * 1.16, shown: shown)
            Text("Selene")
                .font(Theme.display(size))
                .tracking(size * -0.01)
                .foregroundStyle(Theme.ink)
                .opacity(shown ? 1 : 0)
                .offset(x: shown ? 0 : size * -0.3)
                .animation(.spring(response: 0.5, dampingFraction: 0.9).delay(0.3), value: shown)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Selene")
    }
}

/// Знак Selene: луна над волной — тот же рисунок, что `SeleneMark` сайта и `tests/build_app_icons.py`.
struct SeleneMark: View {
    var size: CGFloat = 22
    var shown = true

    var body: some View {
        let unit = size / SeleneSea.side
        ZStack {
            Circle()
                .fill(Theme.moon)
                .frame(width: 41 * unit, height: 41 * unit)
                .position(x: 38 * unit, y: 24.5 * unit)
                // На 64 единицы ниже луна целиком под волной.
                .offset(y: shown ? 0 : 64 * unit)
                .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.75).delay(0.15), value: shown)
                .clipShape(SeleneSea(sky: true))
            SeleneSea()
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(Theme.wave, style: StrokeStyle(lineWidth: 8 * unit, lineCap: .round))
                .animation(.easeOut(duration: 0.45), value: shown)
        }
        .frame(width: size, height: size)
    }
}

/// Волна знака: один гребень и одна впадина. `sky` — всё, что выше неё: там видна луна.
/// Координаты — из рисунка сайта: поле 100×100, видимая часть с 12 до 88.
private struct SeleneSea: Shape {
    static let side: CGFloat = 76
    var sky = false

    func path(in rect: CGRect) -> Path {
        let unit = rect.width / Self.side
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 12) * unit, y: rect.minY + (y - 12) * unit)
        }
        var path = Path()
        path.move(to: point(21, 72.5))
        path.addQuadCurve(to: point(50, 72.5), control: point(35.5, 56))
        path.addQuadCurve(to: point(79, 72.5), control: point(64.5, 89))
        if sky {
            path.addLine(to: point(88, 12))
            path.addLine(to: point(12, 12))
            path.closeSubpath()
        }
        return path
    }
}
