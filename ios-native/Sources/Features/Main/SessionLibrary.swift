import SwiftUI

/// Окна, общие для шторки, «Недавних» и чата: название и удаление папки, «Вернуть» после удаления сессии.
/// Стоит один раз — слоем над всем экраном (`MainView`). Не модификатор: обёрнутый им экран переставал получать
/// безопасную зону клавиатуры, и капсула оставалась под клавиатурой (UI-тесты 0.20.0).
struct SessionOverlays: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            if let chat = model.undoDelete {
                UndoDeleteBar(title: chat.title)
                    // Выше строки-капсулы с панелью разделов и карточки над клавиатурой: поле ввода остаётся свободным.
                    .padding(.bottom, 118)
                    .transition(.opacity.combined(with: .offset(y: 12)))
            }
            Color.clear.frame(height: 0)
        }
            .animation(Theme.appear, value: model.undoDelete)
            .onChange(of: model.folderEdit) { _, edit in
                if case .rename(let folder)? = edit { name = folder.name } else { name = "" }
            }
            .alert(isNew ? "Новая папка" : "Название папки", isPresented: editing) {
                TextField("Название", text: $name)
                Button("Сохранить") {
                    if let edit = model.folderEdit {
                        let value = name
                        Task { await model.saveFolder(edit, name: value) }
                    }
                    model.folderEdit = nil
                }
                Button("Отмена", role: .cancel) { model.folderEdit = nil }
            }
            .confirmationDialog("Удалить папку?", isPresented: deleting, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) {
                    if let folder = model.folderDelete { Task { await model.deleteFolder(folder) } }
                    model.folderDelete = nil
                }
                Button("Отмена", role: .cancel) { model.folderDelete = nil }
            } message: {
                Text("Сессии папки «\(model.folderDelete?.name ?? "")» останутся.")
            }
    }

    private var isNew: Bool {
        if case .rename? = model.folderEdit { return false }
        return true
    }

    private var editing: Binding<Bool> {
        Binding(get: { model.folderEdit != nil }, set: { if !$0 { model.folderEdit = nil } })
    }

    private var deleting: Binding<Bool> {
        Binding(get: { model.folderDelete != nil }, set: { if !$0 { model.folderDelete = nil } })
    }
}

private struct UndoDeleteBar: View {
    @Environment(AppModel.self) private var model
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            Text("«\(title)» — в корзине")
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Button("Вернуть") {
                Task { await model.undoLastDelete() }
            }
            .font(.system(size: TextSize.note, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .accessibilityIdentifier("session.undo")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line))
        .padding(.horizontal, 20)
    }
}

/// «Переместить в папку» в меню сессии.
struct FolderMenu: View {
    @Environment(AppModel.self) private var model
    let chat: ChatSummary

    var body: some View {
        Menu {
            ForEach(model.folders) { folder in
                Button {
                    Task { await model.move(chat, to: folder.id) }
                } label: {
                    if chat.folderID == folder.id {
                        Label(folder.name, icon: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
            if chat.folderID != nil {
                Button {
                    Task { await model.move(chat, to: nil) }
                } label: {
                    Label("Без папки", icon: "folder.badge.minus")
                }
            }
            Divider()
            Button {
                model.folderEdit = .create(chat)
            } label: {
                Label("Новая папка", icon: "folder.badge.plus")
            }
        } label: {
            Label("Переместить в папку", icon: "folder")
        }
    }
}

/// Корзина (`TrashDialog` сайта): вернуть сессию, удалить навсегда, очистить.
struct TrashSheet: View {
    private enum Purge: Equatable {
        case one(TrashedChat)
        case all
    }

    @Environment(AppModel.self) private var model
    @State private var items: [TrashedChat] = []
    @State private var loading = true
    @State private var busy = false
    @State private var problem: String?
    @State private var purge: Purge?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Корзина", busy: busy)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                    }
                    if loading {
                        ProgressView().tint(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else if items.isEmpty, problem == nil {
                        Text("Корзина пуста")
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    if !items.isEmpty {
                        list
                        SettingsCard {
                            Button { purge = .all } label: {
                                Text("Очистить корзину")
                                    .font(.system(size: RowMetrics.text))
                                    .foregroundStyle(Theme.danger)
                                    .frame(maxWidth: .infinity, minHeight: RowMetrics.height)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                            .disabled(busy)
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .animation(Theme.appear, value: items)
                .animation(Theme.appear, value: loading)
                .animation(Theme.appear, value: problem)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task(id: model.trashRevision) { if !busy { await load() } }
        .confirmationDialog(purge == .all ? "Очистить корзину?" : "Удалить навсегда?", isPresented: asking, titleVisibility: .visible) {
            Button(purge == .all ? "Удалить все" : "Удалить навсегда", role: .destructive) {
                if let purge { Task { await erase(purge) } }
                purge = nil
            }
            Button("Отмена", role: .cancel) { purge = nil }
        } message: {
            Text(question)
        }
    }

    private var list: some View {
        SettingsCard {
            ForEach(items) { item in
                if item.id != items.first?.id { CardDivider() }
                row(item)
            }
        }
    }

    private func row(_ item: TrashedChat) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(details(item))
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { Task { await restore(item) } } label: {
                LineIcon("arrow.uturn.backward", size: IconSize.action)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Восстановить")
            Button { purge = .one(item) } label: {
                LineIcon("trash", size: IconSize.action)
                    .foregroundStyle(Theme.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Удалить навсегда")
        }
        .disabled(busy)
        .padding(.leading, RowMetrics.plainLeading)
        .padding(.trailing, 8)
        .frame(minHeight: 60)
    }

    private func details(_ item: TrashedChat) -> String {
        let date = Date(timeIntervalSince1970: item.deletedAt / 1000).formatted(.dateTime.day().month().year().locale(Locale(identifier: "ru_RU")))
        return "\(date) · \(item.count) \(AgentText.plural(item.count, "сообщение", "сообщения", "сообщений"))"
    }

    private var question: String {
        switch purge {
        case .one(let item): return "«\(item.title)» больше нельзя будет восстановить."
        case .all: return "Будет удалено сессий: \(items.count). Восстановить их будет нельзя."
        case nil: return ""
        }
    }

    private var asking: Binding<Bool> {
        Binding(get: { purge != nil }, set: { if !$0 { purge = nil } })
    }

    private func load() async {
        do {
            items = try await model.loadTrash()
            problem = nil
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось загрузить корзину."
        }
        loading = false
    }

    private func restore(_ item: TrashedChat) async {
        busy = true
        defer { busy = false }
        do {
            try await model.restoreChat(item.id)
            items.removeAll { $0.id == item.id }
            problem = nil
            Haptics.success()
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось восстановить сессию."
            Haptics.error()
        }
    }

    private func erase(_ what: Purge) async {
        busy = true
        defer { busy = false }
        var list = items
        if case .one(let item) = what { list = [item] }
        var failed: String?
        for item in list {
            do {
                try await model.purgeChat(item.id)
                items.removeAll { $0.id == item.id }
            } catch {
                failed = (error as? APIError)?.message ?? "Не удалось удалить сессию."
                // ПК не отвечает: каждая следующая ждала бы ещё 20 с.
                if (error as? APIError)?.status == 0 { break }
            }
        }
        problem = failed
        if failed == nil { Haptics.success() } else { Haptics.error() }
    }
}
