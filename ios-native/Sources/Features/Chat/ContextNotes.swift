import SwiftUI

/// Заметки, предложения модели и закреплённые сообщения в окне «Контекст» (`ChatContextPanel.tsx`).
struct ContextNotes: View {
    enum Editing: Identifiable {
        case new
        case note(ChatNote)

        var id: String {
            if case .note(let note) = self { return note.id }
            return "new"
        }
    }

    let info: CompactInfo
    let locked: Bool
    let busy: Bool
    /// Изменение состояния: действие сервера и его поля.
    let change: (String, [String: Any]) -> Void
    /// То же для редактора: возвращает причину отказа.
    let save: (String, [String: Any]) async -> String?
    @State private var editing: Editing?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCard {
                ToggleRow(title: "Предлагать заметки", isOn: info.suggest) { change("suggest_notes", ["value": $0]) }
            }
            .disabled(locked)
            .allowsHitTesting(!busy)
            if !info.pending.isEmpty {
                SectionCaption(text: "Предложения модели")
                ForEach(info.pending) { proposal($0) }
            }
            HStack {
                SectionCaption(text: "Заметки")
                Spacer()
                Button { editing = .new } label: {
                    LineIcon("plus", size: IconSize.action, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(locked || busy)
                .accessibilityLabel("Добавить заметку")
            }
            ForEach(info.notes) { note in
                card(note.text, menu: {
                    Button { editing = .note(note) } label: { Label("Изменить", icon: "pencil") }
                    Button(role: .destructive) { change("delete_note", ["id": note.id]) } label: { Label("Удалить", icon: "trash") }
                })
            }
            if !info.pins.isEmpty {
                SectionCaption(text: "Закреплённые сообщения")
                ForEach(info.pins) { pin in
                    card(pin.isUser ? SelectedText.title(pin.text) : pin.text, caption: pin.isUser ? "Ваше сообщение" : "Ответ модели", lines: 4, menu: {
                        Button { change("unpin", ["id": pin.id]) } label: { Label("Снять закрепление", icon: "pin.slash") }
                    })
                }
            }
        }
        .animation(Theme.appear, value: info)
        .sheet(item: $editing) { value in
            switch value {
            case .new:
                ContextTextEditor(title: "Новая заметка", text: "", limit: 1500) { await save("add_note", ["text": $0]) }
            case .note(let note):
                ContextTextEditor(title: "Заметка", text: note.text, limit: 1500) { await save("edit_note", ["id": note.id, "text": $0]) }
            }
        }
    }

    private func proposal(_ note: ChatNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note.text)
                .font(.system(size: TextSize.reading))
                .foregroundStyle(Theme.ink)
            if let quote = note.quote {
                Text("Основание: «\(quote)»").font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
            }
            if let old = note.replaces {
                Text("Заменит заметку: \(info.notes.first { $0.id == old }?.text ?? "прежнее решение")")
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                Button("Принять") { change("approve_note", ["id": note.id]) }
                    .buttonStyle(PillButtonStyle())
                Button("Отклонить") { change("delete_note", ["id": note.id]) }
                    .buttonStyle(PillButtonStyle())
            }
            .disabled(locked || busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
    }

    private func card<Items: View>(_ text: String, caption: String? = nil, lines: Int? = nil, @ViewBuilder menu: () -> Items) -> some View {
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                if let caption { Text(caption).font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle) }
                Text(text)
                    .font(.system(size: TextSize.reading))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(lines)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            Menu { menu() } label: {
                LineIcon("ellipsis", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(locked || busy)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
    }
}

/// Правка заметки или выжимки. Закрывается, только когда ПК её принял: иначе набранное пропало бы.
struct ContextTextEditor: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let limit: Int
    let onSave: (String) async -> String?
    private let initial: String
    @State private var draft: String
    @State private var saving = false
    @State private var failure: String?

    init(title: String, text: String, limit: Int, onSave: @escaping (String) async -> String?) {
        self.title = title
        self.limit = limit
        self.onSave = onSave
        initial = text
        _draft = State(initialValue: text)
    }

    private var ready: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.count <= limit
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: title, subtitle: draft.count > limit ? "Не больше \(limit) символов" : nil, symbol: "xmark", label: "Закрыть",
                     action: { dismiss() }) {
                CircleIconButton(symbol: "checkmark", label: "Сохранить") {
                    saving = true
                    Task {
                        failure = await onSave(draft)
                        saving = false
                        if failure == nil { dismiss() }
                    }
                }
                .disabled(!ready || saving)
            }
            if let failure {
                SettingsNote(text: failure, symbol: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            TextEditor(text: $draft)
                .disabled(saving)
                .font(.system(size: TextSize.reading))
                .foregroundStyle(Theme.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 16)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .interactiveDismissDisabled(saving || draft != initial)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
    }
}

/// Блок выжимки: текст, точные цитаты и исходные сообщения.
struct ContextBlockView: View {
    let index: Int
    let block: ContextBlock

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text(block.text)
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                ForEach(Array(block.quotes.enumerated()), id: \.offset) { _, quote in
                    Text("«\(quote)»").font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted)
                }
                ForEach(Array(block.sources.enumerated()), id: \.offset) { place, source in
                    ContextOriginal(source: source, title: "Исходное сообщение \(place + 1)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        } label: {
            Text("Блок \(index + 1) · \(Set(block.sources.map(\.id)).count) сообщ.")
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.ink)
        }
        .tint(Theme.muted)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
    }
}

/// Сжатое сообщение целиком — частями, как его отдаёт сервер.
private struct ContextOriginal: View {
    @Environment(AppModel.self) private var model
    let source: ContextBlock.Source
    let title: String
    @State private var text = ""
    @State private var next: Int?
    @State private var loaded = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if loaded {
                Text(title).font(.system(size: TextSize.caption)).foregroundStyle(Theme.subtle)
                Text(text)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
            }
            if let problem { Text(problem).font(.system(size: TextSize.caption)).foregroundStyle(Theme.danger) }
            if !loaded || next != nil {
                Button(loaded ? "Показать ещё" : title) { Task { await read() } }
                    .font(.system(size: TextSize.caption, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 36)
                    .disabled(busy)
            }
        }
    }

    private func read() async {
        busy = true
        defer { busy = false }
        do {
            let page = try await model.contextOriginal(source.id, offset: loaded ? next ?? 0 : source.offset)
            text += page.text
            next = page.next
            loaded = true
            problem = nil
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось загрузить сообщение."
        }
    }
}
