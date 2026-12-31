import SwiftUI

/// Спрашивает лимиты подписки, пока вид на экране, а во время работы — ещё раз каждые пять минут и в конце.
struct AgentLimitsWatch: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        let source = AgentLimits.subscription(agent.status?.provider), busy = agent.busy
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: "\(source ?? "")|\(busy)") {
                guard let source else { return }
                repeat {
                    await agent.usage.ask(source, from: model)
                    guard busy else { return }
                    try? await Task.sleep(for: .seconds(300))
                } while !Task.isCancelled
            }
    }
}

private extension AgentLimitRow {
    var tint: Color { percent >= 95 ? Theme.danger : percent >= 80 ? Theme.wave : Theme.muted }
}

/// Раздел «Контекста».
struct AgentLimitsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        let rows = AgentLimits.subscription(agent.status?.provider).flatMap { agent.usage.rows[$0] } ?? []
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionCaption(text: "Лимиты подписки")
                SettingsCard {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { CardDivider() }
                        line(row)
                    }
                }
            }
        }
    }

    private func line(_ row: AgentLimitRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.name).foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Text("\(row.percent)%").monospacedDigit().foregroundStyle(row.percent >= 80 ? row.tint : Theme.ink)
            }
            .font(.system(size: RowMetrics.text))
            Capsule().fill(Theme.fillActive)
                .frame(height: 4)
                .overlay {
                    GeometryReader { box in
                        Capsule().fill(row.tint).frame(width: box.size.width * CGFloat(row.percent) / 100)
                    }
                }
                .animation(.smooth(duration: 0.36), value: row.percent)
            if let resets = row.resets {
                Text(resets).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 12)
    }
}

/// «5 ч 11% · Неделя 16%» у заголовка моделей подписки.
struct AgentLimitsTag: View {
    @Environment(AppModel.self) private var model
    let source: String

    var body: some View {
        let rows = model.agent.usage.rows[source] ?? []
        ZStack {
            if !rows.isEmpty {
                Text(AgentLimitRow.short(rows))
                    .font(.system(size: TextSize.caption).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .padding(.trailing, 20)
            }
        }
        .task {
            guard let source = AgentLimits.subscription(source) else { return }
            await model.agent.usage.ask(source, from: model)
        }
    }
}

/// Лимит, который скоро остановит работу, — строкой над полем.
struct AgentLimitLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        let rows = AgentLimits.subscription(agent.status?.provider).flatMap { agent.usage.rows[$0] } ?? []
        if agent.connected, let row = AgentLimits.tight(rows) {
            Text(row.words)
                .font(.system(size: TextSize.caption).monospacedDigit())
                .foregroundStyle(row.percent >= 95 ? Theme.danger : Theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .transition(.opacity)
                .accessibilityIdentifier("agent.limit")
        }
    }
}
