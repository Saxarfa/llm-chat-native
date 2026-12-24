import SwiftUI

/// Поиск запускается только по кнопке или Return. Изменение запроса сразу отменяет чтение.
struct KnowledgeSearch: View {
    @Environment(AppModel.self) private var model
    let library: KnowledgeLibrary
    @State private var query = ""
    @State private var request: String?
    @State private var results: [KnowledgeExcerpt]?
    @State private var failure: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearch: Bool { request == nil && !term.isEmpty && term.utf16.count <= 1000 }

    var body: some View {
        HStack {
            TextField("Поиск по базе", text: $query)
                .submitLabel(.search)
                .onSubmit { if canSearch { request = term } }
                .onChange(of: query) { _, _ in clear() }
            if request != nil { ProgressView().tint(Theme.muted) }
            Button { request = term } label: {
                LineIcon("magnifyingglass", size: IconSize.action).frame(width: 44, height: 44)
            }
            .disabled(!canSearch)
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 14)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
        .task(id: request) { if let request { await search(request) } }
        .onChange(of: model.knowledgeRevision) { _, _ in clear() }
        if term.utf16.count > 1000 { SettingsNote(text: "Сократите запрос до 1000 символов.") }
        if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
        if let results {
            if results.isEmpty { SettingsNote(text: "Подходящие фрагменты не найдены.") }
            ForEach(results) { entry in ExcerptCard(entry: entry, showTitle: true) }
        }
    }

    private func clear() { request = nil; results = nil; failure = nil }

    private func search(_ value: String) async {
        results = nil
        failure = nil
        do {
            let found = try await model.findExcerpts(value, in: library)
            guard !Task.isCancelled, request == value, term == value else { return }
            results = found
        } catch {
            guard !Task.isCancelled, request == value else { return }
            failure = (error as? APIError)?.message ?? "Не удалось найти фрагменты."
        }
        request = nil
    }
}

struct KnowledgeReader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let library: KnowledgeLibrary
    let initial: KnowledgeDocument
    let onSaved: () async -> Void
    @State private var document: KnowledgeDocument?
    @State private var entries: [KnowledgeExcerpt] = []
    @State private var offset: Int? = 0
    @State private var failure: String?
    @State private var action: Action? = .load
    @State private var editor: KnowledgeText?
    @State private var saved = false
    private enum Action { case load, edit }

    var body: some View {
        VStack(spacing: 10) {
            SheetHeader(title: (document ?? initial).title, subtitle: document?.statusText, busy: action != nil)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(entries) { item in ExcerptCard(entry: item, showTitle: false) }
                    if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
                    if offset != nil {
                        Button(failure == nil ? "Показать ещё" : "Повторить") { action = .load }
                            .frame(minHeight: 44)
                            .disabled(action != nil)
                    } else if entries.isEmpty {
                        SettingsNote(text: "Нет фрагментов для просмотра.")
                    }
                }
            }
            WideButton(title: "Изменить текст", symbol: "pencil") { action = .edit }
                .disabled(action != nil || (document ?? initial).working)
        }
        .padding(.horizontal, 16)
        .presentationBackground(Theme.sheet)
        .task(id: action) { if let action { await perform(action) } }
        .sheet(item: $editor, onDismiss: { if saved { dismiss() } }) { original in
            NoteEditor(library: library, original: original) {
                await onSaved()
                saved = true
            }
        }
    }

    private func perform(_ operation: Action) async {
        failure = nil
        do {
            let current = document ?? initial
            switch operation {
            case .edit:
                let value = try await model.currentKnowledgeText(current)
                guard !Task.isCancelled else { return }
                editor = value
            case .load:
                let page = try await model.documentPage(current, offset: offset ?? 0)
                guard !Task.isCancelled else { return }
                document = page.document
                entries += page.excerpts
                offset = page.next
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = (error as? APIError)?.message ?? "Не удалось загрузить документ."
        }
        action = nil
    }
}

private struct ExcerptCard: View {
    let entry: KnowledgeExcerpt
    let showTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showTitle && !entry.title.isEmpty { Text(entry.title).font(.system(size: TextSize.body, weight: .medium)) }
            if !entry.caption.isEmpty { Text(entry.caption).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted) }
            Text(entry.text).font(.system(size: TextSize.note)).textSelection(.enabled)
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control))
    }
}
