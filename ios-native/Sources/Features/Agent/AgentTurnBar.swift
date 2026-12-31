import SwiftUI

/// Над полем «Агента»: вопрос, на который он ждёт ответа, или шаг, который идёт. При прокрутке ленты остаётся на месте.
struct AgentTurnBar: View {
    @Environment(AppModel.self) private var model
    /// Клавиатура на экране: вопросу остаётся меньше места.
    let tight: Bool
    /// Человек пишет свой ответ в поле вопроса.
    @Binding var answering: Bool

    var body: some View {
        let agent = model.agent
        ZStack {
            if let item = agent.asked {
                AgentAskForm(item: item, saved: agent.replies[agent.replyKey(item)], limit: tight ? 260 : 400, answering: $answering)
                    .id(agent.replyKey(item))
                    .transition(.opacity)
            } else if agent.busy, agent.card == nil {
                AgentProgress().transition(.opacity)
            }
        }
        .animation(AgentMotion.appear, value: agent.asked?.id)
        .animation(AgentMotion.appear, value: agent.busy)
    }
}

private struct AgentStopButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            Task { await model.agent.stop() }
        } label: {
            LineIcon("stop.fill", size: IconSize.badge)
                .foregroundStyle(Theme.ink)
                .frame(width: 36, height: 36)
                .background(Theme.fillActive, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Остановить")
        .accessibilityIdentifier("agent.stop")
    }
}

/// Чем агент занят: этап, файл или команда, время хода и «Стоп».
private struct AgentProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Пока идут слова, этапа нет: в ленте его заменяет сам ответ.
        let phase = model.agent.live.phase ?? "Пишет ответ"
        HStack(spacing: 12) {
            MoonIndicator(size: 20)
            VStack(alignment: .leading, spacing: 1) {
                ZStack(alignment: .leading) {
                    WaveText(text: phase, color: Theme.ink)
                        .id(phase)
                        .transition(StatusSwap.transition)
                }
                .clipped()
                .animation(StatusSwap.animation, value: phase)
                AgentProgressDetail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("agent.status")
            AgentStopButton()
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 56)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false))
    }
}

/// «npm test · 4 мин 12 с · 31,5 ток/с». Отдельный вид: часы идут раз в секунду, скорость — ещё чаще.
private struct AgentProgressDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        let step = agent.live.step, speed = agent.live.speed
        HStack(spacing: 5) {
            if !step.isEmpty { Text(step).truncationMode(.middle) }
            if let began = agent.began {
                TimelineView(.periodic(from: began, by: 1)) { time in
                    Text((step.isEmpty ? "" : "· ") + AgentText.clock(time.date.timeIntervalSince(began)))
                }
                .fixedSize()
            }
            if let speed { Text((step.isEmpty && agent.began == nil ? "" : "· ") + speed).fixedSize() }
        }
        .font(.system(size: TextSize.caption).monospacedDigit())
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
    }
}

/// Вопрос модели: один ответ уходит сразу, несколько — кнопкой. Длинный вопрос прокручивается внутри своей карточки.
private struct AgentAskForm: View {
    @Environment(AppModel.self) private var model
    let item: AgentItem
    let limit: CGFloat
    @Binding var answering: Bool
    @State private var answers: [AgentReply]
    @State private var busy = false
    @State private var height: CGFloat = 0
    /// Номер вопроса, в поле которого пишут.
    @FocusState private var field: Int?

    /// `saved` — недописанные ответы: они переживают уход в другой раздел или сессию.
    init(item: AgentItem, saved: [AgentReply]?, limit: CGFloat, answering: Binding<Bool>) {
        self.item = item
        self.limit = limit
        _answering = answering
        let kept = saved?.count == item.questions.count ? saved : nil
        _answers = State(initialValue: kept ?? item.questions.map { _ in AgentReply() })
    }

    private var single: Bool { item.questions.count == 1 && item.questions.first?.multiple == false }

    var body: some View {
        ScrollView {
            form
                .padding(14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .noScrollToTop()
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(height, 60), limit))
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false))
        .onChange(of: answers) { _, list in model.agent.replies[model.agent.replyKey(item)] = list }
        .onChange(of: field) { _, now in answering = now != nil }
        .onDisappear { answering = false }
    }

    private var form: some View {
        let complete = !answers.contains(where: \.isEmpty)
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(item.questions.enumerated()), id: \.offset) { index, asked in
                question(index, asked)
            }
            if !single || complete {
                Button("Ответить") { send(answers) }
                    .buttonStyle(PillButtonStyle(fill: Theme.fillActive))
                    .disabled(!complete)
                    .accessibilityIdentifier("agent.reply")
            }
        }
        .disabled(busy || !model.agent.ready)
    }

    private func question(_ index: Int, _ asked: AgentAsk) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(asked.question)
                    .font(.system(size: TextSize.reading))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                if index == 0 { AgentStopButton().padding(.trailing, -6) }
            }
            ForEach(Array(asked.options.enumerated()), id: \.offset) { option, title in
                let chosen = answers[index].choices.contains(option)
                Button { choose(index, option, multiple: asked.multiple) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: TextSize.reading)).foregroundStyle(Theme.ink)
                            if !asked.details[option].isEmpty {
                                Text(asked.details[option]).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                            }
                        }
                        Spacer(minLength: 0)
                        if chosen { SelectedMark() }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .background(chosen ? Theme.fillActive : Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .animation(.easeOut(duration: 0.15), value: chosen)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
            }
            TextField("Свой ответ", text: Binding(get: { answers[index].words }, set: { answers[index].words = $0 }), axis: .vertical)
                .focused($field, equals: index)
                .font(.system(size: TextSize.reading))
                .foregroundStyle(Theme.ink)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
    }

    private func choose(_ index: Int, _ option: Int, multiple: Bool) {
        guard !DrawerSwipe.blocksTaps else { return }
        Haptics.selection()
        if single, answers[index].words.isEmpty {
            send([AgentReply(choices: [option])])
        } else if answers[index].choices.contains(option) {
            answers[index].choices.removeAll { $0 == option }
        } else {
            answers[index].choices = multiple ? answers[index].choices + [option] : [option]
        }
    }

    private func send(_ list: [AgentReply]) {
        busy = true
        Keyboard.hide()
        Task {
            if await model.agent.reply(item, list) { Haptics.success() }
            busy = false
        }
    }
}
