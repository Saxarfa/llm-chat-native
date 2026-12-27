import SwiftUI

/// «Мои модели»: отметить нужные и расставить их. Одно окно для чата и для «Агента».
struct ModelShelfEditor: View {
    @Environment(\.dismiss) private var dismiss
    let groups: [ModelGroup]
    /// Список уже собран руками — его можно сбросить к подобранному.
    let own: Bool
    /// Рисунки моделей есть только у моделей чата.
    var portraits = true
    /// Открыть «Вид панели»: раскладку окна и поля ввода.
    var onLayout: (() -> Void)?
    let save: ([String]?) -> Void
    @State private var picked: [String]
    @State private var query = ""

    init(groups: [ModelGroup], shown: [String], own: Bool, portraits: Bool = true, onLayout: (() -> Void)? = nil,
         save: @escaping ([String]?) -> Void) {
        self.groups = groups
        self.own = own
        self.portraits = portraits
        self.onLayout = onLayout
        self.save = save
        _picked = State(initialValue: shown)
    }

    private var names: [String: String] {
        Dictionary(groups.flatMap(\.items).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let names = names
        let found = groups.compactMap { $0.matching(query) }
        VStack(spacing: 0) {
            SheetBar(title: "Мои модели", symbol: "xmark", label: "Отмена", action: { dismiss() }) {
                Button("Готово") {
                    save(picked)
                    Haptics.tap()
                    dismiss()
                }
                .font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(minHeight: 44)
                .disabled(picked.isEmpty)
                .accessibilityIdentifier("shelf.done")
            }
            search
            List {
                if query.isEmpty, !picked.isEmpty {
                    Section("В списке · \(picked.count)") {
                        ForEach(picked, id: \.self) { id in
                            HStack(spacing: 10) {
                                Button { toggle(id) } label: {
                                    LineIcon("minus.circle.fill", size: IconSize.row).foregroundStyle(Theme.danger)
                                        .frame(width: 30, height: 44).contentShape(Rectangle())
                                }
                                .accessibilityLabel("Убрать")
                                if portraits { ModelPortrait(modelID: id, size: 28) }
                                Text(names[id] ?? HostedService.name(id)).lineLimit(1)
                                    .foregroundStyle(names[id] == nil ? Theme.muted : Theme.ink)
                            }
                        }
                        .onMove { picked.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listRowBackground(Theme.card)
                }
                ForEach(found) { group in
                    Section(group.title) {
                        ForEach(group.items) { row($0) }
                    }
                    .listRowBackground(Theme.card)
                }
                if found.isEmpty { Text("Модели не найдены").foregroundStyle(Theme.muted).listRowBackground(Theme.card) }
                if query.isEmpty, own || onLayout != nil {
                    Section {
                        if let onLayout {
                            Button("Вид панели и поля ввода", action: onLayout)
                                .accessibilityIdentifier("shelf.layout")
                        }
                        if own {
                            Button("Сбросить список") {
                                save(nil)
                                Haptics.tap()
                                dismiss()
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .panelList()
            .scrollDismissesKeyboard(.interactively)
            .animation(Theme.appear, value: picked)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.sheet)
    }

    private var search: some View {
        HStack(spacing: 8) {
            LineIcon("magnifyingglass", size: IconSize.action).foregroundStyle(Theme.subtle)
            TextField("Поиск моделей", text: $query)
                .foregroundStyle(Theme.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: {
                    LineIcon("xmark.circle.fill", size: IconSize.action).foregroundStyle(Theme.muted).frame(width: 44, height: 44)
                }
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .padding(.horizontal, RowMetrics.cardInset)
        .padding(.bottom, 4)
    }

    /// Нажатие на строку добавляет модель в конец списка или убирает её.
    private func row(_ item: ModelGroup.Item) -> some View {
        let added = picked.contains(item.id)
        return Button { toggle(item.id) } label: {
            HStack(spacing: 10) {
                if portraits { ModelPortrait(modelID: item.id, size: 28) }
                Text(item.name).lineLimit(2)
                Spacer(minLength: 8)
                LineIcon(added ? "checkmark.circle.fill" : "circle", size: IconSize.large)
                    .foregroundStyle(added ? Theme.accent : Theme.subtle)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(added ? .isSelected : [])
        .accessibilityIdentifier("shelf.\(item.id)")
    }

    private func toggle(_ id: String) {
        Haptics.selection()
        if let place = picked.firstIndex(of: id) { picked.remove(at: place) } else { picked.append(id) }
    }
}
