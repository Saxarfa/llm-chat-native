import SwiftUI

/// Занятость окна. При сжатии показания остаются на экране, фаза луны движется.
struct ContextMeter: View {
    let used: Int
    let capacity: Int?
    var estimated = false
    var compacting = false
    var caption: String?
    private var share: Double? {
        guard let capacity, capacity > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(capacity)))
    }

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(Theme.fillActive, lineWidth: 4)
                if let share {
                    Circle().trim(from: 0, to: share)
                        .stroke(share >= 0.85 ? Theme.danger : Theme.wave,
                                style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.smooth(duration: 0.6), value: share)
                }
                MoonIndicator(size: 45, active: compacting)
            }
            .frame(width: 68, height: 68)
            VStack(alignment: .leading, spacing: 5) {
                Text(compacting ? (caption ?? "Сжимаю контекст…") : "Занято токенов")
                    .font(.system(size: TextSize.note)).foregroundStyle(Theme.muted)
                    .contentTransition(.opacity)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text((estimated ? "≈ " : "") + ContextSheet.format(used))
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                    if let share {
                        Text(ContextSheet.percent(share))
                            .font(.system(size: TextSize.note, weight: .medium).monospacedDigit())
                            .foregroundStyle(share >= 0.85 ? Theme.danger : Theme.wave)
                            .contentTransition(.numericText())
                    }
                }
                .foregroundStyle(Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.72)
                Text(capacity.map { "из " + ContextSheet.format($0) } ?? "Лимит неизвестен")
                    .font(.system(size: TextSize.note).monospacedDigit()).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
                .fill(LinearGradient(colors: [Theme.wave.opacity(0.13), Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .animation(.smooth(duration: 0.36), value: used)
        .animation(Theme.appear, value: compacting)
    }
}

struct AgentContextSheet: View {
    @Environment(AppModel.self) private var model
    @State private var focus = ""
    @State private var clearing = false
    @State private var pending = false
    private let names = ["system": "Система", "project": "Проект", "tools": "Инструменты", "messages": "Переписка"]

    var body: some View {
        let agent = model.agent
        let locked = !agent.ready || agent.busy || agent.status?.compacting == true || pending
        VStack(spacing: 0) {
            SheetHeader(title: "Контекст")
            ScrollView {
                VStack(spacing: 14) {
                    if let state = agent.status {
                        ContextMeter(used: state.used, capacity: state.limit > 0 ? state.limit : nil,
                                     estimated: state.estimated, compacting: state.compacting || pending)
                        SettingsCard {
                            ForEach(["system", "project", "tools", "messages"], id: \.self) { key in
                                if let count = state.parts[key], count > 0 {
                                    amount(names[key] ?? key, count, estimated: true)
                                    CardDivider()
                                }
                            }
                            if state.compactAt > 0 { amount("Автосжатие", state.compactAt) }
                            if state.limit > 0 { amount("Свободно", max(0, state.limit - state.used)) }
                            if let rate = state.cacheRate { value("Из кеша", Self.percent(rate)) }
                        }
                        AgentLimitsSection()
                        AgentSpendingChart(samples: agent.samples)
                        if !state.servers.isEmpty {
                            SectionCaption(text: "Серверы MCP")
                            SettingsCard {
                                ForEach(state.servers, id: \.self) { server in
                                    Text(server).font(.system(size: TextSize.note)).foregroundStyle(Theme.ink).padding(14)
                                }
                            }
                        }
                        SettingsCard {
                            TextField("Что сохранить при сжатии", text: $focus, axis: .vertical)
                                .lineLimit(1...4)
                                .padding(.horizontal, RowMetrics.plainLeading).padding(.vertical, 14)
                                .foregroundStyle(Theme.ink)
                            CardDivider()
                            ToolRow(title: "Сжать контекст", symbol: "arrow.down.right.and.arrow.up.left") {
                                let value = focus
                                Keyboard.hide()
                                pending = true
                                Task {
                                    if await agent.compact(focus: value), focus == value { focus = "" }
                                    pending = false
                                }
                            }
                            .disabled(locked || !agent.started)
                            CardDivider()
                            ToolRow(title: "Очистить контекст", symbol: "eraser") { clearing = true }
                                .disabled(locked || !agent.started)
                        }
                    }
                    if let message = agent.problem { AgentProblem(text: message) }
                }
                .padding(.horizontal, RowMetrics.cardInset).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { AgentLimitsWatch() }
        .accessibilityIdentifier("agent.context.details")
        .presentationDetents([.fraction(0.72), .large])
        .confirmationDialog("Начать с чистого контекста? Правила проекта сохранятся.", isPresented: $clearing, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { Task { await agent.clearContext() } }
            Button("Отмена", role: .cancel) {}
        }
    }

    private static func percent(_ rate: Double) -> String {
        String(format: "%.2f", rate * 100).replacingOccurrences(of: ".", with: ",") + "%"
    }

    private func amount(_ title: String, _ value: Int, estimated: Bool = false) -> some View {
        self.value(title, (estimated ? "≈ " : "") + ContextSheet.format(value))
    }

    private func value(_ title: String, _ text: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink)
            Spacer()
            Text(text)
                .monospacedDigit().foregroundStyle(Theme.muted).contentTransition(.numericText())
        }
        .font(.system(size: RowMetrics.text))
        .padding(.horizontal, RowMetrics.plainLeading).frame(minHeight: 44)
        .animation(.smooth(duration: 0.36), value: text)
    }
}

/// Расход контекста по шагам: столбцы, нажатие называет шаг и его число.
private struct AgentSpendingChart: View {
    let samples: [AgentSample]
    @State private var picked = AgentSpending.Mode.added
    @State private var chosen: Int?

    private static let height: CGFloat = 96
    private static let most = 36

    var body: some View {
        if !samples.isEmpty {
            let cache = samples.contains { ($0.cached ?? 0) > 0 }
            let mode: AgentSpending.Mode = samples.count < 2 ? .total : picked == .cached && !cache ? .added : picked
            let bars = AgentSpending.bars(samples, mode, most: Self.most)
            VStack(alignment: .leading, spacing: 10) {
                SectionCaption(text: "По шагам")
                SettingsCard {
                    VStack(spacing: 12) {
                        if samples.count > 1 {
                            Picker("", selection: $picked) {
                                ForEach(AgentSpending.Mode.allCases.filter { $0 != .cached || cache }, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        chart(bars)
                        footer(bars, mode)
                    }
                    .padding(14)
                }
            }
            .onChange(of: picked) { _, _ in chosen = nil }
        }
    }

    private func chart(_ bars: [AgentSpending.Bar]) -> some View {
        let peak = max(1, bars.map(\.value).max() ?? 1)
        return GeometryReader { box in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.wave.opacity(chosen == nil || chosen == bar.from ? 1 : 0.35))
                        .frame(height: Self.height * max(0.05, CGFloat(bar.value) / CGFloat(peak)))
                        .frame(maxWidth: 28, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                guard !bars.isEmpty else { return }
                let step = min((box.size.width + 2) / CGFloat(bars.count), 30)
                let place = Int(tap.location.x / step)
                let next = bars.indices.contains(place) ? bars[place].from : nil
                Haptics.selection()
                chosen = next == chosen ? nil : next
            })
        }
        .frame(height: Self.height)
        .animation(.smooth(duration: 0.3), value: bars)
        .animation(.easeOut(duration: 0.15), value: chosen)
    }

    private func footer(_ bars: [AgentSpending.Bar], _ mode: AgentSpending.Mode) -> some View {
        let sign = mode == .added ? "+" : ""
        let bar = bars.first { $0.from == chosen }
        let words = bar.map { ($0.from == $0.to ? "#\($0.from)" : "#\($0.from)–\($0.to)") + " · " + sign + ContextSheet.format($0.value) }
            ?? "пик " + sign + ContextSheet.format(bars.map(\.value).max() ?? 0)
        return HStack {
            Text("#1 · " + ContextSheet.format(samples.first?.total ?? 0)).foregroundStyle(Theme.muted)
            Spacer(minLength: 6)
            Text(words).foregroundStyle(bar == nil ? Theme.muted : Theme.ink)
            Spacer(minLength: 6)
            if samples.count > 1 {
                Text("#\(samples.count) · " + ContextSheet.format(samples.last?.total ?? 0)).foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: TextSize.caption).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}
