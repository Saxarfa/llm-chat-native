import SwiftUI

/// Чат, Студия, Агент и библиотека пресетов. Выбранный раздел отмечен плашкой и заливкой значка.
/// Стоит внутри нижней полосы каждого экрана под капсулой, а не общим слоем в `MainView`: отдельный контейнер
/// лишал капсулу безопасной зоны клавиатуры. С клавиатурой экран её убирает.
/// Замер снимков 26.12.2026: плашка 68×44, шаг 84, центр в 52 pt от низа экрана.
struct SectionBar: View {
    @Environment(AppModel.self) private var model

    @GestureState private var finger: CGPoint?
    @State private var width: CGFloat = 0

    private var tabs: [MainScreen] {
        model.agent.denied ? [.chat, .studio, .workspace] : [.chat, .studio, .agent, .workspace]
    }
    private var current: MainScreen { model.screen == .recents ? .chat : model.screen }
    private func target(_ point: CGPoint?) -> MainScreen? {
        guard let point, width > 0, point.x >= -18, point.x <= width + 18,
              (-40...84).contains(point.y) else { return nil }
        let index = Int(max(0, point.x) / width * CGFloat(tabs.count))
        return tabs[min(index, tabs.count - 1)]
    }
    private var preview: MainScreen { target(finger) ?? current }

    private func choose(_ screen: MainScreen) {
        guard !DrawerSwipe.blocksTaps, model.screen != screen else { return }
        if finger == nil { Haptics.tap() }
        model.screen = screen
    }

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
        .background {
            GeometryReader { geo in
                let stride = geo.size.width / CGFloat(tabs.count)
                let index = CGFloat(tabs.firstIndex(of: preview) ?? 0)
                Capsule()
                    .fill(Theme.capsuleControl)
                    .frame(width: max(0, min(68, stride - 4)), height: 44)
                    .scaleEffect(finger == nil ? 1 : 1.07)
                    .position(x: stride * (index + 0.5), y: geo.size.height / 2)
                    .animation(.smooth(duration: 0.19), value: preview)
                    .animation(.smooth(duration: 0.16), value: finger == nil)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .modifier(DrawerFreeZone())
        // Один жест на весь ряд. При отмене iOS сама сбрасывает finger.
        .gesture(DragGesture(minimumDistance: 0)
            .updating($finger) { value, point, _ in point = value.location }
            .onEnded { value in
                if let screen = target(value.location) { choose(screen) }
            })
        .onChange(of: preview) { _, _ in if finger != nil { Haptics.tap() } }
        .frame(maxWidth: .infinity)
        .padding(.top, 11)
        .padding(.bottom, Screen.bottomInset > 0 ? -4 : 8)
    }

    private func tab(_ screen: MainScreen, _ title: String, icon: String, busy: Bool = false, identifier: String) -> some View {
        // «Недавние» — часть чата.
        let selected = preview == screen
        return LineIcon(selected ? icon + ".fill" : icon, size: IconSize.tab)
                .foregroundStyle(selected ? Theme.ink : Theme.subtle)
                .overlay(alignment: .topTrailing) {
                    // В разделе идёт работа.
                    if busy, !selected {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: 4, y: -2)
                    }
                }
                .frame(width: 68, height: 44)
                .frame(maxWidth: .infinity)
                .scaleEffect(selected && finger != nil ? 1.12 : 1)
                .animation(.smooth(duration: 0.16), value: selected)
                .animation(.smooth(duration: 0.16), value: finger == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { choose(screen) }
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier)
    }
}
