import SwiftUI

/// Снег живёт только на экране приветствия. Слой сугроба двигается вместе с полем ввода.
struct ComposerSnow: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            var cap = Path()
            context.translateBy(x: 0, y: 8)
            cap.move(to: CGPoint(x: 2, y: 13))
            cap.addQuadCurve(to: CGPoint(x: 27, y: -5), control: CGPoint(x: 8, y: -5))
            cap.addCurve(to: CGPoint(x: w - 27, y: -6),
                         control1: CGPoint(x: w * 0.36, y: -4),
                         control2: CGPoint(x: w * 0.64, y: -8))
            cap.addQuadCurve(to: CGPoint(x: w - 2, y: 13), control: CGPoint(x: w - 8, y: -7))
            cap.addQuadCurve(to: CGPoint(x: w - 28, y: 1), control: CGPoint(x: w - 12, y: 1))
            cap.addLine(to: CGPoint(x: 28, y: 1))
            cap.addQuadCurve(to: CGPoint(x: 2, y: 13), control: CGPoint(x: 12, y: 1))
            context.fill(cap, with: .color(.white.opacity(0.86)))
        }
        .frame(height: 24)
        .offset(y: -8)
        .accessibilityHidden(true)
    }
}

struct FallingSnow: View {
    @Environment(\.motionPaused) private var paused
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colors

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: paused || phase != .active)) { time in
            let seconds = time.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                for i in 0..<42 {
                    let seed = Double(i)
                    let cycle = 13 + Double(i % 11)
                    let position = (seconds / cycle + seed * 0.617).truncatingRemainder(dividingBy: 1)
                    let x = (seed * 0.383).truncatingRemainder(dividingBy: 1) * size.width
                    let dx = 11 * sin(seconds * 0.82 + seed)
                    let dy = position * (size.height + 10) - 5
                    let radius = 0.6 + Double(i % 5) * 0.17
                    let alpha = (0.32 + 0.08 * Double(i % 5)) * min(1, min(position, 1 - position) * 12)
                    let rect = CGRect(x: x + dx, y: dy, width: radius * 2, height: radius * 1.6)
                    let color: Color = colors == .dark ? .white : .gray
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
