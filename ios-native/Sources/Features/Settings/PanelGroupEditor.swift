import SwiftUI

/// Обычную модель добавляем касанием строки. Меню рядом добавляет отдельную кнопку с уровнем.
struct PanelGroupEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var group: PanelBlock
    @State private var query = ""
    let save: (PanelBlock) -> Void

    init(initial: PanelBlock, save: @escaping (PanelBlock) -> Void) {
        _group = State(initialValue: initial)
        self.save = save
    }

    private var name: String { group.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let catalog = model.panelCatalog()
        let matches = query.isEmpty ? catalog.items : model.panelCatalog(query: query).items
        VStack(spacing: 0) {
            SheetBar(title: "Группа", symbol: "xmark", label: "Отмена", action: { dismiss() }) {
                Button("Готово") {
                    var edited = group
                    edited.name = name
                    save(edited)
                    dismiss()
                }
                .font(.system(size: TextSize.body, weight: .semibold)).frame(minHeight: 44)
                .disabled(name.isEmpty || group.entries.isEmpty)
                .accessibilityIdentifier("group.done")
            }
            List {
                Section {
                    TextField("Название группы", text: $group.name)
                        .accessibilityIdentifier("group.name")
                    Picker("Вид", selection: $group.style) {
                        ForEach(PanelBlock.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                .listRowBackground(Theme.card)
                if !group.entries.isEmpty {
                    Section("В группе · \(group.entries.count)") {
                        ForEach(group.entries) { entry in
                            HStack(spacing: 10) {
                                Button { toggle(entry) } label: {
                                    LineIcon("minus.circle.fill", size: IconSize.row).foregroundStyle(Theme.danger).frame(width: 30, height: 42)
                                }
                                ModelPortrait(modelID: entry.modelID, size: 26)
                                let item = catalog.byID[entry.modelID]
                                let label = model.panelLevelName(entry)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item?.name ?? model.settings.modelName(entry.modelID)).lineLimit(1)
                                    if item == nil || (entry.level != nil && label == nil) {
                                        Text("Недоступно").foregroundStyle(Theme.muted).font(.system(size: TextSize.caption))
                                    } else if let label {
                                        Text(label).foregroundStyle(Theme.accent).font(.system(size: TextSize.caption))
                                    }
                                }
                            }
                        }
                        .onMove { group.entries.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listRowBackground(Theme.card)
                }
                Section("Добавить модели") {
                    HStack {
                        LineIcon("magnifyingglass", size: IconSize.action).foregroundStyle(Theme.muted)
                        TextField("Поиск моделей", text: $query).autocorrectionDisabled().textInputAutocapitalization(.never)
                        if !query.isEmpty {
                            Button { query = "" } label: { LineIcon("xmark.circle.fill", size: IconSize.action).foregroundStyle(Theme.muted) }
                        }
                    }
                    ForEach(matches) { item in option(item) }
                    if matches.isEmpty { Text("Модели не найдены").foregroundStyle(Theme.muted) }
                }
                .listRowBackground(Theme.card)
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 6, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Theme.ink)
            .buttonStyle(.plain)
            .environment(\.editMode, .constant(.active))
            .noScrollToTop()
        }
        .tint(Theme.accent)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
    }

    private func option(_ item: ModelOption) -> some View {
        let entry = PanelEntry(modelID: item.id)
        let added = group.entries.contains(entry)
        let levels = model.panelLevels(item.id)
        return HStack(spacing: 6) {
            Button { toggle(entry) } label: {
                HStack(spacing: 10) {
                    ModelPortrait(modelID: item.id, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(2)
                        Text(HostedService.of(item.id)?.title ?? item.group.title).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    LineIcon(added ? "checkmark.circle.fill" : "plus.circle", size: IconSize.row)
                        .foregroundStyle(added ? Theme.accent : Theme.muted)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            if !levels.isEmpty {
                Menu {
                    Section("Рассуждения") {
                        ForEach(levels) { level in
                            let preset = PanelEntry(modelID: item.id, level: level.value)
                            Button { toggle(preset) } label: {
                                if group.entries.contains(preset) { Label(level.label, icon: "checkmark") }
                                else { Text(level.label) }
                            }
                        }
                    }
                } label: {
                    LineIcon("lightbulb", size: IconSize.action).foregroundStyle(Theme.accent).frame(width: 40, height: 44)
                }
            }
        }
        .task(id: item.id) {
            if item.group == .phone { await model.phone.loadInfo(PhoneModelID.file(of: item.id)) }
        }
    }

    private func toggle(_ entry: PanelEntry) {
        Haptics.selection()
        if let index = group.entries.firstIndex(of: entry) { group.entries.remove(at: index) }
        else { group.entries.append(entry) }
    }
}
