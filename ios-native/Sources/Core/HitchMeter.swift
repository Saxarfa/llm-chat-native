#if DEBUG
import QuartzCore
import SwiftUI

/// Замер рывков для UI-тестов (`--measure-hitches`, только Debug, в IPA не попадает). После каждой отметки (`mark`)
/// секунду считаются кадры: сколько пришло, самый долгий промежуток между ними и сумма задержек сверх обычного кадра.
/// Итог — строкой на отметку в `report`; тест читает его через невидимый элемент `perf.report` (`HitchReport`).
@MainActor
@Observable
final class HitchMeter {
    static let shared = HitchMeter()
    nonisolated static let enabled = ProcessInfo.processInfo.arguments.contains("--measure-hitches")

    private(set) var report = ""
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var proxy: Proxy?
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var windows: [Window] = []
    @ObservationIgnored private var lines: [String] = []

    private struct Window {
        let name: String
        let start: CFTimeInterval
        var frames = 0
        var longest: Double = 0
        var excess: Double = 0
        var big: [String] = []
    }

    /// Начать окно замера; `name` — что случилось (вход в сессию, подгрузка ранних сообщений).
    func mark(_ name: String) {
        guard Self.enabled else { return }
        let now = CACurrentMediaTime()
        windows.append(Window(name: name, start: now))
        guard link == nil else { return }
        let proxy = Proxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(Proxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.proxy = proxy
        self.link = link
        last = now
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let gap = (now - last) * 1000
        last = now
        let frame = max((link.targetTimestamp - link.timestamp) * 1000, 4)
        for index in windows.indices {
            windows[index].frames += 1
            windows[index].longest = max(windows[index].longest, gap)
            if gap > frame * 1.5 {
                windows[index].excess += gap - frame
                windows[index].big.append("\(Int(gap))@\(Int((now - windows[index].start) * 1000))")
            }
        }
        let finished = windows.filter { now - $0.start > 1 }
        guard !finished.isEmpty else { return }
        windows.removeAll { now - $0.start > 1 }
        for window in finished {
            lines.append("\(window.name) frames=\(window.frames) max=\(Int(window.longest)) excess=\(Int(window.excess)) "
                + "big=[\(window.big.joined(separator: " "))]")
        }
        report = lines.joined(separator: "\n")
        if windows.isEmpty {
            link.invalidate()
            self.link = nil
            self.proxy = nil
        }
    }

    /// CADisplayLink держит цель сильной ссылкой — посредник, чтобы не держать сам замер.
    private final class Proxy: NSObject {
        weak var owner: HitchMeter?

        init(owner: HitchMeter) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { owner?.tick(link) }
        }
    }
}

/// Невидимая строка с итогом замера — её читает UI-тест.
struct HitchReport: View {
    var body: some View {
        let report = HitchMeter.shared.report
        Text(report.isEmpty ? "-" : report)
            .font(.system(size: 2))
            .foregroundStyle(Color.clear)
            .frame(width: 2, height: 2)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityIdentifier("perf.report")
    }
}
#endif
