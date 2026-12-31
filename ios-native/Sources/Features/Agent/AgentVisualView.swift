import SwiftUI

/// Примеры ответа «Агента» — для разметки, которая встретит их блок.
struct AgentVisualContext: Equatable {
    let blocks: [Int: AgentVisual.Block]
    let entry: AgentVisual.Entry?
}

private struct AgentVisualKey: EnvironmentKey {
    static let defaultValue: AgentVisualContext? = nil
}

extension EnvironmentValues {
    var agentVisual: AgentVisualContext? {
        get { self[AgentVisualKey.self] }
        set { self[AgentVisualKey.self] = newValue }
    }
}

/// Блок примера: последняя версия — сам пример, прежние — строка со ссылкой на свою версию.
struct AgentVisualBlock: View {
    let block: AgentVisual.Block
    let entry: AgentVisual.Entry?

    var body: some View {
        let own = entry.flatMap { $0.versions.indices.contains($0.at) && $0.versions[$0.at].html == block.html ? $0 : nil }
        if let own, own.at < own.versions.count - 1 {
            AgentVisualLink(entry: own)
        } else {
            AgentVisualPanel(versions: own?.versions ?? [AgentVisual.Revision(id: "", title: block.title, html: block.html, key: nil)])
        }
    }
}

private struct AgentVisualLink: View {
    let entry: AgentVisual.Entry
    @State private var shown = false
    @State private var page = AgentVisualPage()
    @State private var at: Int

    init(entry: AgentVisual.Entry) {
        self.entry = entry
        _at = State(initialValue: entry.at)
    }

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            at = entry.at
            shown = true
        } label: {
            HStack(spacing: 6) {
                Text(entry.versions[entry.at].title).lineLimit(1).truncationMode(.tail)
                Text("· Версия \(entry.at + 1)").fixedSize()
                LineIcon("chevron.right", size: IconSize.badge)
            }
            .font(.system(size: TextSize.note))
            .foregroundStyle(Theme.muted)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .fullScreenCover(isPresented: $shown, onDismiss: { page.close() }) {
            AgentVisualWindow(versions: entry.versions, at: $at, page: page)
        }
    }
}

/// Пример в ленте. Страница живёт у экрана: в длинной сессии примеров бывает много.
private struct AgentVisualPanel: View {
    @Environment(\.colorScheme) private var scheme
    let versions: [AgentVisual.Revision]
    @State private var page = AgentVisualPage()
    /// Какая версия выбрана; без выбора — последняя.
    @State private var choice: Int?
    @State private var source = false
    @State private var large = false
    @State private var near = false

    private var at: Int { min(choice ?? versions.count - 1, versions.count - 1) }

    var body: some View {
        let version = versions[at]
        let height = page.height ?? AgentVisualPage.known(version.html) ?? 160
        VStack(alignment: .leading, spacing: 0) {
            AgentVisualHeader(versions: versions, at: Binding(get: { at }, set: { choice = $0 }), source: $source, page: page,
                              symbol: "arrow.up.left.and.arrow.down.right", label: "Развернуть пример") {
                source = false
                page.show(version.html, dark: scheme != .light)
                page.large = true
                large = true
            }
            if source {
                AgentVisualSource(html: version.html).frame(height: 360)
            } else if page.failed {
                Text("Не удалось показать пример.")
                    .font(.system(size: TextSize.note)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            } else {
                ZStack {
                    if let view = page.view, !large {
                        // Выше предела пример прокручивается сам.
                        AgentVisualHost(view: view, scrolls: height >= 800).opacity(page.height == nil ? 0 : 1)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .modifier(DrawerFreeZone(leadingGap: 24))
            }
        }
        .modifier(AgentVisualFace())
        .animation(.smooth(duration: 0.26), value: height)
        .animation(Theme.appear, value: source)
        .onGeometryChange(for: Int.self) { box in
            // 0 — у экрана, 1 — рядом, 2 — далеко.
            let frame = box.frame(in: .global), screen = UIScreen.main.bounds.height
            let away = max(frame.minY - screen, -frame.maxY)
            return away < 240 ? 0 : away < screen * 3 ? 1 : 2
        } action: { place in
            if place == 0, !near { near = true } else if place == 2, near { near = false }
        }
        .onChange(of: near, initial: true) { _, now in
            if now { page.show(version.html, dark: scheme != .light) } else if !large { page.close() }
        }
        .onChange(of: version.html) { _, html in if near { page.show(html, dark: scheme != .light) } }
        .onChange(of: scheme) { _, now in if near { page.show(version.html, dark: now != .light) } }
        .onDisappear { if !large { page.close() } }
        .onAppear { if near, !page.failed { page.show(version.html, dark: scheme != .light) } }
        .fullScreenCover(isPresented: $large, onDismiss: { page.large = false }) {
            AgentVisualWindow(versions: versions, at: Binding(get: { at }, set: { choice = $0 }), page: page)
        }
        .accessibilityIdentifier("agent.visual")
    }
}

/// Пример на весь экран.
private struct AgentVisualWindow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    let versions: [AgentVisual.Revision]
    @Binding var at: Int
    let page: AgentVisualPage
    @State private var source = false

    var body: some View {
        let version = versions[min(at, versions.count - 1)]
        VStack(spacing: 0) {
            AgentVisualHeader(versions: versions, at: $at, source: $source, page: page, symbol: "xmark", label: "Закрыть") { dismiss() }
            if source {
                AgentVisualSource(html: version.html)
            } else if page.failed {
                Text("Не удалось показать пример.")
                    .font(.system(size: TextSize.note)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    if let view = page.view { AgentVisualHost(view: view, scrolls: true) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AgentVisualFace.surface(scheme).ignoresSafeArea())
        .onAppear {
            page.large = true
            page.show(version.html, dark: scheme != .light)
        }
        .onChange(of: version.html) { _, html in page.show(html, dark: scheme != .light) }
    }
}

/// Тот же фон, что у страницы примера: край между шапкой и примером не виден.
private struct AgentVisualFace: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    static func surface(_ scheme: ColorScheme) -> Color { scheme == .light ? .white : Color(hex: 0x222222) }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
        content
            .background(Self.surface(scheme))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.line).allowsHitTesting(false))
    }
}

private struct AgentVisualHeader: View {
    let versions: [AgentVisual.Revision]
    @Binding var at: Int
    @Binding var source: Bool
    let page: AgentVisualPage
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        let version = versions[min(at, versions.count - 1)]
        HStack(spacing: 0) {
            Text(version.title)
                .font(.system(size: TextSize.note, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if versions.count > 1 {
                CodeHeaderButton(symbol: "chevron.left", label: "Предыдущая версия") { at -= 1 }.disabled(at == 0)
                Text("\(at + 1) / \(versions.count)")
                    .font(.system(size: TextSize.caption).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .fixedSize()
                CodeHeaderButton(symbol: "chevron.right", label: "Следующая версия") { at += 1 }.disabled(at >= versions.count - 1)
            }
            Menu {
                Button("Начать заново", icon: "arrow.clockwise") {
                    source = false
                    page.restart()
                }
                Button(source ? "Показать пример" : "Показать код", icon: source ? "eye" : "chevron.left.forwardslash.chevron.right") { source.toggle() }
                Button("Скопировать код", icon: "doc.on.doc") {
                    UIPasteboard.general.string = version.html
                    Haptics.success()
                }
            } label: {
                LineIcon("ellipsis", size: IconSize.inline)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .modifier(DrawerLock())
            .accessibilityLabel("Действия с визуализацией")
            CodeHeaderButton(symbol: symbol, label: label, action: action)
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
    }
}

/// Код примера: начало большого, целиком он уходит по «Скопировать код».
private struct AgentVisualSource: View {
    let html: String
    private static let shown = 12_000

    var body: some View {
        let text = html.count > Self.shown ? String(html.prefix(Self.shown)) + "\n…" : html
        ScrollView {
            Text(text)
                .font(.system(size: TextSize.caption, design: .monospaced))
                .foregroundStyle(Theme.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .noScrollToTop()
        }
    }
}
