import SwiftUI

/// Кружок занятости контекста: до 85% — синий, дальше — красный. Со своим цветом (`tint`) — ход загрузки;
/// `spinning` — идёт сжатие.
struct ContextRing: View {
    let share: Double
    var lineWidth: CGFloat = 3
    var tint: Color?
    var spinning = false
    @State private var turn = false

    private var arc: Double { spinning ? 0.3 : min(1, max(0.02, share)) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.ink.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: arc)
                .stroke(tint ?? Self.color(share), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(turn ? 270 : -90))
                .animation(spinning ? .linear(duration: 1).repeatForever(autoreverses: false) : .easeOut(duration: 0.3), value: turn)
        }
        .padding(lineWidth / 2)
        .animation(.easeOut(duration: 0.3), value: arc)
        .onChange(of: spinning, initial: true) { _, on in turn = on }
    }

    static func color(_ share: Double) -> Color { share >= 0.85 ? Theme.danger : Theme.accent }
}

/// Кольцо контекста в шапке сессии: процент — числом внутри.
struct HeaderContextRing: View {
    let share: Double
    var spinning = false
    /// Модель предложила заметку и ждёт решения.
    var pending = false

    var body: some View {
        ContextRing(share: share, lineWidth: 2.6, spinning: spinning)
            .frame(width: 30, height: 30)
            .overlay {
                Text(String(Int((share * 100).rounded())))
                    .font(.system(size: TextSize.micro, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.3), value: share)
            }
            .overlay(alignment: .topTrailing) {
                if pending { Circle().fill(Theme.accent).frame(width: 7, height: 7) }
            }
            .frame(width: 48, height: Theme.headerButton)
            .contentShape(Rectangle())
    }
}

/// Окно «Контекст» по нажатию на кружок: сколько занято, чем и сколько осталось; сжатие старой переписки.
struct ContextSheet: View {
    var requestCompact = false
    @State private var requested = false
    @Environment(AppModel.self) private var model
    @State private var info: CompactInfo?
    @State private var busy = false
    @State private var problem: String?
    @State private var showsSummary = false
    @State private var attempt = 0

    /// До ответа ПК — последнее известное: иначе окно вырастало бы посреди выезда.
    private var shown: CompactInfo? {
        if let info { return info }
        guard let id = model.activeChatID, !PhoneModelID.isPhone(model.activeModelID), let known = model.contextInfos[id],
              known.branch == model.activeBranchID else { return nil }
        return known
    }

    var body: some View {
        let usage = model.activeContext
        let info = shown
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let usage { usageSection(usage) }
                    if let info { compactSection(info) }
                    if info == nil, let problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                        Button("Повторить") {
                            self.problem = nil
                            attempt += 1
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    if let info, info.onServer {
                        ContextNotes(info: info, locked: info.busy || model.activeLive != nil, busy: busy, change: { action, values in
                            act({ if action == "suggest_notes", let on = values["value"] as? Bool { $0.suggest = on } }) {
                                try await model.changeNotes($0, action: action, values: values)
                            }
                        }, save: save)
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Theme.sheet)
            .sheetTopBar { SheetHeader(title: "Контекст") }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showsSummary) {
                SummaryPage(info: info ?? CompactInfo(), busy: busy, onClear: { act { try await model.clearSummary($0) } }) { text in
                    await save("edit_summary", ["text": text])
                }
            }
        }
        .accessibilityIdentifier("context.details")
        .presentationDetents([.height(height(usage)), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task(id: "\(model.summaryRevision)-\(attempt)") {
            let session = model.activeChatID
            self.info = await model.compactInfo() ?? self.info
            let failure = "Не удалось загрузить состояние контекста."
            if shown != nil {
                if problem == failure { problem = nil }
            } else if model.canPin, session == model.activeChatID, !Task.isCancelled { problem = failure }
            guard requestCompact, !requested, session == model.activeChatID, !Task.isCancelled else { return }
            requested = true
            guard let info = self.info, !info.busy, model.activeLive == nil, model.preview == nil else {
                problem = "Сжатие сейчас недоступно."
                return
            }
            act { _ in try await model.compactNow() }
        }
    }

    private func height(_ usage: ContextUsage?) -> CGFloat {
        let rows = usage?.instruction == nil ? 1 : usage?.summary == nil ? 3 : 4
        return 234 + CGFloat(rows) * RowMetrics.height + (shown == nil ? 0 : 66 + RowMetrics.height * 3)
    }

    // MARK: - Занято

    @ViewBuilder private func usageSection(_ usage: ContextUsage) -> some View {
        let approx = usage.estimated ? "≈ " : ""
        let progress = model.activeChatID.flatMap { model.compacting[$0] }
        ContextMeter(used: usage.used, capacity: usage.capacity, estimated: usage.estimated,
                     compacting: progress != nil || shown?.busy == true, caption: progressTitle(progress))
        if let share = usage.fraction {
            bar(usage, share)
                .padding(.horizontal, 4)
        }
        SettingsCard {
            if let instruction = usage.instruction {
                row("Инструкция", approx + Self.format(instruction), color: Theme.muted)
                CardDivider()
                if let head = usage.summary {
                    row("Выжимка", approx + Self.format(head), color: Theme.ready)
                    CardDivider()
                }
                row("Переписка", approx + Self.format(max(0, usage.used - instruction - (usage.summary ?? 0))),
                    color: ContextRing.color(usage.fraction ?? 0))
                CardDivider()
            }
            row("Свободно", usage.capacity.map { approx + Self.format(max(0, $0 - usage.used)) } ?? "—", color: nil)
        }
    }

    private func bar(_ usage: ContextUsage, _ share: Double) -> some View {
        GeometryReader { proxy in
            let whole = proxy.size.width
            let instruction = part(usage.instruction, of: usage)
            let head = part(usage.summary, of: usage)
            HStack(spacing: 0) {
                Theme.muted.frame(width: whole * instruction)
                Theme.ready.frame(width: whole * head)
                ContextRing.color(share).frame(width: whole * max(0, share - instruction - head))
                Spacer(minLength: 0)
            }
        }
        .frame(height: 10)
        .background(Theme.fillActive)
        .clipShape(Capsule())
    }

    private func part(_ tokens: Int?, of usage: ContextUsage) -> Double {
        guard let tokens, let capacity = usage.capacity, capacity > 0 else { return 0 }
        return min(1, Double(tokens) / Double(capacity))
    }

    private func row(_ title: String, _ value: String, color: Color?) -> some View {
        HStack(spacing: 10) {
            if let color {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            Text(title)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .font(.system(size: RowMetrics.text))
        .padding(.horizontal, RowMetrics.plainLeading)
        .frame(minHeight: RowMetrics.height)
    }

    // MARK: - Сжатие

    @ViewBuilder private func compactSection(_ info: CompactInfo) -> some View {
        let progress = model.activeChatID.flatMap { model.compacting[$0] }
        SettingsCard {
            ToggleRow(title: "Сжимать старую переписку", isOn: info.auto) { on in
                act({ $0.auto = on }) { try await model.setAutoCompact(on, info: $0) }
            }
            .allowsHitTesting(!busy)
            CardDivider()
            Button {
                Haptics.tap()
                showsSummary = true
            } label: {
                HStack(spacing: 8) {
                    Text("Сжато")
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    Text(info.covered > 0 ? "\(info.covered) из \(info.total)" : "Нет")
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                    if info.covered > 0 {
                        LineIcon("chevron.right", size: RowMetrics.chevron, weight: .semibold)
                            .foregroundStyle(Theme.subtle)
                    }
                }
                .font(.system(size: RowMetrics.text))
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: RowMetrics.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .disabled(info.covered == 0)
            .accessibilityIdentifier("context.summary")
            CardDivider()
            Button {
                Haptics.tap()
                act { _ in try await model.compactNow() }
            } label: {
                HStack(spacing: 8) {
                    Text(progress == nil ? "Сжать сейчас" : progressTitle(progress))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    if busy || progress != nil {
                        MoonIndicator(size: 19)
                    }
                }
                .font(.system(size: RowMetrics.text))
                .padding(.horizontal, RowMetrics.plainLeading)
                .frame(minHeight: RowMetrics.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .disabled(busy || progress != nil || info.busy || model.activeLive != nil)
            .accessibilityIdentifier("context.compact")
            .animation(Theme.appear, value: progress?.done)
        }
        if let problem {
            SettingsNote(text: problem, symbol: "exclamationmark.triangle")
        }
    }

    private func progressTitle(_ progress: CompactProgress?) -> String {
        guard let progress, progress.total > 1 else { return "Сжимаю…" }
        return "Сжимаю: \(progress.done + 1) из \(progress.total)"
    }

    /// Действие со сжатием: новое состояние — в окно, ошибка — строкой под карточкой. `change` — чего ждать от ПК:
    /// без него переключатель до ответа отскакивал бы назад.
    private func act(_ change: ((inout CompactInfo) -> Void)? = nil, _ work: @escaping (CompactInfo) async throws -> CompactInfo) {
        guard !busy, let before = shown else { return }
        busy = true
        problem = nil
        if let change {
            var next = before
            change(&next)
            info = next
        }
        Task {
            problem = await finish(before, work)
            busy = false
        }
    }

    /// Правка текста из редактора: причина отказа остаётся в нём.
    private func save(_ action: String, _ values: [String: Any]) async -> String? {
        guard !busy, let before = shown else { return "Идёт другое действие. Сохраните ещё раз." }
        busy = true
        defer { busy = false }
        return await finish(before) { try await model.changeNotes($0, action: action, values: values) }
    }

    private func finish(_ before: CompactInfo, _ work: (CompactInfo) async throws -> CompactInfo) async -> String? {
        do {
            info = try await work(before)
            await model.measureContext()
            return nil
        } catch is PhoneLoadCancelled {
            return nil
        } catch {
            info = await model.compactInfo() ?? before
            Haptics.error()
            return (error as? PhoneEngineError)?.message ?? (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    // MARK: - Числа

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = "\u{00A0}"
        return formatter
    }()

    static func format(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

/// Текст выжимки и «Убрать выжимку».
private struct SummaryPage: View {
    @Environment(\.dismiss) private var dismiss
    let info: CompactInfo
    let busy: Bool
    let onClear: () -> Void
    let onEdit: (String) async -> String?
    @State private var confirm = false
    @State private var editing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if info.blocks.isEmpty {
                    piece(info.text)
                } else {
                    if !info.annotation.isEmpty {
                        SectionCaption(text: "Ваше уточнение")
                        piece(info.annotation)
                    }
                    ForEach(Array(info.blocks.enumerated()), id: \.element.id) { index, block in
                        ContextBlockView(index: index, block: block)
                    }
                }
                if info.onServer {
                    Button(info.blocks.isEmpty ? "Изменить выжимку" : "Уточнить выжимки") { editing = true }
                        .buttonStyle(PillButtonStyle(fill: Theme.card))
                        .disabled(busy)
                        .sheet(isPresented: $editing) {
                            ContextTextEditor(title: info.blocks.isEmpty ? "Выжимка" : "Уточнение",
                                              text: info.blocks.isEmpty ? info.text : info.annotation, limit: 12_000, onSave: onEdit)
                        }
                }
                Button("Убрать выжимку") { confirm = true }
                    .buttonStyle(PillButtonStyle(fill: Theme.card))
                    .disabled(busy)
                    .confirmationDialog("Убрать выжимку?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Убрать", role: .destructive) {
                            onClear()
                            dismiss()
                        }
                        Button("Отмена", role: .cancel) {}
                    }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 24)
        }
        .background(Theme.sheet)
        .sheetTopBar {
            SheetBar(title: "Выжимка", symbol: "chevron.left", label: "Назад", action: { dismiss() })
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func piece(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TextSize.reading))
            .lineSpacing(3)
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
    }
}
