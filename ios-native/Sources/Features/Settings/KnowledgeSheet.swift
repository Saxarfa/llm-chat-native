import SwiftUI
import UniformTypeIdentifiers

/// «Базы знаний» — документы, по которым модель ищет ответ (`knowledge.py`, `KnowledgeSettings.tsx`).
/// Список баз и открытая база — страницы одного системного стека: назад и свайпом от края.
struct KnowledgeSheet: View {
    @Environment(AppModel.self) private var model
    /// Открытые базы по `id`: страница берёт базу из свежего списка, имя и число документов не устаревают.
    @State private var path: [String] = []
    /// Открытые базы, какими они были в списке: удалённая уезжает со своей страницей, а не с пустой.
    @State private var opened: [String: KnowledgeLibrary] = [:]
    @State private var loaded = false
    @State private var failed = false
    @State private var creating = false
    @State private var newName = ""
    @State private var notice: String?

    var body: some View {
        NavigationStack(path: $path) {
            list
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.sheet)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: String.self) { id in
                    if let library = model.knowledgeLibraries.first(where: { $0.id == id }) ?? opened[id] {
                        LibraryView(library: library, onRemoved: { path.removeAll() })
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task(id: model.knowledgeRevision) {
            let done = await model.loadLibraries()
            guard !Task.isCancelled else { return }
            failed = !done
            loaded = true
            for library in model.knowledgeLibraries where opened[library.id] != nil { opened[library.id] = library }
            // Открытую базу удалили в другом месте — страница закрывается, а не остаётся пустой.
            if !failed, let id = path.last, !model.knowledgeLibraries.contains(where: { $0.id == id }) {
                path.removeAll()
            }
            if model.preview == .knowledge, path.isEmpty, let first = model.knowledgeLibraries.first {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { path = [first.id] }
            }
        }
        .alert("Новая база", isPresented: $creating) {
            TextField("Название", text: $newName)
            Button("Создать") { Task { await create() } }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Не получилось", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("Понятно", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var list: some View {
        let libraries = model.knowledgeLibraries
        return VStack(spacing: 0) {
            SheetHeader(title: "Базы знаний", subtitle: loaded ? libraryCount(libraries.count) : nil, busy: !loaded)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    KnowledgeUndoBar()
                    if failed && libraries.isEmpty {
                        SettingsNote(text: "Не удалось загрузить базы знаний.", symbol: "exclamationmark.circle")
                    }
                    if !libraries.isEmpty {
                        SettingsCard {
                            ForEach(Array(libraries.enumerated()), id: \.element.id) { index, library in
                                if index > 0 { CardDivider() }
                                Button {
                                    Haptics.tap()
                                    opened[library.id] = library
                                    path.append(library.id)
                                } label: {
                                    HStack(spacing: 12) {
                                        LineIcon("books.vertical", size: IconSize.action)
                                            .foregroundStyle(Theme.muted)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(library.name)
                                                .font(.system(size: RowMetrics.text))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                            Text(Plural.knowledge(library.documents, .document))
                                                .font(.system(size: TextSize.caption))
                                                .foregroundStyle(Theme.subtle)
                                        }
                                        Spacer(minLength: 8)
                                        LineIcon("chevron.right", size: IconSize.inline, weight: .semibold)
                                            .foregroundStyle(Theme.subtle)
                                    }
                                    .padding(.horizontal, RowMetrics.plainLeading)
                                    .frame(minHeight: 60)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RowPressStyle())
                            }
                        }
                    } else if loaded && !failed {
                        SettingsNote(text: "Баз пока нет.")
                    }
                    WideButton(title: "Новая база", symbol: "plus") {
                        newName = ""
                        creating = true
                    }
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .padding(.bottom, 32)
            }
        }
    }

    private func libraryCount(_ count: Int) -> String {
        let tail = count % 100
        let form: String
        if (11...14).contains(tail) {
            form = "баз"
        } else if count % 10 == 1 {
            form = "база"
        } else if (2...4).contains(count % 10) {
            form = "базы"
        } else {
            form = "баз"
        }
        return "\(count) \(form)"
    }

    private func create() async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            try await model.createLibrary(String(name.prefix(100)))
            Haptics.success()
        } catch {
            Haptics.error()
            notice = (error as? APIError)?.message ?? "Не удалось создать базу."
        }
    }
}

/// Одна база: документы, загрузка файла, заметка.
private struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let library: KnowledgeLibrary
    let onRemoved: () -> Void

    @State private var documents: [KnowledgeDocument]?
    /// Список не загрузился ни разу. Сбой повторной сверки не показывается: она идёт сама раз в три секунды.
    @State private var failure: String?
    @State private var loadID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var importing = false
    @State private var writingNote = false
    @State private var reading: KnowledgeDocument?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var deleting: KnowledgeDocument?

    private static let fileTypes: [UTType] = {
        var types: [UTType] = [.pdf, .plainText]
        for kind in ["docx", "md", "markdown"] {
            if let type = UTType(filenameExtension: kind) { types.append(type) }
        }
        return types
    }()

    var body: some View {
        VStack(spacing: 0) {
            // Шапка как у Claude: круглая «‹», название базы по центру, «⋯» в стеклянном круге справа.
            SheetBar(title: library.name, subtitle: Plural.knowledge(documents?.count ?? library.documents, .document),
                     symbol: "chevron.left", label: "Все базы", action: { dismiss() }) {
                HStack(spacing: 6) {
                if busy {
                    ProgressView().controlSize(.small).tint(Theme.muted)
                }
                Menu {
                    Button {
                        newName = library.name
                        renaming = true
                    } label: {
                        Label("Переименовать", icon: "pencil")
                    }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Удалить базу", icon: "trash")
                    }
                } label: {
                    LineIcon("ellipsis", size: Theme.headerGlyph)
                        .foregroundStyle(Theme.ink.opacity(0.92))
                        .frame(width: Theme.headerButton, height: Theme.headerButton)
                        .glassChrome(Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("Действия с базой")
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        WideButton(title: "Файл", symbol: "doc.badge.plus") { importing = true }
                        WideButton(title: "Заметка", symbol: "square.and.pencil") { writingNote = true }
                    }
                    .disabled(busy)

                    KnowledgeUndoBar()
                    KnowledgeSearch(library: library)
                        .id(library.id)

                    if let documents {
                        if documents.isEmpty {
                            SettingsNote(text: "В базе пока нет документов.")
                        } else {
                            SettingsCard {
                                ForEach(Array(documents.enumerated()), id: \.element.id) { index, document in
                                    if index > 0 { CardDivider() }
                                    row(document)
                                }
                            }
                        }
                    } else if let failure {
                        SettingsNote(text: failure, symbol: "exclamationmark.circle")
                        Button("Повторить") {
                            self.failure = nil
                            Task { await load() }
                        }
                        .buttonStyle(PillButtonStyle(fill: Theme.fill))
                    } else {
                        ProgressView()
                            .tint(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 100)
                    }
                }
                .padding(.horizontal, RowMetrics.plainLeading)
                .padding(.bottom, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sheet)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: "\(library.id)-\(model.knowledgeRevision)") {
            await load()
            // Пока документы обрабатываются, список обновляется сам.
            while !Task.isCancelled, documents?.contains(where: \.working) == true {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await load()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.fileTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await upload(urls) }
        }
        .sheet(isPresented: $writingNote) {
            NoteEditor(library: library, onSaved: { await load() })
        }
        .sheet(item: $reading) { document in
            KnowledgeReader(library: library, initial: document, onSaved: { await load() })
        }
        .alert("Переименовать базу", isPresented: $renaming) {
            TextField("Название", text: $newName)
            Button("Сохранить") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name != library.name else { return }
                Task { await perform { try await model.renameLibrary(library, to: String(name.prefix(100))) } }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить базу «\(library.name)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                Task {
                    if await perform(reload: false, { try await model.deleteLibrary(library) }) { onRemoved() }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить документ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let document = deleting {
                    Task { await perform { try await model.deleteDocument(document) } }
                }
                deleting = nil
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        } message: {
            Text(deleting?.title ?? "")
        }
        .alert("Не получилось", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("Понятно", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private func row(_ document: KnowledgeDocument) -> some View {
        HStack(spacing: 4) {
            Button { reading = document } label: {
                HStack(spacing: 4) {
                    LineIcon(document.status == "error" ? "exclamationmark.triangle" : "doc.text", size: IconSize.action)
                        .foregroundStyle(document.status == "error" ? Theme.danger : Theme.muted)
                        .frame(width: 22)
                        .padding(.trailing, 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(document.title)
                            .font(.system(size: RowMetrics.text))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            if document.working {
                                // Документ разбирается — как все статусы: Луна и волна.
                                MoonIndicator(size: 14)
                                WaveText(text: document.statusText, size: 13, color: Theme.subtle)
                            } else {
                                Text(document.statusText)
                                    .font(.system(size: TextSize.caption))
                                    .foregroundStyle(document.status == "error" ? Theme.danger : Theme.subtle)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .disabled(busy || document.working)
            Menu {
                if document.status == "error" || document.status == "interrupted" {
                    Button {
                        Task { await perform { try await model.retryDocument(document) } }
                    } label: {
                        Label("Обработать заново", icon: "arrow.clockwise")
                    }
                }
                Button(role: .destructive) {
                    deleting = document
                } label: {
                    Label("Удалить", icon: "trash")
                }
            } label: {
                LineIcon("ellipsis", size: IconSize.inline)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("Действия с документом")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
    }

    private func load() async {
        let request = UUID()
        loadID = request
        do {
            let items = try await model.documents(in: library)
            guard !Task.isCancelled, loadID == request else { return }
            documents = items
            failure = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, loadID == request else { return }
            failure = (error as? APIError)?.message ?? "Не удалось загрузить документы."
        }
    }

    @discardableResult
    private func perform(reload: Bool = true, _ work: () async throws -> Void) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            try await work()
            Haptics.success()
            if reload { await load() }
            return true
        } catch {
            Haptics.error()
            notice = (error as? APIError)?.message ?? "Не удалось выполнить действие."
            return false
        }
    }

    private func upload(_ urls: [URL]) async {
        busy = true
        defer { busy = false }
        var duplicates = 0
        var lines: [String] = []
        for (index, url) in urls.enumerated() {
            do {
                if try await model.uploadDocument(url, to: library) { duplicates += 1 }
            } catch {
                let reason = (error as? APIError)?.message ?? "не удалось загрузить."
                lines.append("\(url.lastPathComponent): \(reason)")
                // Негодный файл не мешает остальным, а без связи не уйдут и они.
                guard reason == APIError.unreachable.message else { continue }
                lines += urls[(index + 1)...].map { "\($0.lastPathComponent): не загружен." }
                break
            }
        }
        if lines.isEmpty { Haptics.success() } else { Haptics.error() }
        if duplicates > 0 { lines.append(duplicates == urls.count ? "Этот файл уже есть в базе." : "Часть файлов уже была в базе.") }
        if !lines.isEmpty { notice = lines.joined(separator: "\n") }
        await load()
    }
}

/// Для редактирования берём полный текст, а не склеиваем перекрывающиеся фрагменты.
struct NoteEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let library: KnowledgeLibrary
    let original: KnowledgeText?
    let onSaved: () async -> Void
    @State private var title: String
    @State private var text: String
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var failure: String?
    @State private var conflict = false
    @State private var comparison: KnowledgeText?

    init(library: KnowledgeLibrary, original: KnowledgeText? = nil, onSaved: @escaping () async -> Void) {
        self.library = library
        self.original = original
        self.onSaved = onSaved
        _title = State(initialValue: original?.document.title ?? "")
        _text = State(initialValue: original?.text ?? "")
    }

    private var canSave: Bool {
        !saving && !conflict && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.utf16.count <= 200 && text.utf16.count <= 2_000_000
            && text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count >= 10
    }

    private var dirty: Bool { title != (original?.document.title ?? "") || text != (original?.text ?? "") }

    private func save() async {
        guard canSave else { return }
        saving = true
        defer { saving = false }
        do {
            if let current = comparison ?? original {
                try await model.updateDocument(current.document, title: title, text: text)
            } else {
                try await model.addNote(title: title, text: text, to: library)
            }
            await onSaved()
            dismiss()
        } catch {
            failure = (error as? APIError)?.message ?? "Не удалось сохранить документ."
            if original != nil, (error as? APIError)?.status == 409 {
                conflict = true
                comparison = nil
            }
        }
    }

    private func compare() async {
        guard let original, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            comparison = try await model.currentKnowledgeText(original.document)
            conflict = false
            failure = nil
        } catch { failure = (error as? APIError)?.message ?? "Не удалось загрузить текущую версию." }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Отмена", action: cancel)
                    .foregroundStyle(Theme.muted)
                    .confirmationDialog("Заметка не сохранена", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Не сохранять", role: .destructive) { dismiss() }
                        Button("Продолжить", role: .cancel) {}
                    }
                Spacer()
                Text(original == nil ? "Заметка" : "Документ")
                    .font(.system(size: TextSize.body, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button {
                    Task { await save() }
                } label: {
                    if saving {
                        ProgressView().tint(Theme.muted)
                    } else {
                        Text(comparison == nil ? "Сохранить" : "Сохранить мои правки").fontWeight(.semibold)
                    }
                }
                .foregroundStyle(canSave ? Theme.ink : Theme.subtle)
                .disabled(!canSave)
            }
            .font(.system(size: RowMetrics.text))
            .frame(minHeight: 44)
            .padding(.top, 14)

            if let failure { SettingsNote(text: failure, symbol: "exclamationmark.circle") }
            if conflict {
                Button("Загрузить текущую версию") { Task { await compare() } }
            }
            if let comparison {
                SectionCaption(text: "На сервере · " + comparison.document.title)
                ScrollView { Text(comparison.text).textSelection(.enabled) }.frame(maxHeight: 130)
            }
            if title.utf16.count > 200 { SettingsNote(text: "Сократите название до 200 символов.") }
            if text.utf16.count > 2_000_000 { SettingsNote(text: "Сократите текст до 2 000 000 символов.") }
            else if !text.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count < 10 {
                SettingsNote(text: "Минимум 10 символов в тексте.")
            }
            TextField("Название", text: $title)
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Текст")
                        .font(.system(size: RowMetrics.text))
                        .foregroundStyle(Theme.subtle)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                }
                TextEditor(text: $text)
                    .font(.system(size: RowMetrics.text))
                    .foregroundStyle(Theme.ink)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
            }
            .frame(maxHeight: .infinity)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .padding(.bottom, 16)
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        // Недописанная заметка не теряется от случайного свайпа вниз.
        .disabled(saving)
        .interactiveDismissDisabled(dirty || saving)
    }

    private func cancel() {
        if dirty { confirmDiscard = true } else { dismiss() }
    }
}

/// Широкая кнопка-действие в окнах настроек.
struct WideButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Label(title, line: symbol, size: IconSize.action)
                .font(.system(size: TextSize.note, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }
}
