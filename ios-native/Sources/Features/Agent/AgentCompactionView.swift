import SwiftUI

/// Сжатие контекста в ленте, как `AgentCompaction.tsx` на сайте: пока идёт — сцена с луной и подпись, потом черта с итогом.
/// Эта часть стоит в конце ленты; пересказ (`AgentSummary`) доигрывает сцену уже на своём месте.
struct AgentSqueezing: View {
    @Environment(AppModel.self) private var model
    /// Сжатие кончилось ничем: сцена ещё мгновение расходится.
    @State private var leaving: AgentModel.Squeeze?

    var body: some View {
        let agent = model.agent
        let now = agent.squeezing
        let shown = now ?? (agent.squeezed == nil ? leaving : nil)
        ZStack {
            if let shown {
                VStack(spacing: 0) {
                    GravityScene(phase: now == nil ? .scattered : .running, appears: Date().timeIntervalSince(shown.began) < 1)
                        .frame(height: GravityScene.height)
                    AgentSqueezeCaption(squeeze: shown)
                        .opacity(now == nil ? 0 : 1)
                        .animation(.easeOut(duration: 0.2), value: now == nil)
                }
                .id(shown.id)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("agent.squeezing")
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: now, initial: true) { old, new in
            if let new { leaving = new; return }
            guard old != nil else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                if agent.squeezing == nil { withAnimation(AgentMotion.fold) { leaving = nil } }
            }
        }
    }
}

/// «Сжимает контекст · 79 238 · 11 с».
private struct AgentSqueezeCaption: View {
    let squeeze: AgentModel.Squeeze

    var body: some View {
        TimelineView(.periodic(from: squeeze.began, by: 1)) { time in
            HStack(spacing: 6) {
                Text("Сжимает контекст").fontWeight(.medium).foregroundStyle(Theme.ink)
                if let before = squeeze.before { Text("· " + ContextSheet.format(before)) }
                Text("· " + AgentText.clock(time.date.timeIntervalSince(squeeze.began)))
            }
            .font(.system(size: TextSize.note).monospacedDigit())
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 28)
    }
}

/// Черта: всё выше неё агент помнит в пересказе, он раскрывается по нажатию.
struct AgentSummary: View {
    @Environment(AppModel.self) private var model
    let item: AgentItem
    /// Сжатие шло на глазах: его сцена доигрывает здесь.
    private let live: AgentModel.Squeeze?
    @State private var scene: Bool
    @State private var ended: Bool
    @State private var open = false

    init(item: AgentItem, live: AgentModel.Squeeze?) {
        self.item = item
        self.live = live
        _scene = State(initialValue: live != nil)
        _ended = State(initialValue: live == nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            if scene {
                GravityScene(phase: .finishing, appears: false)
                    .frame(height: GravityScene.height)
                    .transition(.opacity)
            }
            ZStack {
                line.opacity(ended ? 1 : 0)
                if !ended, let live { AgentSqueezeCaption(squeeze: live).transition(.opacity) }
            }
            if open {
                MarkdownView(blocks: model.agent.markdown(item))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
        .task {
            guard scene else { return }
            // Итог сменяет подпись вместе со вспышкой, а не раньше неё.
            try? await Task.sleep(for: .seconds(GravityScene.flash))
            withAnimation(.easeOut(duration: 0.24)) { ended = true }
            try? await Task.sleep(for: .seconds(GravityScene.rest - GravityScene.flash))
            withAnimation(AgentMotion.fold) { scene = false }
            model.agent.squeezeSeen(item.id)
        }
    }

    private var line: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            AgentMotion.unfold { open.toggle() }
        } label: {
            HStack(spacing: 12) {
                rule(from: .trailing)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { title; sizes; arrow }
                    VStack(spacing: 0) {
                        HStack(spacing: 6) { title; arrow }
                        sizes
                    }
                }
                .layoutPriority(1)
                rule(from: .leading)
            }
            .font(.system(size: TextSize.note).monospacedDigit())
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("agent.summary")
    }

    private var result: AgentCompaction { model.agent.compaction(item) }

    private var title: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.moon).frame(width: 10, height: 10)
            Text(result.auto ? "Контекст сжат автоматически" : "Контекст сжат").fontWeight(.medium).foregroundStyle(Theme.ink)
        }
    }

    @ViewBuilder private var sizes: some View {
        if let before = result.before {
            Text(result.after.map { ContextSheet.format(before) + " → " + ContextSheet.format($0) } ?? "было " + ContextSheet.format(before))
                .contentTransition(.opacity)
                .animation(AgentMotion.appear, value: result.after)
        }
    }

    private var arrow: some View {
        LineIcon("chevron.right", size: IconSize.badge)
            .foregroundStyle(Theme.subtle)
            .rotationEffect(.degrees(open ? 90 : 0))
    }

    /// Черта расходится от луны в стороны.
    private func rule(from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.clear, Theme.fillActive, Theme.fillActive], startPoint: edge == .trailing ? .leading : .trailing, endPoint: edge)
            .frame(minWidth: 16, maxWidth: .infinity)
            .frame(height: 1)
            .scaleEffect(x: ended ? 1 : 0, y: 1, anchor: edge)
            .animation(.easeOut(duration: 0.7), value: ended)
    }
}
