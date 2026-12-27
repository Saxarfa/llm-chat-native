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

/// Цикл фаз Selene. После ответа светлая часть дорастает до полной луны.
struct MoonIndicator: View {
    var size: CGFloat = 24
    var active = true
    static let collapse: Double = 0.32
    @Environment(\.motionLayer) private var layer
    private var paused: Bool { layer.paused }
    @State private var stop: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: paused || (!active && stop == nil))) { clock in
            let now = clock.date
            let phase = (stop ?? now).timeIntervalSinceReferenceDate * 2 * Double.pi / 3.6
            let progress = stop.map { min(1, max(0, now.timeIntervalSince($0) / Self.collapse)) } ?? 1
            let light = active ? 0.5 - 0.5 * cos(phase) : 1 - (0.5 + 0.5 * cos(phase)) * pow(1 - progress, 2)
            LunarDisc(light: light, waxing: sin(phase) >= 0)
                .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
        .onChange(of: active) { _, running in stop = running ? nil : Date() }
        .task(id: active) {
            guard !active, stop != nil else { return }
            try? await Task.sleep(for: .seconds(Self.collapse))
            if !Task.isCancelled { stop = nil }
        }
    }
}

/// Та же сетка морей, что у TodayMoon на сайте. Край тени — полуэллипс.
struct LunarDisc: View {
    let light: Double
    var waxing = true
    var body: some View {
        Canvas { ctx, size in
            let d = min(size.width, size.height)
            let r = d / 2
            let disk = Path(ellipseIn: CGRect(x: 0, y: 0, width: d, height: d))
            ctx.fill(disk, with: .color(Theme.moon.opacity(0.24)))
            let k = CGFloat(1 - 2 * min(1, max(0, light)))
            let side: CGFloat = waxing ? 1 : -1
            var lit = Path()
            lit.move(to: CGPoint(x: r, y: 0))
            func half(_ width: CGFloat, from y: CGFloat, to end: CGFloat) {
                let x = r + side * width * r * 4 / 3
                lit.addCurve(to: CGPoint(x: r, y: end), control1: CGPoint(x: x, y: y), control2: CGPoint(x: x, y: end))
            }
            half(1, from: 0, to: d)
            half(k, from: d, to: 0)
            lit.closeSubpath()
            ctx.clip(to: disk)
            ctx.fill(lit, with: .color(Theme.moon))
            let seas: [(CGFloat, CGFloat, CGFloat)] = [(36,33,14), (62,60,10), (34,68,7), (68,28,6)]
            for (x,y,a) in seas {
                let area = CGRect(x: (x-a)*d/100, y: (y-a)*d/100, width: a*d/50, height: a*d/50)
                ctx.fill(Path(ellipseIn: area), with: .color(Theme.canvas.opacity(0.18)))
            }
        }
        .aspectRatio(1, contentMode: .fit)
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
