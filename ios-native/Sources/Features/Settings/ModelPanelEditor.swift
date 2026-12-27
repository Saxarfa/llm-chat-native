import SwiftUI

/// Черновик общий у двух вкладок. Перетаскиваем сами блоки, а не их копии в списке настроек.
struct ModelPanelEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PanelPreferences
    @State private var editingTools = false
    @State private var group: PanelBlock?
    @State private var removing: PanelBlock?
    @State private var confirmDelete = false

    init(initial: PanelPreferences) {
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SheetBar(title: "Панель моделей", symbol: "xmark", label: "Отмена", action: { dismiss() }) {
                    Button("Готово") {
                        model.savePanel(draft)
                        Haptics.tap()
                        dismiss()
                    }
                    .font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("panel.done")
                }
                Picker("Раздел", selection: $editingTools) {
                    Text("Панель моделей").tag(false)
                    Text("Поле ввода").tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal, RowMetrics.cardInset)
                HStack(spacing: 8) {
                    Menu {
                        Picker("Шаблон", selection: $draft.template) {
                            ForEach(PanelPreferences.Template.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Label(draft.template.rawValue, line: "rectangle.3.group", size: IconSize.action).lineLimit(1)
                    }
                    .accessibilityIdentifier("panel.template")
                    Spacer(minLength: 0)
                    if !editingTools { addBlock }
                }
                .font(.system(size: TextSize.note, weight: .medium)).foregroundStyle(Theme.ink)
                .padding(.horizontal, RowMetrics.cardInset + 4).frame(minHeight: 48)
                if editingTools {
                    PanelToolsEditor(layout: $draft.layout)
                } else {
                    blockList
                }
            }
            .background(Theme.sheet.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .sheet(item: $group) { block in
            PanelGroupEditor(initial: block) { save($0) }
        }
        .confirmationDialog("Удалить группу?", isPresented: $confirmDelete, titleVisibility: .visible, presenting: removing) { block in
            Button("Удалить «\(block.title)»", role: .destructive) { draft.layout.blocks.removeAll { $0.id == block.id } }
            Button("Отмена", role: .cancel) {}
        }
        .task {
            if model.models.isEmpty && !model.modelsLoading && !model.offline { await model.refreshModels() }
        }
        .task(id: draft.layout.blocks.filter(\.visible).flatMap(\.entries)) {
            await model.loadPanelInfo(draft.layout)
        }
    }

    private func save(_ block: PanelBlock) {
        if let index = draft.layout.blocks.firstIndex(where: { $0.id == block.id }) {
            draft.layout.blocks[index] = block
        } else {
            let first = draft.layout.blocks.firstIndex { $0.kind != .search } ?? 0
            draft.layout.blocks.insert(block, at: first)
        }
    }

    private var addBlock: some View {
        let blocks = draft.layout.blocks
        return Menu {
            Button("Своя группа", icon: "folder.badge.plus") { group = PanelBlock(.custom) }
            Divider()
            ForEach(PanelBlock.Kind.allCases, id: \.self) { kind in
                if kind != .custom && !blocks.contains(where: { $0.kind == kind }) {
                    Button(kind.title) { save(PanelBlock(kind)) }
                }
            }
        } label: {
            Label("Блок", line: "plus", size: IconSize.inline).foregroundStyle(Theme.accent).frame(minHeight: 44)
        }
        .accessibilityIdentifier("panel.add")
    }

    private var blockList: some View {
        let catalog = model.panelCatalog()
        let layout = draft.layout
        let sections = catalog.sections(layout.blocks, current: model.activeModelID, recent: model.recentModels)
        return List {
            Section {
                ForEach(layout.blocks) { block in
                    VStack(alignment: .leading, spacing: 0) {
                        header(block)
                        if block.visible && !block.collapsed && block.kind.containsModels {
                            let entries = model.panelEntries(sections[block.id] ?? [], in: block)
                            let limit = block.style == .list ? 2 : layout.columns * 2
                            if !entries.isEmpty {
                                PanelModels(layout: layout, catalog: catalog, entries: Array(entries.prefix(limit)), style: block.style)
                                    .padding(.bottom, 6)
                            } else if block.kind == .custom {
                                Button("Выбрать модели") { group = block }.padding(.bottom, 10)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 4))
                    .listRowBackground(Theme.surface)
                }
                .onMove { draft.layout.blocks.move(fromOffsets: $0, toOffset: $1) }
            }
            Section("Оформление") {
                Picker("Высота шторки", selection: $draft.layout.height) {
                    ForEach(ModelPanel.Height.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Stepper("Аватары · \(layout.avatar)", value: $draft.layout.avatar, in: 22...52, step: 2)
                Stepper("Высота строк · \(layout.rowHeight)", value: $draft.layout.rowHeight, in: 44...88, step: 3)
                Stepper("Колонки · \(layout.columns)", value: $draft.layout.columns, in: 2...4)
                Toggle("Сервис", isOn: $draft.layout.showService)
                Toggle("Контекст и квантование", isOn: $draft.layout.showSpecs)
                Toggle("Загрузка в память", isOn: $draft.layout.showLoaded)
            }
            .listRowBackground(Theme.card)
        }
        .panelList()
    }

    private func header(_ block: PanelBlock) -> some View {
        HStack(spacing: 6) {
            Button {
                var changed = block
                changed.visible.toggle()
                save(changed)
            } label: {
                LineIcon(block.visible ? "checkmark.circle.fill" : "circle", size: IconSize.large)
                    .foregroundStyle(block.visible ? Theme.accent : Theme.subtle)
                    .frame(width: 30, height: 44).contentShape(Rectangle())
            }
            if block.kind == .custom {
                Button { group = block } label: {
                    HStack(spacing: 6) {
                        Text(block.title)
                        LineIcon("pencil", size: IconSize.inline)
                    }
                }
            } else {
                Text(block.title)
            }
            Spacer(minLength: 2)
            if block.kind.containsModels {
                Menu {
                    Picker("Вид", selection: Binding(get: { block.style }, set: { style in
                        var changed = block
                        changed.style = style
                        save(changed)
                    })) {
                        ForEach(PanelBlock.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Divider()
                    Button(block.collapsed ? "Открывать развёрнутым" : "Открывать свёрнутым",
                           icon: block.collapsed ? "chevron.down" : "chevron.right") {
                        var changed = block
                        changed.collapsed.toggle()
                        save(changed)
                    }
                    if block.kind == .custom {
                        Button("Изменить группу", icon: "pencil") { group = block }
                        Button("Удалить группу", icon: "trash", role: .destructive) {
                            removing = block
                            confirmDelete = true
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(block.style.rawValue)
                        LineIcon("chevron.up.chevron.down", size: IconSize.badge)
                    }
                    .font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted).frame(minHeight: 44)
                }
            }
        }
        .font(.system(size: TextSize.note, weight: .medium)).lineLimit(1)
        .foregroundStyle(block.visible ? Theme.ink : Theme.muted)
    }
}

private struct PanelToolsEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var layout: ModelPanel

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Спросите что-нибудь").font(.system(size: TextSize.reading)).foregroundStyle(Theme.muted).padding(.horizontal, 6)
                HStack(spacing: 5) {
                    ForEach(layout.tools, id: \.self) { tool in
                        if tool == .model {
                            HStack(spacing: 6) {
                                ModelPortrait(modelID: model.activeModelID, size: 20)
                                Text(model.activeModelName).font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                            }
                            .padding(.horizontal, 10).frame(height: 36).background(Theme.capsuleControl, in: Capsule())
                            Spacer(minLength: 0)
                        } else {
                            glyph(tool.symbol)
                        }
                    }
                    glyph("arrow.up", send: true)
                }
            }
            .padding(10).background(Theme.capsuleOpen, in: RoundedRectangle(cornerRadius: Radius.panel))
            .padding(.horizontal, 12)
            List {
                Section {
                    ForEach(layout.tools, id: \.self) { tool in
                        HStack(spacing: 12) {
                            if tool == .model {
                                LineIcon("lock", size: IconSize.row).frame(width: 28).foregroundStyle(Theme.subtle)
                            } else {
                                Button { layout.tools.removeAll { $0 == tool } } label: {
                                    LineIcon("minus.circle.fill", size: IconSize.row).foregroundStyle(Theme.danger)
                                        .frame(width: 28).hitPadding(.vertical, 12)
                                }
                            }
                            Label(tool.title, line: tool.symbol, size: IconSize.row)
                                .accessibilityIdentifier("panel.tool.\(tool.rawValue)")
                        }
                    }
                    .onMove { layout.tools.move(fromOffsets: $0, toOffset: $1) }
                }
                .listRowBackground(Theme.card)
                Section {
                    ForEach(PanelTool.allCases.filter { !layout.tools.contains($0) }, id: \.self) { tool in
                        Button { layout.tools.append(tool) } label: {
                            HStack(spacing: 12) {
                                LineIcon("plus.circle.fill", size: IconSize.row).foregroundStyle(Theme.ready)
                                    .frame(width: 28).hitPadding(.vertical, 12)
                                Label(tool.title, line: tool.symbol, size: IconSize.row)
                            }
                        }
                    }
                }
                .listRowBackground(Theme.card)
            }
            .panelList()
        }
    }

    private func glyph(_ symbol: String, send: Bool = false) -> some View {
        LineIcon(symbol, size: IconSize.action).foregroundStyle(send ? .white : Theme.ink)
            .frame(width: 34, height: 34).background(send ? Theme.send : Theme.capsuleControl, in: Circle())
    }
}

extension View {
    /// Список, где строки всегда можно двигать.
    func panelList() -> some View {
        self.listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 4, for: .scrollContent)
            .environment(\.editMode, .constant(.active))
            .foregroundStyle(Theme.ink)
            .buttonStyle(.plain)
            .noScrollToTop()
            .tint(Theme.accent)
    }
}
