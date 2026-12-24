import SwiftUI

/// Поиск по сессиям, как у Claude: большой лист, сверху поле с крестиком, под ним «Недавние»;
/// когда что-то набрано — подходящие по названию, ниже — найденное в переписке. Клавиатура поднимается вместе с листом.
/// Открывается из шторки (кнопка с лупой) и со страницы «Недавние» (строка поиска внизу).
struct SessionSearchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Что делать с выбранной сессией (закрыть шторку, открыть чат).
    let onOpen: (ChatSummary) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var matches: [ChatMatch] = []
    @State private var searching = false
    @State private var problem: String?

    /// Сколько недавних сессий видно, пока поле пустое (как у Claude).
    private static let recentLimit = 8

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var results: [ChatSummary] {
        guard !text.isEmpty else { return Array(model.listedChats.prefix(Self.recentLimit)) }
        return model.listedChats.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        let list = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: IconSize.action, weight: .medium))
                        .foregroundStyle(Theme.subtle)
                    TextField("", text: $query, prompt: Text("Поиск по сессиям").foregroundStyle(Theme.subtle))
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("search.field")
                    if !query.isEmpty {
                        Button {
                            Haptics.tap()
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: IconSize.action))
                                .foregroundStyle(Theme.subtle)
                                .frame(width: 32, height: 40)
                                .hitPadding(6)
                        }
                        .accessibilityLabel("Очистить поиск")
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.line))
                CircleIconButton(symbol: "xmark", label: "Закрыть поиск") {
                    focused = false
                    dismiss()
                }
            }
            .animation(Theme.morph, value: query.isEmpty)
            .padding(.leading, 12)
            .padding(.trailing, 12)
            .padding(.top, 18)
            .padding(.bottom, 6)

            // Как у Claude: строки 48 pt, значок с центром в 36 pt, текст с 60 pt от края.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if text.isEmpty, !list.isEmpty {
                        Text("Недавние")
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.caption)
                            .padding(.horizontal, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 6)
                    }
                    if list.isEmpty, matches.isEmpty, !searching, problem == nil {
                        Text(text.isEmpty ? "Сессий пока нет" : "Ничего не найдено")
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    }
                    ForEach(list) { chat in
                        Button {
                            Haptics.tap()
                            focused = false
                            onOpen(chat)
                            dismiss()
                        } label: {
                            ChatRowLabel(chat: chat, gap: 11)
                                .padding(.leading, 9)
                                .padding(.trailing, 8)
                                .frame(minHeight: 48)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("search.row")
                        .transition(.opacity)
                    }
                    if !text.isEmpty { found }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
                // Список перестраивается плавно: строки не прыгают, пока набирается запрос.
                .animation(Theme.spring, value: list.map(\.id))
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .task(id: text) { await search() }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task {
            // Клавиатура поднимается, когда лист уже доехал: вместе с ним она дёргала бы строки.
            try? await Task.sleep(nanoseconds: 280_000_000)
            focused = true
        }
    }

    /// Найденное в сообщениях: название сессии, отрывок и ветка, если она не основная.
    @ViewBuilder
    private var found: some View {
        if searching || problem != nil || !matches.isEmpty {
            Text(problem ?? (searching && matches.isEmpty ? "Ищу в переписке…" : "В переписке"))
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.caption)
                .padding(.horizontal, 10)
                .padding(.top, 16)
                .padding(.bottom, 6)
        }
        ForEach(matches) { match in
            Button {
                Haptics.tap()
                focused = false
                onOpen(model.chats.first { $0.id == match.chatID } ?? ChatSummary(id: match.chatID, title: match.title))
                dismiss()
                Task { await model.reveal(match) }
            } label: {
                matchLabel(match)
            }
            .buttonStyle(RowPressStyle())
            .accessibilityIdentifier("search.match")
        }
    }

    private func matchLabel(_ match: ChatMatch) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text([match.title, match.branchName].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Text(match.snippet)
                .font(.system(size: TextSize.caption))
                .foregroundStyle(Theme.muted)
                .lineLimit(2)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func search() async {
        problem = nil
        guard !text.isEmpty else {
            matches = []
            searching = false
            return
        }
        searching = true
        // Запрос уходит, когда перестали печатать.
        try? await Task.sleep(nanoseconds: 220_000_000)
        guard !Task.isCancelled else { return }
        do {
            let fresh = try await model.searchChats(text).filter { $0.messageID != nil }
            guard !Task.isCancelled else { return }
            matches = fresh
        } catch {
            guard !Task.isCancelled else { return }
            matches = []
            problem = (error as? APIError)?.message ?? "Не удалось найти."
        }
        searching = false
    }
}
