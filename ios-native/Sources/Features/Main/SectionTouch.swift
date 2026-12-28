import SwiftUI

/// Вкладка нижней панели.
struct SectionTab: Identifiable, Equatable {
    let screen: MainScreen
    let title: String
    let icon: String
    let identifier: String
    var id: String { identifier }

    private static let all = [
        SectionTab(screen: .chat, title: "Чат", icon: "bubble.left.and.bubble.right", identifier: "tab.chat"),
        SectionTab(screen: .studio, title: "Студия", icon: "photo.on.rectangle.angled", identifier: "tab.studio"),
        SectionTab(screen: .agent, title: "Агент", icon: "terminal", identifier: "tab.agent"),
        SectionTab(screen: .workspace, title: "Актёры", icon: "rectangle.on.rectangle.angled", identifier: "tab.workspace"),
    ]

    static func shown(agent: Bool) -> [SectionTab] { agent ? all : all.filter { $0.screen != .agent } }
}

/// Быстрое действие вкладки: строка меню по удержанию.
struct SectionAction: Identifiable {
    let id: String
    let title: String
    let icon: String
    /// Главное действие вкладки — нижняя строка, ближе всех к пальцу.
    var main = false
    let run: @MainActor () -> Void
}

/// Палец на нижней панели, как в приложении Claude (запись 27.12.2026).
/// Протяжка: плашка идёт за пальцем, над ней подпись вкладки, а экран прокручивается навстречу, как страницы: открытый
/// раздел уезжает и гаснет, на его место приезжает бледный значок следующего. Отпустили — раздел проступает.
/// Удержание открытой вкладки: меню быстрых действий; отпустили на строке — она выполнена, мимо — меню закрыто.
/// Панель стоит внутри каждого экрана, а гаснуть должен весь экран, поэтому рисует это слой поверх (`SectionStage`).
@MainActor
@Observable
final class SectionTouch {
    enum Mode { case idle, press, slide, menu, leaving }

    private(set) var mode = Mode.idle
    private(set) var layout = SectionLayout(bar: .zero, count: 1, screen: 0)
    private(set) var tabs: [SectionTab] = []
    /// Откуда начали и что под пальцем.
    private(set) var home = 0
    private(set) var target = 0
    /// Середина плашки на экране.
    private(set) var plate: CGFloat = 0
    /// Какая страница в центре (`SectionLayout.place`) и насколько из-за этого сдвинут сам открытый экран.
    private(set) var place: CGFloat = 0
    private(set) var shift: CGFloat = 0
    /// Выбран другой раздел: его экран строится под слоем, потом слой тает (`gone`).
    private(set) var opened = false
    private(set) var gone = false
    /// Затемнение под меню быстрых действий.
    private(set) var cover = 0.0
    private(set) var actions: [SectionAction] = []
    private(set) var row: Int?

    /// То же, что `opened`, но без подписки: `MainView` спрашивает при смене раздела, нужно ли ему своё проявление.
    @ObservationIgnored private(set) var covered = false
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// Сколько ждёт удержание открытой вкладки и подпись нажатой.
    private static let holdDelay: Duration = .milliseconds(300)
    private static let labelDelay: Duration = .milliseconds(110)

    var tab: SectionTab? { tabs.indices.contains(target) ? tabs[target] : nil }
    var labelled: Bool { mode == .slide || (mode == .menu && actions.isEmpty) }
    var menu: CGRect { layout.menu(target, rows: actions.count) }

    // MARK: - Палец

    func move(to point: CGPoint, from start: CGPoint, layout: SectionLayout, tabs: [SectionTab], home: Int) {
        if mode == .idle || mode == .leaving { begin(at: start, layout: layout, tabs: tabs, home: home) }
        switch mode {
        case .press:
            if abs(point.x - start.x) > 8 { slide() }
            if mode == .slide { drag(point) }
        case .slide:
            drag(point)
        case .menu:
            let next = actions.isEmpty ? nil : layout.row(point, in: menu, rows: actions.count)
            if next != row {
                row = next
                if next != nil { Haptics.selection() }
            }
            // Палец на строке меню вкладку не меняет.
            if point.y > layout.bar.minY - 12 {
                plate = layout.plate(point.x)
                aim(layout.index(point.x))
            }
        case .idle, .leaving:
            break
        }
    }

    private func begin(at start: CGPoint, layout: SectionLayout, tabs: [SectionTab], home: Int) {
        timer?.cancel()
        self.layout = layout
        self.tabs = tabs
        self.home = home
        target = layout.index(start.x)
        actions = []
        row = nil
        cover = 0
        covered = false
        opened = false
        gone = false
        place = CGFloat(home)
        if shift != 0 { shift = 0 }
        plate = layout.center(home)
        mode = .press
        let spot = layout.center(target)
        // Следующим тактом: слой уже нарисовал плашку на прежнем месте, и она оттуда едет.
        DispatchQueue.main.async { if self.mode == .press { self.plate = spot } }
        if target != home { Haptics.tap() }
        timer = Task {
            try? await Task.sleep(for: target == home ? Self.holdDelay : Self.labelDelay)
            guard !Task.isCancelled, mode == .press else { return }
            if target == home { hold() } else { slide() }
        }
    }

    private func slide() {
        timer?.cancel()
        mode = .slide
        turn()
    }

    /// Страницы идут за плашкой. Пока палец лежит меньше `labelDelay`, они стоят: короткое нажатие открывает раздел без значка.
    private func turn() {
        place = layout.place(plate)
        // Дальше экран уже погас, и двигать его незачем.
        let next = min(max((CGFloat(home) - place) * layout.travel, -layout.travel * 0.6), layout.travel * 0.6)
        if next != shift { withAnimation(SectionStage.follow) { shift = next } }
    }

    private func hold() {
        actions = app?.sectionActions(tabs[target].screen) ?? []
        guard !actions.isEmpty else { slide(); return }
        mode = .menu
        cover = 0.8
        Haptics.tap()
    }

    private func drag(_ point: CGPoint) {
        let inside = layout.reaches(point)
        plate = inside ? layout.plate(point.x) : layout.center(home)
        turn()
        aim(inside ? layout.index(point.x) : home)
    }

    private func aim(_ index: Int) {
        guard index != target else { return }
        target = index
        Haptics.selection()
        if mode == .menu { actions = app?.sectionActions(tabs[index].screen) ?? [] }
    }

    func end() {
        timer?.cancel()
        switch mode {
        case .press, .slide:
            covered = mode == .slide && target != home
            leave(to: target)
            if let screen = tab?.screen, let app, app.screen != screen { app.screen = screen }
        case .menu:
            covered = false
            let picked = row.flatMap { actions.indices.contains($0) ? actions[$0] : nil }
            leave(to: picked == nil ? home : target)
            picked?.run()
        case .idle, .leaving:
            break
        }
    }

    /// Палец ушёл без завершения жеста (звонок, системный жест): ничего не выбрано.
    func lifted() {
        DispatchQueue.main.async {
            guard [.press, .slide, .menu].contains(self.mode) else { return }
            self.timer?.cancel()
            self.covered = false
            self.leave(to: self.home)
        }
    }

    private func leave(to index: Int) {
        target = index
        row = nil
        plate = layout.center(index)
        if covered {
            place = CGFloat(index)
            opened = true
            // Новый экран встаёт сразу на своё место: под слоем этого не видно.
            shift = 0
        } else if mode == .slide {
            turn()
        }
        mode = .leaving
        timer = Task {
            // Новый экран строится под слоем, поэтому его сборка не видна.
            if opened { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            gone = opened
            cover = 0
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            covered = false
            mode = .idle
        }
    }

    #if DEBUG
    /// Снимок для CI: `--section=slide` и `--section=menu`.
    func pose(_ name: String, layout: SectionLayout, tabs: [SectionTab], home: Int) {
        begin(at: CGPoint(x: layout.center(home), y: layout.bar.midY), layout: layout, tabs: tabs, home: home)
        timer?.cancel()
        if name == "menu" { hold() } else {
            slide()
            drag(CGPoint(x: layout.center(min(home + 1, tabs.count - 1)) + 8, y: layout.bar.midY))
        }
    }
    #endif
}

extension AppModel {
    /// Быстрые действия вкладки, сверху вниз: недавнее, самое свежее — ниже, под ним главное действие.
    func sectionActions(_ screen: MainScreen) -> [SectionAction] {
        switch screen {
        case .chat, .recents:
            let recent = listedChats.sorted { $0.updatedAt > $1.updatedAt }.prefix(4).reversed()
            return recent.map { chat in
                SectionAction(id: chat.id, title: chat.title, icon: "bubble.left") {
                    self.activeChatID = chat.id
                    self.screen = .chat
                }
            } + [SectionAction(id: "new", title: "Новая сессия", icon: "plus.circle.fill", main: true) {
                self.activeChatID = nil
                self.screen = .chat
            }]
        case .studio:
            return [SectionAction(id: "history", title: "История артов", icon: "clock.arrow.circlepath") {
                self.studio.wish = .history
                self.screen = .studio
            }, SectionAction(id: "prompt", title: "Новый арт", icon: "plus.circle.fill", main: true) {
                self.studio.wish = .prompt
                self.screen = .studio
            }]
        case .agent:
            guard !offline else { return [] }
            let all = agent.projects.flatMap { project in project.sessions.map { (project.folder, $0) } }
            let recent = all.sorted { $0.1.changed > $1.1.changed }.prefix(4).reversed()
            let main = agent.folder == nil
                ? SectionAction(id: "folder", title: "Открыть папку", icon: "plus.circle.fill", main: true) {
                    self.agent.showFolders = true
                    self.screen = .agent
                }
                : SectionAction(id: "new", title: "Новая сессия", icon: "plus.circle.fill", main: true) {
                    self.screen = .agent
                    Task { await self.agent.renew() }
                }
            return recent.map { folder, session in
                SectionAction(id: folder + "|" + session.id, title: session.title, icon: "terminal") {
                    self.screen = .agent
                    Task { await self.agent.open(folder, session: session.id) }
                }
            } + [main]
        case .workspace:
            return []
        }
    }
}
