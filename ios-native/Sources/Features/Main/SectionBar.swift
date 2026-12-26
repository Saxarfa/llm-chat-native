import SwiftUI

/// Чат, Студия, Агент и библиотека пресетов. Выбранный раздел отмечен плашкой и заливкой значка.
/// Стоит внутри нижней полосы каждого экрана под капсулой, а не общим слоем в `MainView`: отдельный контейнер
/// лишал капсулу безопасной зоны клавиатуры. С клавиатурой экран её убирает.
/// Замер снимков 26.12.2026: плашка 68×44, шаг 84, центр в 52 pt от низа экрана.
struct SectionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            tab(.chat, "Чат", icon: "bubble.left.and.bubble.right", identifier: "tab.chat")
            tab(.studio, "Студия", icon: "photo.on.rectangle.angled", busy: model.studio.pendingJob != nil, identifier: "tab.studio")
            if !model.agent.denied {
                tab(.agent, "Агент", icon: "terminal", busy: model.agent.busy, identifier: "tab.agent")
            }
            tab(.workspace, "Актёры и пресеты", icon: "rectangle.on.rectangle.angled", identifier: "tab.workspace")
        }
        .frame(maxWidth: model.agent.denied ? 252 : 336)
        .frame(maxWidth: .infinity)
        .padding(.top, 11)
        .padding(.bottom, Screen.bottomInset > 0 ? -4 : 8)
    }

    private func tab(_ screen: MainScreen, _ title: String, icon: String, busy: Bool = false, identifier: String) -> some View {
        // «Недавние» — часть чата.
        let selected = model.screen == screen || (screen == .chat && model.screen == .recents)
        return Button {
            guard !DrawerSwipe.blocksTaps, model.screen != screen else { return }
            Haptics.tap()
            model.screen = screen
        } label: {
            LineIcon(selected ? icon + ".fill" : icon, size: IconSize.tab)
                .foregroundStyle(selected ? Theme.ink : Theme.subtle)
                .overlay(alignment: .topTrailing) {
                    // В разделе идёт работа.
                    if busy, !selected {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: 4, y: -2)
                    }
                }
                .frame(width: 68, height: 44)
                .background(selected ? Theme.capsuleControl : Color.clear, in: Capsule())
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}
