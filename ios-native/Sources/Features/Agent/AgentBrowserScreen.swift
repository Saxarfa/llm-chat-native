import SwiftUI

/// «Браузер» агента на весь экран: вкладки, адрес и сама страница.
struct AgentBrowserScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var browser = AgentBrowserModel()
    @State private var address = ""
    /// Адрес правили: список страниц проекта сужается по набранному.
    @State private var modified = false
    @State private var typing = false
    @State private var picking = false
    @FocusState private var editing: Bool

    private var api: APIClient? { model.preview == nil ? model.api : nil }
    private var shown: String { browser.blank ? "" : browser.page?.shown ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if !editing, !typing { tabs.transition(.opacity) }
            if let problem = browser.problem {
                SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !editing { tools }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .animation(Theme.appear, value: browser.problem)
        .animation(Theme.appear, value: editing)
        .animation(Theme.appear, value: typing)
        .task(id: phase == .active) {
            if model.preview != nil { return browser.loadPreview() }
            if phase == .active { await browser.watch(api) }
        }
        .task { await browser.loadPages(api) }
        .onChange(of: shown, initial: true) { _, next in if !editing { address = next } }
        .onChange(of: editing) { _, now in
            modified = false
            if !now { address = shown }
        }
        .onChange(of: browser.page?.tabs.first(where: \.active)?.id) { _, _ in picking = false }
        .accessibilityIdentifier("agent.browser")
    }

    // MARK: - Адрес и вкладки

    private var bar: some View {
        HStack(spacing: 8) {
            CircleIconButton(symbol: "xmark", label: "Закрыть") { dismiss() }
            HStack(spacing: 4) {
                TextField("Адрес или файл проекта", text: Binding(get: { address }, set: { address = $0; modified = true }))
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.ink)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($editing)
                    .onSubmit { visit(address) }
                    .accessibilityIdentifier("agent.browser.address")
                if browser.busy {
                    MoonIndicator(size: 18).frame(width: 36, height: 36)
                } else if !browser.blank, !editing {
                    icon("arrow.clockwise", "Обновить страницу") { act("reload") }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(height: Theme.headerButton)
            .background(Theme.fill, in: Capsule())
        }
        .padding(.horizontal, Theme.headerInset)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var tabs: some View {
        let list = browser.page?.running == true ? browser.page?.tabs ?? [] : []
        if list.count > 1 || !browser.blank {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(list) { tab in chip(tab) }
                        icon("plus", "Новая вкладка") { act("new_tab") }.disabled(list.count >= AgentBrowserModel.mostTabs)
                    }
                    .padding(.horizontal, Theme.headerInset)
                }
                .onChange(of: list.first(where: \.active)?.id, initial: true) { _, id in
                    if let id { withAnimation(Theme.appear) { proxy.scrollTo(id) } }
                }
            }
            .frame(height: 40)
            .padding(.bottom, 8)
        }
    }

    private func chip(_ tab: AgentBrowserPage.Tab) -> some View {
        HStack(spacing: 0) {
            Button {
                Haptics.selection()
                if !tab.active { act("tab", ["id": tab.id]) }
            } label: {
                Text(tab.label.count > 22 ? String(tab.label.prefix(21)) + "…" : tab.label)
                    .font(.system(size: TextSize.caption, weight: .medium))
                    .foregroundStyle(tab.active ? Theme.ink : Theme.muted)
                    .fixedSize()
                    .padding(.leading, 14)
                    .frame(height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            icon("xmark", "Закрыть вкладку", size: IconSize.badge) { act("close_tab", ["id": tab.id]) }
        }
        .background(tab.active ? Theme.fillActive : Theme.fill, in: Capsule())
        .id(tab.id)
    }

    private func icon(_ symbol: String, _ label: String, size: CGFloat = IconSize.inline, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            LineIcon(symbol, size: size)
                .foregroundStyle(Theme.muted)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(label)
    }

    // MARK: - Страница

    @ViewBuilder
    private var stage: some View {
        if editing {
            choices(modified ? address.trimmingCharacters(in: .whitespaces).lowercased() : "")
        } else if !browser.available {
            notice("На компьютере нет Chrome или Edge")
        } else if let picture = browser.picture, let page = browser.page, !browser.blank {
            AgentBrowserStage(picture: picture, page: page, typing: $typing,
                              onInput: { browser.send(api, $0) }, onTap: pick)
                .overlay {
                    if picking { Rectangle().strokeBorder(Theme.accent, lineWidth: 2).allowsHitTesting(false).transition(.opacity) }
                }
                .animation(Theme.appear, value: picking)
        } else if !browser.blank || browser.busy || browser.pages == nil {
            if browser.problem == nil { MoonIndicator(size: 28) } else { Color.clear }
        } else {
            choices("")
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.system(size: TextSize.note)).foregroundStyle(Theme.muted)
    }

    /// HTML-файлы проекта.
    @ViewBuilder
    private func choices(_ typed: String) -> some View {
        let list = (browser.pages ?? []).filter { typed.isEmpty || $0.lowercased().contains(typed) }
        if list.isEmpty {
            if typed.isEmpty { notice("HTML-файлов в проекте нет") } else { Color.clear }
        } else {
            ScrollView {
                SettingsCard {
                    ForEach(list, id: \.self) { path in
                        if path != list.first { CardDivider() }
                        ToolRow(title: path, symbol: "doc.text") { visit(path) }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: - Нижний ряд

    private var tools: some View {
        HStack(spacing: 6) {
            CircleIconButton(symbol: "chevron.left", label: "Назад") { act("back") }.disabled(browser.page?.back != true)
            CircleIconButton(symbol: "chevron.right", label: "Вперёд") { act("forward") }.disabled(browser.page?.forward != true)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                device("ПК", phone: false)
                device("Телефон", phone: true)
            }
            .padding(3)
            .background(Theme.fill, in: Capsule())
            .disabled(!browser.available)
            Spacer(minLength: 0)
            CircleIconButton(symbol: "cursorarrow", label: "Выбрать элемент", active: picking) {
                Haptics.tap()
                picking.toggle()
            }
            .disabled(browser.picture == nil)
            CircleIconButton(symbol: "keyboard", label: "Клавиатура", active: typing) {
                Haptics.tap()
                typing.toggle()
            }
            .disabled(browser.picture == nil)
        }
        .padding(.horizontal, Theme.headerInset)
        .padding(.vertical, 8)
    }

    private func device(_ title: String, phone: Bool) -> some View {
        let active = (browser.page?.phone ?? false) == phone
        return Button {
            guard !active else { return }
            Haptics.selection()
            act("device", ["device": phone ? "phone" : "desktop"])
        } label: {
            Text(title)
                .font(.system(size: TextSize.caption, weight: .medium))
                .foregroundStyle(active ? Theme.ink : Theme.muted)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(active ? Theme.fillActive : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
    }

    // MARK: - Действия

    private func act(_ action: String, _ more: [String: Any] = [:]) {
        Task { await browser.act(api, action, more) }
    }

    private func visit(_ address: String) {
        let target = address.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        guard !target.isEmpty else { return }
        Haptics.tap()
        Task { await browser.open(api, target) }
    }

    /// Элемент под пальцем — словами в поле ввода агента.
    private func pick(_ point: CGPoint) -> Bool {
        guard picking else { return false }
        picking = false
        Task {
            guard let element = await browser.element(api, at: point) else { return }
            let agent = model.agent
            let words = element.words(page: shown)
            agent.draft = agent.draft.isEmpty ? words : agent.draft + (agent.draft.hasSuffix("\n") ? "" : "\n") + words
            Haptics.success()
            dismiss()
        }
        return true
    }
}
