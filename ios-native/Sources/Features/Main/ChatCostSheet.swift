import SwiftUI
import Charts

/// «Стоимость» сессии — как окно «Стоимость» в меню чата на сайте (`ChatCostPanel.tsx`), итог,
/// модели и из каких частей цены он сложился. Цены задаются на сайте («Подключение → Цены моделей»).
struct ChatCostSheet: View {
    @Environment(AppModel.self) private var model
    let chatID: String
    @State private var cost: ChatCost?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Стоимость", subtitle: model.chats.first { $0.id == chatID }?.title,
                        busy: cost == nil && failure == nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let cost {
                        content(cost)
                    } else if let failure {
                        SettingsNote(text: failure, symbol: "exclamationmark.circle")
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .accessibilityIdentifier("chat.cost")
        .task { await load() }
    }

    @ViewBuilder
    private func content(_ cost: ChatCost) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ChatCost.money(cost.total))
                .font(.system(size: TextSize.title, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("chat.cost.total")
            Text(ChatCost.tokensWord(ChatCost.tokenTotal(cost.tokens)) + " · \(cost.answers) " + ChatCost.plural(cost.answers, one: "ответ", few: "ответа", many: "ответов"))
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.vertical, 8)

        if cost.models.isEmpty {
            SettingsNote(text: "Платных запросов нет", symbol: "dollarsign.circle")
                .padding(.horizontal, RowMetrics.plainLeading - 4)
        } else {
            SectionCaption(text: "Модели")
            SettingsCard {
                ForEach(Array(cost.models.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { CardDivider() }
                    row(title: ChatCost.modelTitle(item.model, profiles: model.settings.modelProfiles),
                        detail: modelDetail(item), value: ChatCost.money(item.total))
                }
            }
            if !cost.lines.isEmpty {
                CostTimeline(cost: cost)
            }
        }
    }

    private func modelDetail(_ item: ChatCost.ModelCost) -> String {
        var parts = ["\(item.requests) " + ChatCost.plural(item.requests, one: "запрос", few: "запроса", many: "запросов"),
                     ChatCost.tokensWord(ChatCost.tokenTotal(item.tokens))]
        if item.unpriced > 0 { parts.append("без цены: \(item.unpriced)") }
        return parts.joined(separator: " · ")
    }

    private func row(title: String, detail: String, value: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.subtle)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: RowMetrics.text).monospacedDigit())
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .frame(minHeight: 62)
    }

    private func load() async {
        if model.preview != nil {
            cost = ChatCost(json: Self.sample)
            return
        }
        guard let api = model.api else {
            failure = "Нет связи с компьютером."
            return
        }
        do {
            cost = ChatCost(json: try await api.json("/api/chats/\(APIClient.pathSafe(chatID))/cost"))
        } catch is CancellationError {
            return
        } catch {
            failure = (error as? APIError)?.message ?? "Не удалось загрузить стоимость."
        }
    }

    /// Пример для снимков (режим без сервера): Opus 5.5 по $4/$20 за 1 млн, Haiku 5.5 по $0,10/$0,50.
    static let sample: [String: Any] = [
        "currency": "USD", "total": 0.1678295,
        "tokens": ["input": 8_420, "output": 3_115, "cacheRead": 61_200, "cacheWrite5m": 9_400, "cacheWrite1h": 0,
                   "reasoning": 1_210, "webSearch": 2],
        "models": [
            ["model": "claude/claude-opus-5-5", "total": 0.16764, "unpriced": 0,
             "tokens": ["input": 7_900, "output": 2_840, "cacheRead": 61_200, "cacheWrite5m": 9_400, "webSearch": 2],
             "entries": [
                ["kind": "answer", "createdAt": 1_780_000_000_000,
                 "tokens": ["input": 7_900, "output": 2_840, "cacheRead": 61_200, "cacheWrite5m": 9_400, "webSearch": 2],
                 "cost": ["input": 0.0316, "output": 0.0568, "cacheRead": 0.01224, "cacheWrite5m": 0.047,
                                            "webSearch": 0.02, "total": 0.16764]],
             ] as [[String: Any]]],
            ["model": "claude/claude-haiku-5-5", "total": 0.0001895, "unpriced": 0,
             "tokens": ["input": 520, "output": 275],
             "entries": [
                ["kind": "suggestions", "createdAt": 1_780_000_010_000, "tokens": ["input": 520, "output": 275],
                 "cost": ["input": 0.000052, "output": 0.0001375, "total": 0.0001895]],
             ] as [[String: Any]]],
        ] as [[String: Any]],
    ]
}

/// Под капсулой — только итог. Временные и ещё не отправленные на ПК сессии не запрашиваем.
struct SessionCostBadge: View {
    @Environment(AppModel.self) private var model
    let chat: ChatSummary
    let open: (String) -> Void
    @State private var amount: String?

    private var revision: [String] {
        [chat.id, String(chat.updatedAt), model.threadChatID ?? "", model.thread.last?.rawID ?? "", String(model.thread.count),
         model.activeLive == nil ? "" : "live", model.threadState == .loaded ? "loaded" : ""]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let amount {
                Button("~" + amount) { open(chat.id) }
                    .font(.system(size: TextSize.caption, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
            }
        }
        .task(id: revision) {
            if model.preview != nil {
                if model.preview == .cost { amount = ChatCost.cents(ChatCost(json: ChatCostSheet.sample).total) }
                return
            }
            guard model.activeLive == nil, model.threadState == .loaded, model.threadChatID == chat.id,
                  let api = model.api,
                  model.store.chats[chat.id]?.serverUpdatedAt != 0 else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, model.activeChatID == chat.id,
                  let json = try? await api.json("/api/chats/\(APIClient.pathSafe(chat.id))/cost"),
                  !Task.isCancelled, model.activeChatID == chat.id else { return }
            amount = (json["models"] as? [Any])?.isEmpty == false ? ChatCost.cents(ChatParameters.number(json["total"]) ?? 0) : nil
        }
    }
}

private struct CostTimeline: View {
    let cost: ChatCost
    @State private var minutes = 0
    @State private var selected: Int?
    @State private var grouped: [ChatCost.Point] = []

    var body: some View {
        let points = grouped
        let chosen = selected.flatMap { points.indices.contains($0) ? points[$0] : nil }
        SectionCaption(text: "Расходы")
        Picker("Интервал", selection: $minutes) {
            Text("Запросы").tag(0)
            Text("5 мин").tag(5)
            Text("1 ч").tag(60)
            Text("1 д").tag(1440)
        }
        .pickerStyle(.segmented)
        .onChange(of: minutes, initial: true) { _, value in
            selected = nil
            grouped = cost.buckets(minutes: value)
        }
        if cost.total > 0, !points.isEmpty {
            Chart {
                ForEach(points.indices, id: \.self) { index in
                    ForEach(ChatCost.Part.allCases, id: \.self) { part in
                        if let amount = points[index].costs[part], amount > 0 {
                            BarMark(x: .value("Интервал", index), y: .value("Стоимость", amount))
                                .foregroundStyle(color(part))
                                .opacity(selected == nil || index == selected ? 1 : 0.35)
                        }
                    }
                }
                if let selected { RuleMark(x: .value("Выбрано", selected)).foregroundStyle(Theme.muted) }
            }
            .chartXScale(domain: -0.5...(Double(points.count) - 0.5))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartXSelection(value: $selected)
            .frame(height: 116)
            .padding(.horizontal, 6)
        }
        if let chosen {
            HStack {
                Text(chosen.start, format: .dateTime.day().month().hour().minute())
                Text("· " + ChatCost.money(chosen.total))
                Spacer()
                Button("Вся сессия") { selected = nil }
            }
            .font(.system(size: TextSize.caption, weight: .medium))
            .foregroundStyle(Theme.ink)
        }
        SettingsCard {
            ForEach(Array((chosen?.lines ?? cost.lines).enumerated()), id: \.element.id) { index, line in
                if index > 0 { CardDivider() }
                HStack(spacing: 8) {
                    Circle().fill(color(line.part)).frame(width: 8, height: 8)
                    Text(line.part.title)
                    Spacer(minLength: 0)
                    Text(ChatCost.compact(line.amount)).foregroundStyle(Theme.muted)
                    Text(ChatCost.money(line.cost))
                }
                .font(.system(size: TextSize.caption).monospacedDigit())
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: 46)
            }
        }
    }

    private func color(_ part: ChatCost.Part) -> Color {
        switch part {
        case .input: return .blue
        case .output: return .orange
        case .cacheRead: return .teal
        case .cacheWrite5m, .cacheWrite1h: return .purple
        case .webSearch: return .pink
        }
    }
}
